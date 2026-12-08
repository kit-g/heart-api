import 'misc.dart';
import 'tolerant.dart';
import 'workout.dart';

/// A workout deleted since the cursor a page was asked from.
typedef DeletedWorkout = ({String id, DateTime deletedAt});

/// One page of the user's own workout change feed: the workouts created or
/// changed since a cursor, whole as they stand now, and those deleted, oldest
/// change first (heart-api#542).
abstract interface class WorkoutChangesPage implements Model {
  List<Workout> get workouts;

  /// The changed workouts this build could not read, as they arrived. Their
  /// ids say which copies on the device are out of date.
  List<Map> get unread;

  List<DeletedWorkout> get deleted;

  /// Opaque: passed back as the next page's `since`.
  String? get cursor;

  bool get hasMore;

  factory({
    required List<Workout> workouts,
    List<Map> unread,
    required List<DeletedWorkout> deleted,
    String? cursor,
    required bool hasMore,
  }) = _WorkoutChangesPage.new;

  factory fromJson(Map json) {
    final read = readEach(switch (json['workouts']) {
      final List list => list,
      _ => const [],
    }, Workout.fromJson);
    return _WorkoutChangesPage(
      workouts: read.items,
      unread: read.unread,
      deleted: [
        if (json['deleted'] case final List deleted)
          for (final gone in deleted)
            // a deletion is its id: a time this build can't read is no reason to keep the workout
            if (gone case {'id': final String id})
              (
                id: id,
                deletedAt:
                    switch (gone['deletedAt']) {
                      final String at => DateTime.tryParse(at),
                      _ => null,
                    } ??
                    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
              ),
      ],
      cursor: switch (json['cursor']) {
        final String cursor => cursor,
        _ => null,
      },
      hasMore: json['hasMore'] == true,
    );
  }
}

class _WorkoutChangesPage implements WorkoutChangesPage {
  @override
  final List<Workout> workouts;
  @override
  final List<Map> unread;
  @override
  final List<DeletedWorkout> deleted;
  @override
  final String? cursor;
  @override
  final bool hasMore;

  const new({
    required this.workouts,
    this.unread = const [],
    required this.deleted,
    this.cursor,
    required this.hasMore,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'workouts': [for (final workout in workouts) workout.toMap(), ...unread],
      'deleted': [
        for (final (:id, :deletedAt) in deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?cursor,
      'hasMore': hasMore,
    };
  }
}
