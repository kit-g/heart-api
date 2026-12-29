import 'dart:convert';

import 'package:heart/events/account_deletion.dart';
import 'package:heart/events/comment_notification.dart';
import 'package:heart/events/database_jobs.dart';
import 'package:heart/events/devices_changed.dart';
import 'package:heart/events/exercise_asset.dart';
import 'package:heart/events/failures.dart';
import 'package:heart/events/pushes.dart';
import 'package:heart/events/uploads.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/middleware/aws.dart';
import 'package:heart_aws/heart_aws.dart';
import 'package:heart_models/heart_models.dart' show Model;
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

import '../core/request.dart';
import '../models/errors.dart';

final _logger = logging.Logger('events');

/// What `/events` answers SQS for a batch: the records to deliver again
/// (`ReportBatchItemFailures` on the event source mapping). Every other
/// record of the batch is done with, handled or parked in the dead-letter
/// queue, and is deleted.
class _BatchResult implements Model {
  final List<String> retry;

  const new(this.retry);

  @override
  Map<String, dynamic> toMap() => {
    'batchItemFailures': [
      for (final id in retry) {'itemIdentifier': id},
    ],
  };
}

/// Dedicated handler for non-HTTP events.
/// Listens on /events.
///
/// Since our Dart API is wrapped in lambda_web_adapter
/// https://crates.io/crates/lambda_web_adapter
/// it exposes that endpoint, so we route events from here. The adapter hands
/// SQS whatever this answers as a successful invocation, so a record to try
/// again is named in the answer, never signalled by a status (heart-api#540).
Future<Model> handler(Request request) async {
  final requestContext = request.headers['x-amzn-request-context']?.firstOrNull;

  // API Gateway would have that header populated.
  // That would mean it's a network request to /events,
  // which is only allowed in local development
  if (!request.config.allowNonHttpEvents && requestContext != 'null') {
    throw const Forbidden(reason: 'Forbidden');
  }

  final payload = await request.json();
  final sqs = Sqs(
    credentialsProvider: request.awsConfig.credentialsProvider,
    region: request.awsConfig.region,
  );

  /// Runs one [record] and says whether it is done with. A permanent failure
  /// ([EventFailure.permanent]) is: retrying cannot change it, so the record
  /// is written to the dead-letter queue and goes. Anything else is not, and
  /// the record is delivered again, alone; past its tries SQS parks it in the
  /// dead-letter queue.
  ///
  /// A retry runs the handler from the start, so one that failed part way
  /// does its first part again: a push to the peers already told goes again.
  /// Every handler is idempotent or writes behind a unique key but those, and
  /// a repeated push is the lesser loss.
  Future<bool> runRecord(Object? record, Future<void> Function() handle) async {
    try {
      await handle();
      return true;
    } catch (e, st) {
      // a FormatException's own text quotes the input around the fault
      final said = e is FormatException ? 'FormatException: ${e.message}' : e;
      if (!e.permanent) {
        if (record case {'messageId': String _}) {
          _logger.severe('an event record failed and is delivered again', said, st);
          return false;
        }
        // nothing to name it by: it can't be delivered again, so it is parked
        _logger.severe('an event record without an id failed; it goes to the dead-letter queue', said, st);
      } else {
        _logger.warning('permanent failure on an event record; not retrying', said, st);
      }
      try {
        // awaited: the runtime may freeze as soon as the answer is returned
        await sqs.sendJsonMessage(
          queueUrl: request.config.eventsDlq,
          message: {'error': '$said', 'stacktrace': '$st', 'record': record},
        );
      } catch (dlqFailure, dlqSt) {
        // The DLQ being unreachable is its own incident, and redelivering a
        // record that can never succeed would not fix it. Keep the decision
        // ("permanent, stop") and leave the louder trace in the log.
        _logger.severe('could not write the DLQ record for $said', dlqFailure, dlqSt);
      }
      return true;
    }
  }

  /// One record's event, dispatched, and whether it is done with. A body that
  /// isn't an event is the sender's mistake, and permanent.
  Future<bool> dispatch(Object? record) async {
    Future<bool> run(Future<void> Function() handle) => runRecord(record, handle);

    // a failure a handler deals with itself, such as an upload whose copy it
    // undid: the record's dead-letter entry
    Future<void> onError(Object error, [StackTrace? st]) async {
      await sqs.sendJsonMessage(
        queueUrl: request.config.eventsDlq,
        message: {'error': '$error', 'stacktrace': '$st', 'record': record},
      );
    }

    final Map<dynamic, dynamic> event;
    try {
      event = switch (record) {
        {'body': final String body} => switch (jsonDecode(body)) {
          final Map event => event,
          _ => throw ArgumentError('an SQS record whose body is not an event'),
        },
        _ => throw ArgumentError('an SQS record without a body'),
      };
    } catch (e) {
      return run(() => Future.error(e));
    }
    switch (event) {
      // use case: user file upload
      // infrastructure is: S3 -> EventBridge -> SQS -> this lambda
      case {
        'detail-type': 'Object Created',
        'detail': {
          'bucket': {'name': String bucket},
          'object': {'key': String key},
        },
      }:
        return run(() => imageUpload(request, bucket, key, onError: onError));
      // use case: account deletion Scheduler callback
      case {
        'Event': 'AccountDeletion',
        'Payload': {'user_id': String userId},
      }:
        return run(() => accountDeletion(request, userId));
      // use case: the same sweep, sent by hand
      case {'type': 'account.sweep'}:
        return run(() => sweepOverdueDeletions(request));
      // use case: the sweep found this account still here past its date
      case {'type': 'account.deletion.overdue', 'userId': String userId}:
        return run(() => overdueAccountDeletion(request, userId));
      // use case: a new comment was created — render & enqueue push
      case {'type': 'comment.created'}:
        return run(() => commentNotification(request, event));
      // use case: someone's devices changed, so whoever talks to them should look
      case {'type': 'devices.changed'}:
        return run(() => devicesChanged(request, event));
      // use case: a route asked for a push
      case {'type': 'push.requested'}:
        return run(() => pushRequested(request, event));
      // use case: the hourly schedule, for the day's digests
      case {'type': 'push.digest'}:
        // the same clock: check-ins that are due, each in the morning of whoever
        // sends it, and once a day, deletions that didn't happen on their
        // day. Each on its own, so one failing doesn't cost the others their
        // run, and the hour is the schedule's, not a retry's.
        final sent = switch (record) {
          {'attributes': {'SentTimestamp': final String ms}} => switch (int.tryParse(ms)) {
            final int ms => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
            null => null,
          },
          _ => null,
        };
        final digests = await run(() => deliverDigests(request));
        final reminded = await run(() => remindOfCheckIns(request));
        final swept = await run(() => sweepOverdueDeletionsDaily(request, now: sent));
        return digests && reminded && swept;
      // use case: the assets pipeline finished processing an exercise
      // upload — persist its link + dimensions onto the exercise row
      case {'type': 'exercise.asset.processed'}:
        return run(() => exerciseAssetProcessed(request, event));
      // use case: a deploy finished; declare the database's pg_cron jobs
      case {'type': 'db.schedule'}:
        return run(() => declareDatabaseJobs(request));
      default:
        final type = switch (event) {
          {'type': final String type} => type,
          _ => 'no type',
        };
        _logger.warning('an event no handler takes: $type');
        return true;
    }
  }

  // Each record on its own: one that fails takes nothing else in its batch
  // with it, and only the ones to try again are named.
  final retry = <String>[];
  switch (payload) {
    // SQS
    case {'Records': List records}:
      for (final record in records) {
        if (await dispatch(record)) continue;
        if (record case {'messageId': final String id}) retry.add(id);
      }
    default:
      throw ArgumentError({'error': 'unexpected event', 'event': payload});
  }
  return _BatchResult(retry);
}
