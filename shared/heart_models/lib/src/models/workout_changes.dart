import 'misc.dart';
import 'workout.dart';

/// A workout deleted since the cursor a page was asked from.
typedef DeletedWorkout = ({String id, DateTime deletedAt});

/// One page of the user's own workout change feed (`GET /workouts/changes`):
/// the workouts created or changed since a cursor, whole as they stand now,
/// and the ids of those deleted, oldest change first (heart-api#542).
///
/// Pass [cursor] back as `since` for the next page. Without `since`, the feed
/// starts from the beginning: every workout the user has. While [hasMore],
/// ask again straight away.
abstract interface class WorkoutChangesPage implements Model {
  List<Workout> get workouts;

  List<DeletedWorkout> get deleted;

  /// Where the next page starts; opaque. Null only when the feed has never had
  /// anything to report, the same as starting from the beginning.
  String? get cursor;

  bool get hasMore;

  factory({
    required List<Workout> workouts,
    required List<DeletedWorkout> deleted,
    String? cursor,
    required bool hasMore,
  }) = _WorkoutChangesPage.new;

  factory fromJson(Map json) {
    return _WorkoutChangesPage(
      workouts: [
        for (final workout in (json['workouts'] as List? ?? const []))
          if (workout is Map) Workout.fromJson(workout),
      ],
      deleted: [
        for (final gone in (json['deleted'] as List? ?? const []))
          if (gone case {'id': final String id, 'deletedAt': final String at}) (id: id, deletedAt: DateTime.parse(at)),
      ],
      cursor: json['cursor'] as String?,
      hasMore: json['hasMore'] == true,
    );
  }
}

class _WorkoutChangesPage implements WorkoutChangesPage {
  @override
  final List<Workout> workouts;
  @override
  final List<DeletedWorkout> deleted;
  @override
  final String? cursor;
  @override
  final bool hasMore;

  const new({required this.workouts, required this.deleted, this.cursor, required this.hasMore});

  @override
  Map<String, dynamic> toMap() {
    return {
      'workouts': [for (final workout in workouts) workout.toMap()],
      'deleted': [
        for (final (:id, :deletedAt) in deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?cursor,
      'hasMore': hasMore,
    };
  }
}
