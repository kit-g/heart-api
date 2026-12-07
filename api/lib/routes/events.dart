import 'dart:convert';

import 'package:heart/events/account_deletion.dart';
import 'package:heart/events/comment_notification.dart';
import 'package:heart/events/database_jobs.dart';
import 'package:heart/events/devices_changed.dart';
import 'package:heart/events/exercise_asset.dart';
import 'package:heart/events/pushes.dart';
import 'package:heart/events/uploads.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/db/db.dart' show apiExceptionForDbError;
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
class EventBatchResult implements Model {
  final List<String> retry;

  const new(this.retry);

  @override
  Map<String, dynamic> toMap() => {
    'batchItemFailures': [
      for (final id in retry) {'itemIdentifier': id},
    ],
  };
}

/// The status of a failed AWS call, read off the error the signer throws.
int? _awsStatus(AWSHttpException e) {
  return switch (RegExp(r'AWS API Error: (\d{3})').firstMatch('${e.underlyingException}')) {
    final RegExpMatch match => int.parse(match[1]!),
    null => null,
  };
}

/// Whether [error] will fail the same way however often the record is tried:
/// the caller's mistake, a shape this build can't read, a row that will never
/// resolve, an AWS answer that isn't a moment's trouble.
bool _permanent(Object error) {
  return switch (error) {
    ApiException(:final statusCode) => statusCode >= 400 && statusCode < 500,
    TypeError() || FormatException() || ArgumentError() => true,
    AWSHttpException() => switch (_awsStatus(error)) {
      final int status => status >= 400 && status < 500 && status != 408 && status != 429,
      null => false,
    },
    _ => apiExceptionForDbError(error) != null,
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

  // Awaited by the handlers it is passed to: the Lambda runtime may freeze
  // as soon as the response is returned, so an un-awaited DLQ write can be
  // dropped silently.
  Future<String> onError(Object error, [StackTrace? st]) async {
    return sqs.sendJsonMessage(
      queueUrl: request.config.eventsDlq,
      message: {
        'error': error.toString(),
        'stacktrace': st?.toString(),
        'event': payload,
      },
    );
  }

  /// Runs one record and says whether it is done with. A permanent failure
  /// ([_permanent]) is: retrying cannot change it, so it is written to the
  /// dead-letter queue and the record goes. Anything else (a pool timeout, an
  /// S3 5xx) is not, and the record is delivered again, alone; past its tries
  /// SQS parks it in the dead-letter queue.
  Future<bool> runRecord(Future<void> Function() handle) async {
    try {
      await handle();
      return true;
    } catch (e, st) {
      // a FormatException's own text quotes the input around the fault
      final said = e is FormatException ? 'FormatException: ${e.message}' : e;
      if (!_permanent(e)) {
        _logger.severe('an event record failed and is delivered again', said, st);
        return false;
      }
      _logger.warning('permanent failure on an event record; not retrying', said, st);
      try {
        await onError(e, st);
      } catch (dlqFailure, dlqSt) {
        // The DLQ being unreachable is its own incident, and redelivering a
        // record that can never succeed would not fix it. Keep the decision
        // ("permanent, stop") and leave the louder trace in the log.
        _logger.severe('could not write the DLQ record for $said', dlqFailure, dlqSt);
      }
      return true;
    }
  }

  /// One record's event, dispatched. A body that isn't an event is the
  /// sender's mistake, and permanent.
  Future<void> dispatch(Object? record) async {
    final event = switch (record) {
      {'body': final String body} => jsonDecode(body),
      _ => throw ArgumentError('an SQS record without a body'),
    };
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
        await imageUpload(request, bucket, key, onError: onError);
      // use case: account deletion Scheduler callback
      case {
        'Event': 'AccountDeletion',
        'Payload': {'user_id': String userId},
      }:
        await accountDeletion(request, userId);
      // use case: the same sweep, sent by hand
      case {'type': 'account.sweep'}:
        await sweepOverdueDeletions(request);
      // use case: the sweep found this account still here past its date
      case {'type': 'account.deletion.overdue', 'userId': String userId}:
        await overdueAccountDeletion(request, userId);
      // use case: a new comment was created — render & enqueue push
      case {'type': 'comment.created'}:
        await commentNotification(request, event);
      // use case: someone's devices changed, so whoever talks to them should look
      case {'type': 'devices.changed'}:
        await devicesChanged(request, event);
      // use case: a route asked for a push
      case {'type': 'push.requested'}:
        await pushRequested(request, event);
      // use case: the hourly schedule, for the day's digests
      case {'type': 'push.digest'}:
        await deliverDigests(request);
        // the same clock, once a day: deletions that didn't happen on their day
        await sweepOverdueDeletionsDaily(request);
      // use case: the assets pipeline finished processing an exercise
      // upload — persist its link + dimensions onto the exercise row
      case {'type': 'exercise.asset.processed'}:
        await exerciseAssetProcessed(request, event);
      // use case: a deploy finished; declare the database's pg_cron jobs
      case {'type': 'db.schedule'}:
        await declareDatabaseJobs(request);
      default:
        _logger.warning(
          'an event no handler takes: ${switch (event) {
            {'type': final String type} => type,
            _ => 'no type',
          }}',
        );
    }
  }

  // Each record on its own: one that fails takes nothing else in its batch
  // with it, and only the ones to try again are named.
  final retry = <String>[];
  switch (payload) {
    // SQS
    case {'Records': List records}:
      for (final record in records) {
        if (await runRecord(() => dispatch(record))) continue;
        if (record case {'messageId': final String id}) retry.add(id);
      }
    default:
      throw ArgumentError({'error': 'unexpected event', 'event': payload});
  }
  return EventBatchResult(retry);
}
