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

Future<void> accountDeletion(Request request, String userId) async {
  // The grant lives on the profile row this handler is about to delete, so it
  // is read before anything else happens rather than returned from the delete.
  final appleGrant = await request.profileService.getAppleGrant(userId: userId);

  // Delete workout images from S3 before the DB cascade removes the records.
  // S3 DELETE is idempotent so retries are safe.
  final keys = await request.imageDbService.getUserImageKeys(userId: userId);
  for (final key in keys) {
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
  await request.profileService.deleteAccount(userId: userId);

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
/// schedule, and by `account.sweep` when sent by hand. A scheduled deletion is one event; after three failed
/// deliveries the queue drops it, and nothing else would ever come back for
/// the account. Each goes out as its own event, so one that fails again takes
/// nobody else with it, and tomorrow's sweep finds it still overdue.
Future<void> sweepOverdueDeletions(Request request) async {
  final overdue = await request.profileService.getOverdueDeletions(grace: _overdueGrace);
  if (overdue.isEmpty) return;
  // loud on purpose: a deletion a person asked for didn't happen on its day
  _logger.severe('${overdue.length} account deletions are overdue and are being tried again: ${overdue.join(', ')}');
  for (final userId in overdue) {
    await request.events.publish(
      queueUrl: request.config.eventsQueueUrl,
      message: {'type': 'account.deletion.overdue', 'userId': userId},
    );
  }
}

/// Consumes `account.deletion.overdue`: deletes the account if it is still
/// overdue. Checked again here because the sweep saw it a moment ago, and its
/// owner may have called the deletion off since.
Future<void> overdueAccountDeletion(Request request, String userId) async {
  final still = await request.profileService.getOverdueDeletions(grace: _overdueGrace, userId: userId, limit: 1);
  if (still.isEmpty) return;
  await accountDeletion(request, userId);
}
