import 'package:heart_models/heart_models.dart';

import 'changes.dart';

/// Workouts planned for days to come (heart-api#546). API-side, like
/// [SkipService]: the app keeps its plans in its own local database.
abstract interface class DayPlanService {
  /// [userId]'s plans changed since a cursor, and those removed; with none,
  /// from the beginning.
  Future<PlannedDayChanges> getDayPlans({required String userId, ChangeCursor? since, int limit = 100});

  /// Stores [plan], unless a later change to it already stands. Returns the one
  /// that stands and whether it is new; null when a later removal does.
  Future<(PlannedDay?, bool created)> saveDayPlan({required String userId, required PlannedDay plan});

  /// Takes the plan away as of [at], now without one, unless it was changed
  /// since: then it stands, and is returned.
  Future<PlannedDay?> removeDayPlan({required String userId, required String planId, DateTime? at});
}
