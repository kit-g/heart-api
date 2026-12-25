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
/// are. Each plan answers for itself. An exercise the client doesn't have reaches them
/// as sending a program does, but only for a plan that will be taken, and a plan with
/// one nobody can pass on is refused rather than sent short.
Future<PlannedDaysSaved> planFor(Request req, String client) async {
  await _assertCoaching(req, client);
  final input = await CoachDayPlansIn.fromRequest(req);
  final screened = await req.dayPlanService.screenCoachDayPlans(
    coachId: req.userId,
    userId: client,
    planIds: [
      for (final plan in input.plans)
        if (CoachDayPlansIn.isAhead(plan)) plan.id,
    ],
    exerciseIds: {for (final plan in input.plans) ...plan.exerciseIds}.toList(),
  );
  final refused = <String, String>{
    for (final plan in input.plans)
      if (!CoachDayPlansIn.isAhead(plan))
        plan.id: 'invalid_day'
      else if (screened.refused[plan.id] case final String reason)
        plan.id: reason
      else if (!screened.exercises.containsAll(plan.exerciseIds))
        plan.id: 'unknown_exercise',
  };
  final (plans, uncopied) = await _forClient(req, client, [
    for (final plan in input.plans)
      if (!refused.containsKey(plan.id)) plan,
  ]);
  refused.addAll(uncopied);

  final stand = <PlannedDay>[];
  if (plans.isNotEmpty) {
    final (:saved, :changed, :connectionId) = await req.dayPlanService.saveCoachDayPlans(
      coachId: req.userId,
      userId: client,
      plans: plans,
    );
    stand.addAll(saved.plans);
    refused.addAll({for (final (:id, :reason) in saved.refused) id: reason});
    if (changed.isNotEmpty) {
      await _tellClient(req, client: client, planId: changed.first, connectionId: connectionId);
    }
  }
  return PlannedDaysSaved(
    plans: stand,
    refused: [
      for (final plan in input.plans)
        if (refused[plan.id] case final String reason) (id: plan.id, reason: reason),
    ],
  );
}

/// [plans] with every exercise as [client] has it, and why any couldn't be made so. The
/// client has room for only so many exercises of their own: when one plan brings too
/// many, it is refused and the others still go.
Future<(List<PlannedDay>, Map<String, String>)> _forClient(Request req, String client, List<PlannedDay> plans) async {
  if (plans.isEmpty) return (plans, const <String, String>{});
  Future<Map<String, String>> match(Iterable<PlannedDay> plans) {
    return req.coachLibraryService.matchExercisesForStudent(
      ids: {for (final plan in plans) ...plan.exerciseIds}.toList(),
      coachId: req.userId,
      studentId: client,
    );
  }

  final exercises = <String, String>{};
  final refused = <String, String>{};
  try {
    exercises.addAll(await match(plans));
  } on ApiException {
    for (final plan in plans) {
      try {
        exercises.addAll(await match([plan]));
      } on ApiException {
        refused[plan.id] = 'exercise_limit';
      }
    }
  }
  final others = {
    for (final MapEntry(:key, :value) in exercises.entries)
      if (key != value) value,
  };
  final theirs = switch (others.isEmpty) {
    true => const <String, Map<String, dynamic>>{},
    false => await req.dayPlanService.exercisesInBrief(userId: client, ids: others.toList()),
  };
  return (
    [
      for (final plan in plans)
        if (!refused.containsKey(plan.id)) plan.forClient(exercises, theirs),
    ],
    refused,
  );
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

extension on PlannedDay {
  Map<String, dynamic> get _template => (toMap()['template'] as Map).cast<String, dynamic>();

  List<Map<String, dynamic>> get _rows {
    return [
      if (_template['exercises'] case final List rows)
        for (final row in rows)
          if (row is Map && row['exercise'] != null) row.cast<String, dynamic>(),
    ];
  }

  /// Every exercise it names, a share's `of` included, as Postgres spells an id.
  Set<String> get exerciseIds {
    return {
      for (final row in _rows) ...[
        ?_exerciseId(row['exercise']),
        if (row['sets'] case final List sets)
          for (final set in sets)
            if (set case {'target': {'of': final String of}}) of.toLowerCase(),
      ],
    };
  }

  /// This plan with each exercise as the client has it, by [exercises], and without the
  /// coach's filing. One that became another is what [theirs] says it is, and nothing the
  /// coach's own said about it.
  PlannedDay forClient(Map<String, String> exercises, Map<String, Map<String, dynamic>> theirs) {
    Map<String, dynamic> row(Map<String, dynamic> row) {
      final became = theirs[exercises[_exerciseId(row['exercise'])]];
      return {
        ...(remapIds(row, exercises)! as Map).cast<String, dynamic>(),
        'exercise': ?became,
      };
    }

    return PlannedDay.raw(
      id: id,
      day: day,
      templateId: templateId,
      updatedAt: updatedAt,
      content: {
        ...withoutFiling(_template),
        'exercises': [for (final each in _rows) row(each)],
      },
    );
  }
}

String? _exerciseId(Object? exercise) {
  return switch (exercise) {
    final String id || {'id': final String id} => id.toLowerCase(),
    _ => null,
  };
}
