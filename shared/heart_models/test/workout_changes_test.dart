import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

void main() {
  test('a change page reads back as it was written', () {
    final workout = Workout.fromJson({
      'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6',
      'name': 'Push',
      'start': '2026-12-01T18:00:00.000Z',
      'exercises': <Object>[],
    });
    final page = WorkoutChangesPage(
      workouts: [workout],
      deleted: [(id: '0198c1a2-b3c4-7d5e-8f60-718293a4b5c7', deletedAt: DateTime.utc(2026, 12, 2))],
      cursor: 'NDJ8MDE5OGMx',
      hasMore: false,
    );
    final read = WorkoutChangesPage.fromJson(page.toMap());
    expect(read.workouts.single.id, workout.id);
    expect(read.deleted.single, (id: '0198c1a2-b3c4-7d5e-8f60-718293a4b5c7', deletedAt: DateTime.utc(2026, 12, 2)));
    expect(read.cursor, 'NDJ8MDE5OGMx');
    expect(read.hasMore, isFalse);
  });

  test('an empty feed has no cursor, and nothing to read', () {
    final read = WorkoutChangesPage.fromJson({'workouts': <Object>[], 'deleted': <Object>[], 'hasMore': false});
    expect(read.workouts, isEmpty);
    expect(read.deleted, isEmpty);
    expect(read.cursor, isNull);
    expect(
      WorkoutChangesPage(workouts: const [], deleted: const [], hasMore: false).toMap().containsKey('cursor'),
      isFalse,
    );
  });
}
