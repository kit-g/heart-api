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

  test("a workout this build can't read is set aside, and the rest of the page still reads", () {
    final page = WorkoutChangesPage.fromJson({
      'workouts': [
        {'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6', 'name': 'Push', 'start': '2026-12-01T18:00:00.000Z'},
        {'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c8', 'start': 'not a time'},
      ],
      'deleted': [
        {'id': 'w-2', 'deletedAt': null},
        {'id': 'w-3', 'deletedAt': 'garbled'},
        {'deletedAt': '2026-12-01T00:00:00.000Z'},
      ],
      'cursor': 42,
      'hasMore': true,
    });
    expect(page.workouts.single.name, 'Push');
    expect(page.unread.single['id'], '0198c1a2-b3c4-7d5e-8f60-718293a4b5c8');
    expect(page.deleted.map((gone) => gone.id), ['w-2', 'w-3'], reason: 'a deletion is its id');
    expect(page.cursor, isNull);
    expect((page.toMap()['workouts'] as List).last, {
      'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c8',
      'start': 'not a time',
    });
  });

  test('a stored workout without a name reads', () {
    final workout = Workout.fromRow({
      'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6',
      'name': null,
      'started_at': DateTime.utc(2026, 12, 1),
      'exercises': <Object>[],
    }, imageUrl: (key) => key);
    expect(workout.name, isNull);
  });
}
