import 'package:heart/globals/config.dart';
import 'package:heart/middleware/apple.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/models/apple.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

final _logger = logging.Logger('account-deletion');

/// How long a deletion on schedule has before it counts as overdue: past the
/// three deliveries the events queue gives it.
const _overdueGrace = Duration(hours: 1);

/// The hour of the day, UTC, the hourly schedule also sweeps for overdue
/// deletions: once a day is often enough, and an account that keeps failing
/// is then reported once a day, not every hour.
const overdueSweepHour = 9;

/// The most accounts one sweep sends. Far past what is ever overdue at once;
/// a sweep that fills it says so.
const _sweepLimit = 500;

/// Carries out [userId]'s deletion. With [onlyIfOverdue], the profile goes
/// only while its date still stands and has passed, and nothing is sent on
/// when it didn't go.
Future<void> accountDeletion(Request request, String userId, {bool onlyIfOverdue = false}) async {
  // The grant lives on the profile row this handler is about to delete, so it
  // is read before anything else happens rather than returned from the delete.
  final appleGrant = await request.profileService.getAppleGrant(userId: userId);

  // Delete the account's images from S3 before the DB cascade removes the
  // records: its workouts' photos, and its avatar, which no row lists.
  // S3 DELETE is idempotent so retries are safe.
  final keys = await request.imageDbService.getUserImageKeys(userId: userId);
  for (final key in [...keys, 'avatars/$userId']) {
    await request.imageStorageService.deleteObject(key: key);
  }

  // Last thing before the profile goes: a retry of anything above still finds
  // the grant to revoke, and once the row is gone there is nothing left that
  // needs it. Apple treats an already-revoked token the same as a fresh one,
  // so a retry that gets this far twice is harmless.
  if (appleGrant case AppleGrant(:final refreshToken, :final clientId)) {
    await request.apple.revokeGrant(refreshToken: refreshToken, clientId: clientId);
  }

  // Deleting the profile cascades to workouts, templates, workout_images, etc.
  if (onlyIfOverdue) {
    if (!await request.profileService.deleteOverdueAccount(userId: userId)) {
      // its owner called the deletion off while it was under way: the account
      // stays, without the photos and the Apple grant that had already gone
      _logger.severe(
        'the overdue deletion of $userId was called off part way: its photos are gone, the account is not',
      );
      return;
    }
  } else {
    await request.profileService.deleteAccount(userId: userId);
  }

  // Fan out to the firebase service for the FB Auth user delete. We do this
  // last so the local cleanup is durable even if FB is unreachable — SQS will
  // retry the firebase delete independently.
  await request.events.publish(
    queueUrl: request.config.firebaseEventsQueueUrl,
    message: {'type': 'account.delete', 'uid': userId},
  );
}

/// The sweep off the hourly schedule: it runs in one hour of the day and is
/// nothing in the others.
Future<void> sweepOverdueDeletionsDaily(Request request, {DateTime? now}) async {
  if ((now ?? DateTime.timestamp()).toUtc().hour != overdueSweepHour) return;
  await sweepOverdueDeletions(request);
}

/// Every account whose deletion date has passed and that is still here is
/// sent for deletion again (heart-api#510). Run once a day off the hourly
/// schedule, and by `account.sweep` when sent by hand. A scheduled deletion is
/// one event; one that fails is parked in the dead-letter queue, which nothing
/// reads, and nothing else would come back for the account. Each goes out as
/// an event of its own, and tomorrow's sweep finds what is still overdue.
Future<void> sweepOverdueDeletions(Request request) async {
  final overdue = await request.profileService.getOverdueDeletions(grace: _overdueGrace, limit: _sweepLimit);
  if (overdue.isEmpty) return;
  // loud on purpose: a deletion a person asked for didn't happen on its day
  _logger.severe(
    '${overdue.length}${overdue.length == _sweepLimit ? ' or more' : ''} account deletions are overdue and are being '
    'tried again: ${overdue.join(', ')}',
  );
  for (final userId in overdue) {
    await request.events.publish(
      queueUrl: request.config.eventsQueueUrl,
      message: {'type': 'account.deletion.overdue', 'userId': userId},
    );
  }
}

/// Consumes `account.deletion.overdue`: the deletion again, for an account
/// the sweep found past its date.
///
/// - An account with no profile left has had that part done by an earlier
///   try that stopped before the last step, so only the last step is sent.
/// - One whose deletion was called off since the sweep is left alone; the
///   delete itself checks again, for one called off while this runs.
/// - A failure is logged and kept here. These events arrive several to a
///   batch, and one thrown would send the whole batch round again, the other
///   accounts and whatever else shares it. Tomorrow's sweep is the retry.
Future<void> overdueAccountDeletion(Request request, String userId) async {
  try {
    final profile = await request.profileService.getProfile(userId);
    if (profile == null) {
      await request.events.publish(
        queueUrl: request.config.firebaseEventsQueueUrl,
        message: {'type': 'account.delete', 'uid': userId},
      );
      return;
    }
    final due = profile.scheduledForDeletionAt;
    if (due == null || !due.isBefore(DateTime.timestamp().subtract(_overdueGrace))) return;
    await accountDeletion(request, userId, onlyIfOverdue: true);
  } catch (e, st) {
    _logger.severe('the overdue deletion of $userId failed again and waits for the next sweep', e, st);
  }
}
