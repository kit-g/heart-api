import 'package:heart/core/handler.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/inputs/inputs.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:relic/relic.dart';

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
  final stands = await req.dayPlanService.removeDayPlan(userId: req.userId, planId: input.id, at: input.at);
  return stands ?? (throw const NoContent());
}
