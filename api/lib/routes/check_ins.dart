import 'package:heart/core/handler.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/models/errors.dart';
import 'package:heart/notifications/topics.dart';
import 'package:heart_models/heart_models.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

final _logger = logging.Logger('check_ins');

/// `GET /check-in-schedules`: every schedule the caller set or was given.
Future<CheckInSchedules> getMyCheckInSchedules(Request req) => req.checkInService.getCheckInSchedules(req.userId);

/// Answers the schedule that stands, which is not the one sent when another of the
/// coach's devices has changed it since.
Future<Model> saveCheckInSchedule(Request req) async {
  final input = await CheckInScheduleIn.fromRequest(req);
  final (schedule, isNew) = await req.checkInService.saveCheckInSchedule(
    coachId: req.userId,
    schedule: input.schedule,
  );
  return switch (schedule) {
    null => throw const Conflict(
      code: 'schedule_removed',
      reason: 'this schedule was stopped after this change was made',
    ),
    final schedule when isNew => Created(schedule),
    final schedule => schedule,
  };
}

/// `204`, or the schedule when it stands all the same, changed after this.
Future<Model> removeCheckInSchedule(Request req) async {
  final input = CheckInScheduleRemoveIn.fromRequest(req);
  final stands = await req.checkInService.removeCheckInSchedule(
    coachId: req.userId,
    connectionId: input.connectionId,
    at: input.at,
  );
  return stands ?? (throw const NoContent());
}

/// Whether the client is reminded of what the coach asks. The coach is never told. Answers
/// the schedule, whose `reminders` is what stands.
Future<CheckInSchedule> setCheckInReminders(Request req) async {
  final input = await CheckInRemindersIn.fromRequest(req);
  return req.checkInService.setCheckInReminders(
    clientId: req.userId,
    connectionId: input.connectionId,
    on: input.on,
    at: input.at,
  );
}

/// `GET /connections/:connectionId/check-ins?since=&limit=`: what a client sent, for
/// both of them.
Future<CheckInChanges> getCheckIns(Request req) {
  final query = ChangesQuery.fromRequest(req);
  return req.checkInService.getCheckIns(
    userId: req.userId,
    connectionId: req.connectionIdInPath,
    since: query.since,
    limit: query.limit,
  );
}

/// Answers the check-in that stands. The coach hears of one they didn't have, and not of
/// a correction or the same one sent twice.
Future<Model> saveCheckIn(Request req) async {
  final input = await CheckInIn.fromRequest(req, id: req.rawPathParameters[#checkInId]!);
  final (:checkIn, :created, :arrived, :coachId) = await req.checkInService.saveCheckIn(input.checkIn);
  if (checkIn == null) {
    throw const Conflict(code: 'check_in_removed', reason: 'this check-in was taken back after this change was made');
  }
  if (arrived) await _tellCoach(req, coachId: coachId, checkIn: checkIn);
  return created ? Created(checkIn) : checkIn;
}

/// `204`, or the check-in when it stands all the same, changed after this removal.
Future<Model> removeCheckIn(Request req) async {
  final input = CheckInRemoveIn.fromRequest(req, id: req.rawPathParameters[#checkInId]!);
  final stands = await req.checkInService.removeCheckIn(clientId: req.userId, checkInId: input.id, at: input.at);
  return stands ?? (throw const NoContent());
}

/// The check-in is stored by now, and the coach's app finds it on its next read
/// anyway, so a push that can't go out doesn't make it look unsent.
Future<void> _tellCoach(Request req, {required String coachId, required CheckIn checkIn}) async {
  try {
    await req.events.publish(
      queueUrl: req.config.eventsQueueUrl,
      message: {
        'type': 'push.requested',
        'userId': coachId,
        'topic': PushTopic.checkInReceived.key,
        'name': ?req.user.displayName,
        'actorId': req.userId,
        'connectionId': checkIn.connectionId,
        'data': {'checkInId': checkIn.id, 'connectionId': checkIn.connectionId, 'clientId': req.userId},
      },
    );
  } catch (error, stack) {
    _logger.warning('could not tell $coachId of check-in ${checkIn.id}', error, stack);
  }
}
