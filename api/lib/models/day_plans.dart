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
  /// since: then it stands, and is returned. [workoutId] is the workout it was
  /// started as, when it was.
  Future<PlannedDay?> removeDayPlan({required String userId, required String planId, DateTime? at, String? workoutId});

  /// Hides a standing plan from [userId]'s coaches, as of [at], or shows it again.
  Future<void> hideDayPlan({required String userId, required String planId, required bool hidden, DateTime? at});

  /// Why any of [planIds] can't be taken from [coachId], and which of [exerciseIds]
  /// could reach [userId]: what to ask before copying anything to them.
  Future<({Map<String, String> refused, Set<String> exercises})> screenCoachDayPlans({
    required String coachId,
    required String userId,
    required List<String> planIds,
    required List<String> exerciseIds,
  });

  /// What each of [ids] is to [userId], as a template names an exercise.
  Future<Map<String, Map<String, dynamic>>> exercisesInBrief({required String userId, required List<String> ids});

  /// Stores [plans] as [coachId]'s for [userId]. [changed] are those this wrote, and
  /// [connectionId] the live connection it was done under.
  Future<({PlannedDaysSaved saved, Set<String> changed, String? connectionId})> saveCoachDayPlans({
    required String coachId,
    required String userId,
    required List<PlannedDay> plans,
  });

  /// Takes back [coachId]'s plan as of [at], unless the client changed it since: then
  /// it stands, and is returned.
  Future<PlannedDay?> removeCoachDayPlan({
    required String coachId,
    required String userId,
    required String planId,
    DateTime? at,
  });

  /// What [coachId] may read of [userId]'s plans, between two days inclusive. Only a
  /// coach reads them.
  Future<ClientPlannedDays> getCoachDayPlans({
    required String coachId,
    required String userId,
    DateTime? from,
    DateTime? to,
    String? cursor,
    int limit = 30,
  });
}
