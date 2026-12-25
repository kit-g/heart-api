import 'package:heart/core/handler.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/models/errors.dart';
import 'package:heart/models/program_copy.dart';
import 'package:heart/notifications/topics.dart';
import 'package:heart_models/heart_models.dart';
import 'package:logging/logging.dart' as logging;
import 'package:relic/relic.dart';

final _logger = logging.Logger('day_plans');

/// `GET /day-plans?since=&limit=`: the user's planned days that changed since a
/// cursor, and those removed; without one, from the beginning.
Future<PlannedDayChanges> getMyDayPlans(Request req) {
  final query = ChangesQuery.fromRequest(req);
  return req.dayPlanService.getDayPlans(userId: req.userId, since: query.since, limit: query.limit);
}

Future<Model> saveDayPlan(Request req) => saveDayPlanById(req, req.rawPathParameters[#planId]!);

/// Answers the plan that stands, which is not the one sent when another device
/// has changed it since.
Future<Model> saveDayPlanById(Request req, String planId) async {
  final input = await DayPlanIn.fromRequest(req, id: planId);
  final (plan, isNew) = await req.dayPlanService.saveDayPlan(userId: req.userId, plan: input.plan);
  return switch (plan) {
    null => throw const Conflict(code: 'plan_removed', reason: 'this plan was removed after this change was made'),
    final plan when isNew => Created(plan),
    final plan => plan,
  };
}

Future<Model> removeDayPlan(Request req) => removeDayPlanById(req, req.rawPathParameters[#planId]!);

/// `204`, or the plan when it stands all the same, changed after this removal.
Future<Model> removeDayPlanById(Request req, String planId) async {
  final input = DayPlanRemoveIn.fromRequest(req, id: planId);
  final stands = await req.dayPlanService.removeDayPlan(
    userId: req.userId,
    planId: input.id,
    at: input.at,
    workoutId: input.workoutId,
  );
  return stands ?? (throw const NoContent());
}

Future<Model> hideDayPlan(Request req) async {
  final input = await DayPlanHideIn.fromRequest(req, id: req.rawPathParameters[#planId]!);
  await req.dayPlanService.hideDayPlan(userId: req.userId, planId: input.id, hidden: true, at: input.at);
  throw const NoContent();
}

Future<Model> unhideDayPlan(Request req) async {
  final id = DayPlanRemoveIn.fromRequest(req, id: req.rawPathParameters[#planId]!).id;
  await req.dayPlanService.hideDayPlan(userId: req.userId, planId: id, hidden: false);
  throw const NoContent();
}

/// What a coach reads of a client's planned days.
Future<ClientPlannedDays> getClientDayPlans(Request req) {
  final query = ClientDayPlansQuery.fromRequest(req);
  return req.dayPlanService.getCoachDayPlans(
    coachId: req.userId,
    userId: req.rawPathParameters[#targetUserId]!,
    from: query.from,
    to: query.to,
    cursor: query.page.cursor,
    limit: query.page.limit,
  );
}

Future<PlannedDaysSaved> planForClient(Request req) => planFor(req, req.rawPathParameters[#targetUserId]!);

/// A coach plans days for a client, and the client is told once, however many there
/// are. An exercise the client doesn't have reaches them as sending a program does,
/// and a plan with one nobody can pass on is refused rather than sent short.
Future<PlannedDaysSaved> planFor(Request req, String client) async {
  await _assertCoaching(req, client);
  final input = await CoachDayPlansIn.fromRequest(req);
  final sent = {for (final plan in input.plans) plan.id: plan.toMap()['template'] as Map<String, dynamic>};
  final exercises = await req.coachLibraryService.matchExercisesForStudent(
    ids: idsIn(sent.values.toList()).toList(),
    coachId: req.userId,
    studentId: client,
  );
  final plans = <PlannedDay>[];
  final refused = <RefusedPlan>[];
  for (final plan in input.plans) {
    switch (sent[plan.id]!.toClientTemplate(exercises)) {
      case null:
        refused.add((id: plan.id, reason: 'unknown_exercise'));
      case final template:
        plans.add(
          PlannedDay.raw(
            id: plan.id,
            day: plan.day,
            templateId: plan.templateId,
            updatedAt: plan.updatedAt,
            content: template,
          ),
        );
    }
  }
  if (plans.isEmpty) return PlannedDaysSaved(plans: const [], refused: refused);

  final (:saved, :changed, :connectionId) = await req.dayPlanService.saveCoachDayPlans(
    coachId: req.userId,
    userId: client,
    plans: plans,
  );
  if (changed.isNotEmpty) {
    await _tellClient(req, client: client, planId: changed.first, connectionId: connectionId);
  }
  return PlannedDaysSaved(plans: saved.plans, refused: [...refused, ...saved.refused]);
}

/// `204`, or the plan when the client changed it after this removal and it stands.
Future<Model> removePlanForClient(Request req) async {
  final client = req.rawPathParameters[#targetUserId]!;
  await _assertCoaching(req, client);
  final input = DayPlanRemoveIn.fromRequest(req, id: req.rawPathParameters[#planId]!);
  final stands = await req.dayPlanService.removeCoachDayPlan(
    coachId: req.userId,
    userId: client,
    planId: input.id,
    at: input.at,
  );
  return stands ?? (throw const NoContent());
}

Future<void> _assertCoaching(Request req, String client) async {
  if (!await req.programChangeService.canLogFor(coachId: req.userId, studentId: client)) {
    throw const Forbidden(reason: 'You can only plan for a client you are coaching.');
  }
}

/// The plans are theirs by now, and their app finds them on its next read anyway, so
/// a push that can't go out doesn't make them look unsaved.
Future<void> _tellClient(
  Request req, {
  required String client,
  required String planId,
  required String? connectionId,
}) async {
  try {
    await req.events.publish(
      queueUrl: req.config.eventsQueueUrl,
      message: {
        'type': 'push.requested',
        'userId': client,
        'topic': PushTopic.plansReceived.key,
        'name': ?req.user.displayName,
        'actorId': req.userId,
        'connectionId': ?connectionId,
        'data': {'planId': planId, 'coachId': req.userId},
      },
    );
  } catch (error, stack) {
    _logger.warning('could not tell $client of planned day $planId', error, stack);
  }
}

extension on Map<String, dynamic> {
  /// This planned workout with each exercise as the client has it, by [exercises], or
  /// null when it names one they can't be given. One that became another says only
  /// what an exercise is, and nothing the coach's own said about it.
  Map<String, dynamic>? toClientTemplate(Map<String, String> exercises) {
    final rows = switch (this['exercises']) {
      final List rows => rows,
      _ => const <Object?>[],
    };
    final known = {for (final MapEntry(:key, :value) in exercises.entries) key.toLowerCase(): value};
    final mapped = <Object?>[];
    for (final row in rows) {
      switch (row) {
        case {'exercise': final Object exercise}:
          final id = switch (exercise) {
            final String id => id,
            {'id': final String id} => id,
            _ => '',
          };
          final theirs = known[id.toLowerCase()];
          if (theirs == null) return null;
          final moved = (remapIds(row, exercises)! as Map).cast<String, dynamic>();
          mapped.add({
            ...moved,
            'exercise': switch (exercise) {
              final Map own when theirs != id => {
                'id': theirs,
                for (final key in const ['name', 'category', 'target']) key: ?own[key],
              },
              _ => moved['exercise'],
            },
          });
        default:
          mapped.add(row);
      }
    }
    return {...this, 'exercises': mapped};
  }
}
