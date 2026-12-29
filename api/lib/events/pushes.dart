import 'package:heart/middleware/database.dart';
import 'package:heart/models/check_ins.dart';
import 'package:heart/notifications/notifier.dart';
import 'package:heart/notifications/topics.dart';
import 'package:logging/logging.dart' as logging;
import 'package:heart_models/heart_models.dart';
import 'package:relic/relic.dart';

final _logger = logging.Logger('pushes');

/// The evening's hour a daily push goes out at, in the person's own time.
const _digestHour = 18;

/// The hours, by the client's own clock, a check-in's reminder goes out between: at the
/// first, or at a later one if the schedule missed it or the coach only just asked, and
/// never at night.
const _reminderHours = (from: 9, to: 21);

/// Consumes a `push.requested` event off the API's events queue: a route asks for
/// a push and gets on with answering. An unknown topic is a message from a newer
/// deploy during a rollout, and is dropped. `variant` picks a topic's wording, such
/// as which kind of thing a reaction is on.
Future<void> pushRequested(Request req, Map event) async {
  final topic = PushTopic.of(event['topic'] as String);
  if (topic == null) return;
  await req.notify(
    userId: event['userId'] as String,
    topic: topic,
    name: event['name'] as String?,
    variant: event['variant'] as String? ?? 'title',
    data: {
      for (final MapEntry(:key, :value) in ((event['data'] as Map?) ?? const {}).entries) '$key': '$value',
    },
    connectionId: event['connectionId'] as String?,
    actorId: event['actorId'] as String?,
  );
}

/// The hourly schedule: sends what's owed to people whose evening it is.
///
/// The claim has already removed every row it returns, so a redelivery finds
/// nothing to send. One person's failed send is theirs alone, and the rest of the
/// evening still goes out.
Future<void> deliverDigests(Request req) async {
  final due = await req.pushService.claimDueDigests(localHour: _digestHour);
  for (final (:userId, :topic) in due) {
    if (PushTopic.of(topic) case final PushTopic known) {
      try {
        await req.deliverDigest(userId: userId, topic: known);
      } catch (e, st) {
        _logger.warning('could not send a $topic digest to $userId', e, st);
      }
    }
  }
}

/// How many reminders are claimed at a time: what a run cut short can lose. The next one
/// sends the rest.
const _remindersAtOnce = 25;

/// The hourly schedule: reminds each client whose check-in is due, by their own clock. As
/// with the digests, the claim has marked every one it returns, and one failed send is
/// that person's alone.
Future<void> remindOfCheckIns(Request req) async {
  final due = await req.checkInService.dueCheckInReminders(
    fromHour: _reminderHours.from,
    toHour: _reminderHours.to,
  );
  for (var sent = 0; sent < due.length; sent += _remindersAtOnce) {
    final some = due.skip(sent).take(_remindersAtOnce).toList();
    for (final reminder in await req.checkInService.claimCheckInReminders(some)) {
      await _remind(req, reminder);
    }
  }
}

Future<void> _remind(Request req, CheckInReminder reminder) async {
  final (:clientId, :coachId, :connectionId, :dueOn, today: _) = reminder;
  try {
    await req.notify(
      userId: clientId,
      topic: .checkInDue,
      connectionId: connectionId,
      actorId: coachId,
      data: {'connectionId': connectionId, 'dueOn': PlannedDay.dateOf(dueOn)},
    );
  } catch (e, st) {
    _logger.warning('could not remind $clientId of a check-in', e, st);
  }
}
