@Tags(['db'])
library;

import 'package:heart/db/db.dart' show apiExceptionForDbError;
import 'package:heart/models/errors.dart';
import 'package:heart/models/workouts.dart';
import 'package:heart_models/heart_models.dart'
    show SetSides, SetType, TargetRange, Workout, WorkoutPause, timestampOfUuidV7, uuidV7;
import 'package:postgres/postgres.dart' show ServerException, Sql;
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Full integration coverage of the `ApiWorkoutService` query strings against a
/// live Postgres: create/read/list/update/patch/delete, plus the owner- and
/// connection-based access rules the SQL encodes.
///
/// Tagged `db` — skipped by the default `dart test`. Run with:
///   dart test --run-skipped -t db
void main() {
  final h = _Harness();

  late String ownerId;
  late String peerId; // connected to owner
  late String strangerId; // not connected
  late String listOwnerId; // isolated, for pagination

  String imageUrl(String key) => 'https://cdn.test/$key';

  /// A create/update request body referencing [exerciseId] (a seeded row's
  /// uuid — the only reference the SQL resolves since the id cutover).
  WorkoutRequest req(
    String userId, {
    required String name,
    required DateTime start,
    DateTime? end,
    required String exerciseId,
  }) {
    return WorkoutRequest(
      userId: userId,
      body: {
        'name': name,
        'start': start.toIso8601String(),
        if (end != null) 'end': end.toIso8601String(),
        'exercises': [
          {
            'exercise': exerciseId,
            'order': 0,
            'sets': [
              {'weight': 100, 'reps': 5, 'completed': true},
            ],
          },
        ],
      },
    );
  }

  setUpAll(() async {
    await h.setupDatabase();
    ownerId = await h.seedProfile();
    peerId = await h.seedProfile();
    strangerId = await h.seedProfile();
    listOwnerId = await h.seedProfile();
    await h.seedConnection(initiator: peerId, target: ownerId);
  });

  tearDownAll(h.teardownDatabase);

  group('createWorkout', () {
    test('a workout stuffed past the DB set ceiling gets a 400, not a 500', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final stuffed = WorkoutRequest(
        userId: ownerId,
        body: {
          'name': 'Stuffed',
          'start': DateTime.utc(2026, 7, 25, 10).toIso8601String(),
          'exercises': [
            {
              'exercise': exId,
              'order': 0,
              'sets': [
                for (var n = 0; n < 1001; n++) {'weight': 100, 'reps': 5, 'completed': true},
              ],
            },
          ],
        },
      );

      await expectLater(
        h.db.createWorkout(userId: ownerId, body: stuffed, imageUrl: imageUrl),
        throwsA(isA<BadRequest>()),
      );
      // the refused write left no workout behind
      final count = await h.exec(
        "SELECT count(*)::int AS n FROM workouts WHERE user_id = @id AND name = 'Stuffed'",
        {'id': ownerId},
      );
      expect(count.first.toColumnMap()['n'], 0);
    });

    test('a workout stuffed with set-less exercise entries gets a 400, not a 500', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final stuffed = WorkoutRequest(
        userId: ownerId,
        body: {
          'name': 'Exercise-stuffed',
          'start': DateTime.utc(2026, 7, 25, 10).toIso8601String(),
          'exercises': [
            // empty sets, so the sets ceiling never sees these — the
            // workout_exercises ceiling must
            for (var n = 0; n < 1001; n++) {'exercise': exId, 'order': n, 'sets': <Object>[]},
          ],
        },
      );

      await expectLater(
        h.db.createWorkout(userId: ownerId, body: stuffed, imageUrl: imageUrl),
        throwsA(isA<BadRequest>()),
      );
    });

    test('persists the workout with its resolved exercise and set', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);

      final (created, isNew) = await h.db.createWorkout(
        userId: ownerId,
        body: req(
          ownerId,
          name: 'New workout',
          start: DateTime.utc(2026, 7, 25, 10),
          end: DateTime.utc(2026, 7, 25, 11),
          exerciseId: exId,
        ),
        imageUrl: imageUrl,
      );

      expect(created.name, 'New workout');
      expect(created.start.toUtc(), DateTime.utc(2026, 7, 25, 10));
      expect(created.end?.toUtc(), DateTime.utc(2026, 7, 25, 11));
      expect(created.length, 1); // one exercise
      expect(created.first.exercise.name, exName);
      expect(created.first.length, 1); // one set
      expect(isNew, isTrue); // no client id was sent, so a fresh workout is always minted
    });

    test('retrying the same workout id (and its child ids) is idempotent', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final workoutId = uuidV7();
      final exerciseId = uuidV7();
      final setId = uuidV7();

      WorkoutRequest body() => WorkoutRequest(
        userId: ownerId,
        body: {
          'id': workoutId,
          'name': 'Replayed',
          'start': '2026-08-09T10:00:00Z',
          'exercises': [
            {
              'id': exerciseId,
              'exercise': exId,
              'order': 0,
              'sets': [
                {'id': setId, 'weight': 100, 'reps': 5, 'completed': true},
              ],
            },
          ],
        },
      );

      final (first, firstIsNew) = await h.db.createWorkout(userId: ownerId, body: body(), imageUrl: imageUrl);
      // the retry sends the identical payload — content is never compared, only the id
      final (second, secondIsNew) = await h.db.createWorkout(userId: ownerId, body: body(), imageUrl: imageUrl);

      expect(firstIsNew, isTrue);
      expect(secondIsNew, isFalse);
      expect(second.id, first.id);
      expect(second.first.id, first.first.id);
      expect(second.first.first.id, first.first.first.id);

      // nothing doubled: the second call's whole insert chain was skipped
      final workouts = await h.exec('SELECT count(*)::int AS n FROM workouts WHERE id = @id::uuid', {'id': workoutId});
      expect(workouts.first.toColumnMap()['n'], 1);
      final exercises = await h.exec(
        'SELECT count(*)::int AS n FROM workout_exercises WHERE workout_id = @id::uuid',
        {'id': workoutId},
      );
      expect(exercises.first.toColumnMap()['n'], 1);
      final sets = await h.exec(
        'SELECT count(*)::int AS n FROM exercise_sets WHERE workout_exercise_id = @id::uuid',
        {'id': exerciseId},
      );
      expect(sets.first.toColumnMap()['n'], 1);
    });

    test('a retry arriving before the first insert commits reads the committed workout', () async {
      final owner = await h.seedProfile();
      final exerciseId = await h.seedGlobalExercise();
      final id = uuidV7();
      final results = await h.runBlocked(
        hold: (tx) async {
          // The first save is still uncommitted when the retry checks the id.
          await tx.execute(
            Sql.named('INSERT INTO workouts (id, user_id, name, started_at) VALUES (@id::uuid, @u, @n, @s)'),
            parameters: {'id': id, 'u': owner, 'n': 'First save', 's': DateTime.utc(2026, 10, 1, 18)},
          );
        },
        calls: [
          () => h.db.createWorkout(
            userId: owner,
            body: WorkoutRequest(
              userId: owner,
              body: {
                'id': id,
                'name': 'Retry',
                'start': '2026-10-01T18:00:00Z',
                'exercises': [
                  {
                    'exercise': exerciseId,
                    'sets': [
                      {'weight': 80, 'reps': 5},
                    ],
                  },
                ],
              },
            ),
            imageUrl: imageUrl,
          ),
        ],
      );
      final (saved, created) = results.single;
      expect(created, isFalse);
      expect(saved.id, id);
      expect(saved.name, 'First save');
      expect(saved, isEmpty);
      final rows = await h.exec('SELECT id FROM workout_exercises WHERE workout_id = @id::uuid', {'id': id});
      expect(rows, isEmpty, reason: 'the aborted insert leaves none of the retry children behind');
      final stored = await h.exec('SELECT id FROM workouts WHERE user_id = @u', {'u': owner});
      expect(stored, hasLength(1));
    });

    test('a workout id already owned by a different user throws Forbidden id_taken', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final workoutId = uuidV7();
      await h.db.createWorkout(
        userId: ownerId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'id': workoutId,
            'name': 'Mine',
            'start': '2026-08-09T10:00:00Z',
            'exercises': [
              {'exercise': exId, 'order': 0, 'sets': <Map>[]},
            ],
          },
        ),
        imageUrl: imageUrl,
      );

      // the pre-check against user_id fails for someone else's id, so the insert
      // is attempted anyway and trips workouts_pkey for real
      await expectLater(
        h.db.createWorkout(
          userId: strangerId,
          body: WorkoutRequest(
            userId: strangerId,
            body: {
              'id': workoutId,
              'name': 'Hijack',
              'start': '2026-08-09T11:00:00Z',
              'exercises': <Map>[],
            },
          ),
          imageUrl: imageUrl,
        ),
        throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
      );
    });

    test('a malformed id is a BadRequest before any insert is attempted', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);

      await expectLater(
        h.db.createWorkout(
          userId: ownerId,
          body: WorkoutRequest(
            userId: ownerId,
            body: {
              'id': 'not-a-real-uuid',
              'name': 'Malformed',
              'start': '2026-08-09T10:00:00Z',
              'exercises': [
                {'exercise': exId, 'order': 0, 'sets': <Map>[]},
              ],
            },
          ),
          imageUrl: imageUrl,
        ),
        throwsA(isA<BadRequest>()),
      );
      final count = await h.exec(
        "SELECT count(*)::int AS n FROM workouts WHERE user_id = @id AND name = 'Malformed'",
        {'id': ownerId},
      );
      expect(count.first.toColumnMap()['n'], 0);
    });
  });

  group('getWorkout', () {
    test('the owner reads their workout with exercises', () async {
      final id = await h.seedWorkout(userId: ownerId, withExercise: true);
      final w = await h.db.getWorkout(userId: ownerId, workoutId: id, imageUrl: imageUrl);
      expect(w.id, id);
      expect(w.length, 1);
    });

    test('another user cannot read it (NotFound)', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await expectLater(
        h.db.getWorkout(userId: strangerId, workoutId: id, imageUrl: imageUrl),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('getTargetWorkout', () {
    test('a connected requester reads the target workout', () async {
      final id = await h.seedWorkout(userId: ownerId);
      final w = await h.db.getTargetWorkout(
        requesterId: peerId,
        targetUserId: ownerId,
        workoutId: id,
        imageUrl: imageUrl,
      );
      expect(w.id, id);
    });

    test('an unconnected requester is Forbidden', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await expectLater(
        h.db.getTargetWorkout(requesterId: strangerId, targetUserId: ownerId, workoutId: id, imageUrl: imageUrl),
        throwsA(isA<Forbidden>()),
      );
    });

    test('a requester whose connection is merely pending is Forbidden', () async {
      final owner = await h.seedProfile();
      final asker = await h.seedProfile();
      final id = await h.seedWorkout(userId: owner);
      await h.seedConnection(initiator: asker, target: owner, role: 'COACH', status: 'pending');

      await expectLater(
        h.db.getTargetWorkout(requesterId: asker, targetUserId: owner, workoutId: id, imageUrl: imageUrl),
        throwsA(isA<Forbidden>()),
      );
    });

    test('a connected requester gets NotFound for a missing workout', () async {
      await expectLater(
        h.db.getTargetWorkout(
          requesterId: peerId,
          targetUserId: ownerId,
          workoutId: '00000000-0000-7000-8000-000000000000',
          imageUrl: imageUrl,
        ),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('getWorkouts', () {
    test('lists an isolated owner newest-first with limit+1 pagination', () async {
      final w1 = await h.seedWorkout(userId: listOwnerId, name: 'W1');
      // ids minted in one millisecond have no order
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final w2 = await h.seedWorkout(userId: listOwnerId, name: 'W2');

      final page1 = await h.db.getWorkouts(
        userId: listOwnerId,
        targetUserId: listOwnerId,
        limit: 1,
        imageUrl: imageUrl,
      );
      expect(page1.items, hasLength(1));
      expect(page1.hasMore, isTrue);
      expect(page1.items.single.id, w2); // uuidv7 → newest first

      final page2 = await h.db.getWorkouts(
        userId: listOwnerId,
        targetUserId: listOwnerId,
        cursor: page1.items.single.id,
        limit: 1,
        imageUrl: imageUrl,
      );
      expect(page2.items.single.id, w1);
      expect(page2.hasMore, isFalse);
    });

    test('a connected requester may list the target', () async {
      await h.seedWorkout(userId: ownerId);
      final page = await h.db.getWorkouts(userId: peerId, targetUserId: ownerId, limit: 10, imageUrl: imageUrl);
      expect(page.items, isNotEmpty);
    });

    test('an unconnected requester is Forbidden', () async {
      await expectLater(
        h.db.getWorkouts(userId: strangerId, targetUserId: ownerId, limit: 10, imageUrl: imageUrl),
        throwsA(isA<Forbidden>()),
      );
    });

    // The gate used to check only that a connection row existed with the right
    // role, so an unanswered request — or one that had been declined, severed or
    // blocked — read as permission to browse someone's whole history.
    for (final status in ['pending', 'declined', 'severed', 'blocked']) {
      test('a requester whose connection is $status is Forbidden', () async {
        final owner = await h.seedProfile();
        final asker = await h.seedProfile();
        await h.seedWorkout(userId: owner);
        await h.seedConnection(initiator: asker, target: owner, role: 'COACH', status: status);

        await expectLater(
          h.db.getWorkouts(userId: asker, targetUserId: owner, limit: 10, imageUrl: imageUrl),
          throwsA(isA<Forbidden>()),
        );
      });
    }

    // A paused coach still reads what came before the pause; a paused peer reads nothing.
    test('a peer whose connection is paused is Forbidden', () async {
      final owner = await h.seedProfile();
      final asker = await h.seedProfile();
      await h.seedWorkout(userId: owner);
      await h.seedConnection(initiator: asker, target: owner, status: 'paused');

      await expectLater(
        h.db.getWorkouts(userId: asker, targetUserId: owner, limit: 10, imageUrl: imageUrl),
        throwsA(isA<Forbidden>()),
      );
    });
  });

  group('updateWorkout', () {
    test('replaces the times, name, and exercises', () async {
      final exA = h.uniqueName('Ex');
      final exAId = await h.seedGlobalExercise(name: exA);
      final id = (await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exAId),
        imageUrl: imageUrl,
      )).$1.id;

      final exB = h.uniqueName('Ex');
      final exBId = await h.seedGlobalExercise(name: exB);
      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: id,
        body: req(
          ownerId,
          name: 'V2',
          start: DateTime.utc(2026, 7, 25, 9),
          end: DateTime.utc(2026, 7, 25, 10),
          exerciseId: exBId,
        ),
        imageUrl: imageUrl,
      );

      expect(updated.name, 'V2');
      expect(updated.start.toUtc(), DateTime.utc(2026, 7, 25, 9));
      expect(updated.length, 1);
      expect(updated.first.exercise.name, exB); // A replaced by B
    });

    test('client-sent v7 ids survive the replace', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );
      final exerciseId = created.first.id;
      final setId = created.first.first.id;

      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: created.id,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'V2',
            'start': '2026-07-25T08:00:00Z',
            'exercises': [
              {
                'id': exerciseId,
                'exercise': exId,
                'order': 0,
                'sets': [
                  {'id': setId, 'weight': 105, 'reps': 5, 'completed': true},
                ],
              },
            ],
          },
        ),
        imageUrl: imageUrl,
      );

      // identity survives the delete-and-reinsert: the clients read an act's
      // start off the exercise id's v7 mint instant, so a re-minted id moves
      // every act in that workout's history to "edited just now"
      expect(updated.first.id, exerciseId);
      expect(updated.first.first.id, setId);
      expect(updated.first.first.weight, 105);
    });

    group('kept rows are updated in place', () {
      // A delete-and-reinsert under the same id lost every set: the deleted
      // exercise's ON DELETE CASCADE fires at the end of the statement, after
      // the re-insert, and took the re-inserted sets with it — while the
      // response, built from RETURNING, still showed them.
      late String exId;
      late String otherExId;
      late String workoutId;
      late String benchId; // workout_exercise ids
      late String rowId;
      late String set1;
      late String set2;
      late String set3;

      Map<String, dynamic> exercise(String id, String ref, int order, List<Map<String, dynamic>> sets) => {
        'id': id,
        'exercise': ref,
        'order': order,
        'sets': sets,
      };
      Map<String, dynamic> set(String id, num weight) => {'id': id, 'weight': weight, 'reps': 5, 'completed': true};

      Future<void> replace(List<Map<String, dynamic>> exercises) => h.db.updateWorkout(
        userId: ownerId,
        workoutId: workoutId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {'name': 'Kept', 'start': '2026-09-26T08:00:00Z', 'exercises': exercises},
        ),
        imageUrl: imageUrl,
      );

      Future<List<String>> storedSetIds() async {
        final rows = await h.exec(
          'SELECT es.id::text AS id FROM exercise_sets es JOIN workout_exercises we ON we.id = es.workout_exercise_id '
          'WHERE we.workout_id = @w::uuid ORDER BY we.exercise_order, es.set_order',
          {'w': workoutId},
        );
        return [for (final r in rows) r.toColumnMap()['id'] as String];
      }

      Future<void> comment({String? workoutExerciseId, String? setId}) => h.exec(
        'INSERT INTO comments (author_id, body, workout_exercise_id, exercise_set_id) '
        'VALUES (@a, @b, @we::uuid, @s::uuid)',
        {'a': ownerId, 'b': 'nice', 'we': workoutExerciseId, 's': setId},
      );

      Future<int> comments() async {
        final rows = await h.exec(
          'SELECT count(*)::int AS n FROM comments WHERE workout_exercise_id = ANY(@we::uuid[]) OR exercise_set_id = ANY(@s::uuid[])',
          {
            'we': [benchId, rowId],
            's': [set1, set2, set3],
          },
        );
        return rows.single.toColumnMap()['n'] as int;
      }

      setUp(() async {
        exId = await h.seedGlobalExercise(name: h.uniqueName('Bench'));
        otherExId = await h.seedGlobalExercise(name: h.uniqueName('Row'));
        benchId = uuidV7();
        rowId = uuidV7();
        set1 = uuidV7();
        set2 = uuidV7();
        set3 = uuidV7();
        final (created, _) = await h.db.createWorkout(
          userId: ownerId,
          body: WorkoutRequest(
            userId: ownerId,
            body: {
              'name': 'Kept',
              'start': '2026-09-26T08:00:00Z',
              'exercises': [
                exercise(benchId, exId, 0, [set(set1, 100), set(set2, 105)]),
                exercise(rowId, otherExId, 1, [set(set3, 60)]),
              ],
            },
          ),
          imageUrl: imageUrl,
        );
        workoutId = created.id;
      });

      test('a replace that round-trips every id keeps the sets in the database, not just in its response', () async {
        await replace([
          exercise(benchId, exId, 0, [set(set1, 100), set(set2, 107.5)]),
          exercise(rowId, otherExId, 1, [set(set3, 60)]),
        ]);
        expect(await storedSetIds(), [set1, set2, set3]);
        final reread = await h.db.getWorkout(userId: ownerId, workoutId: workoutId, imageUrl: imageUrl);
        expect(reread.first.map((s) => s.weight), [100, 107.5]);
      });

      test('comments on a kept exercise and a kept set survive the replace', () async {
        await comment(workoutExerciseId: benchId);
        await comment(setId: set1);
        await replace([
          exercise(benchId, exId, 0, [set(set1, 100), set(set2, 105)]),
          exercise(rowId, otherExId, 1, [set(set3, 60)]),
        ]);
        expect(await comments(), 2);
      });

      test('what the body drops is deleted, with its comments', () async {
        await comment(workoutExerciseId: rowId);
        await comment(setId: set2);
        await replace([
          exercise(benchId, exId, 0, [set(set1, 100)]),
        ]);
        expect(await storedSetIds(), [set1]);
        expect(await comments(), 0);
        final rows = await h.exec('SELECT count(*)::int AS n FROM workout_exercises WHERE workout_id = @w::uuid', {
          'w': workoutId,
        });
        expect(rows.single.toColumnMap()['n'], 1);
      });

      test('reordering exercises and moving a set between them keeps every id', () async {
        await replace([
          exercise(rowId, otherExId, 0, [set(set3, 60), set(set2, 105)]),
          exercise(benchId, exId, 1, [set(set1, 100)]),
        ]);
        expect(await storedSetIds(), [set3, set2, set1]);
      });

      test('a set can move onto an exercise the same replace adds', () async {
        final added = uuidV7();
        await replace([
          exercise(benchId, exId, 0, [set(set1, 100)]),
          exercise(added, otherExId, 1, [set(set2, 105), set(set3, 60)]),
        ]);
        expect(await storedSetIds(), [set1, set2, set3]);
        final rows = await h.exec('SELECT count(*)::int AS n FROM workout_exercises WHERE id = @r::uuid', {'r': rowId});
        expect(rows.single.toColumnMap()['n'], 0);
      });

      test('a set id another workout holds is still refused, and nothing is written', () async {
        final (other, _) = await h.db.createWorkout(
          userId: ownerId,
          body: req(ownerId, name: 'Other', start: DateTime.utc(2026, 9, 25, 8), exerciseId: exId),
          imageUrl: imageUrl,
        );
        final foreignSet = other.first.first.id;
        await expectLater(
          replace([
            exercise(benchId, exId, 0, [set(set1, 100), set(foreignSet, 1)]),
          ]),
          throwsA(isA<BadRequest>()),
        );
        expect(await storedSetIds(), [set1, set2, set3]);
      });
    });

    test('a non-uuid exercise id is re-minted at the exercise start', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final id = (await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      )).$1.id;

      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: id,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'V2',
            'start': '2026-07-25T08:00:00Z',
            'exercises': [
              {
                // Firebase-era ids were sanitized timestamps, not uuids; they
                // cannot round-trip into a uuid column, so the insert mints a
                // v7 at the exercise's own start instead of "now"
                'id': '2023-01-01T10-00-00',
                'start': '2026-07-25T08:30:00Z',
                'exercise': exId,
                'order': 0,
                'sets': [
                  {'weight': 100, 'reps': 5, 'completed': true},
                ],
              },
            ],
          },
        ),
        imageUrl: imageUrl,
      );

      expect(timestampOfUuidV7(updated.first.id), DateTime.utc(2026, 7, 25, 8, 30));
    });

    test('an id colliding with an existing row is a BadRequest, not a raw 23505', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (other, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'Existing', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );

      // duplicate payload ids or a hostile probe of someone else's id both
      // land here; either way it's the client's mistake, never a 500
      await expectLater(
        h.db.createWorkout(
          userId: ownerId,
          body: WorkoutRequest(
            userId: ownerId,
            body: {
              'name': 'Clash',
              'start': '2026-07-25T09:00:00Z',
              'exercises': [
                {
                  'id': other.first.id,
                  'exercise': exId,
                  'order': 0,
                  'sets': [
                    {'weight': 100, 'reps': 5, 'completed': true},
                  ],
                },
              ],
            },
          ),
          imageUrl: imageUrl,
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    /// A shallow PUT used to destroy a session's whole body: `_replaceWorkout`
    /// deletes every child before re-inserting from `@exercises`, and an absent
    /// key parsed identically to `[]`. Three workouts in prod lost their
    /// exercises to a seeding run's image step this way.
    test('a payload with no exercises key leaves the children alone', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );
      final exerciseId = created.first.id;
      final setId = created.first.first.id;

      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: created.id,
        // the metadata a shallow re-save does carry, and nothing about the body
        body: WorkoutRequest(
          userId: ownerId,
          body: {'name': 'V2', 'start': '2026-07-25T08:00:00Z'},
        ),
        imageUrl: imageUrl,
      );

      expect(updated.name, 'V2', reason: 'the metadata it did speak about still lands');
      expect(updated.length, 1, reason: 'the response reports what survived, not what it inserted');
      expect(updated.first.id, exerciseId);
      expect(updated.first.first.id, setId);
      expect(updated.first.first.weight, 100);

      // and the rows really are still there — the response could have lied
      final reread = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(reread.length, 1);
      expect(reread.first.first.id, setId);
    });

    test('an explicit empty exercises array still empties the workout', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );

      // the one empty payload that is authoritative: the user took every set
      // out, and an array is the caller asserting contents
      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: created.id,
        body: WorkoutRequest(
          userId: ownerId,
          body: {'name': 'V2', 'start': '2026-07-25T08:00:00Z', 'exercises': <Map>[]},
        ),
        imageUrl: imageUrl,
      );

      expect(updated, isEmpty);
      final reread = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(reread, isEmpty);
    });

    test('a null exercises value preserves, like an absent one', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );

      // a serializer that drops detail is as likely to write null as to omit
      // the key; neither is the caller saying "this workout has no exercises"
      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: created.id,
        body: WorkoutRequest(
          userId: ownerId,
          body: {'name': 'V2', 'start': '2026-07-25T08:00:00Z', 'exercises': null},
        ),
        imageUrl: imageUrl,
      );

      expect(updated.length, 1);
      expect(updated.first.first.id, created.first.first.id);
    });

    /// The repair-PUT hazard: a payload whose entries all fail to parse used to
    /// reach the DB as `exercises: []`, which is a legitimate "empty it" — so a
    /// malformed replace wiped a healthy workout. It is now rejected at the
    /// boundary, and the workout is untouched.
    test('a replace whose entries carry sets but no exercise is refused, body intact', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: req(ownerId, name: 'V1', start: DateTime.utc(2026, 7, 25, 8), exerciseId: exId),
        imageUrl: imageUrl,
      );

      await expectLater(
        h.db.updateWorkout(
          userId: ownerId,
          workoutId: created.id,
          body: WorkoutRequest(
            userId: ownerId,
            body: {
              'name': 'V2',
              'start': '2026-07-25T08:00:00Z',
              'exercises': [
                {
                  'order': 0,
                  'sets': [
                    {'weight': 100, 'reps': 5, 'completed': true},
                  ],
                },
              ],
            },
          ),
          imageUrl: imageUrl,
        ),
        throwsA(isA<BadRequest>()),
      );

      final reread = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(reread.length, 1, reason: 'the refusal must not have run the deletes');
      expect(reread.first.first.id, created.first.first.id);
      expect(reread.name, 'V1', reason: 'nothing about the workout changed');
    });

    test('updating a workout you do not own throws NotFound', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await expectLater(
        h.db.updateWorkout(
          userId: strangerId,
          workoutId: id,
          body: req(
            strangerId,
            name: 'hijack',
            start: DateTime.utc(2026, 7, 25, 9),
            exerciseId: '0198c1a2-b3c4-7d5e-8f60-7182deadbeef',
          ),
          imageUrl: imageUrl,
        ),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('energy fields', () {
    test('calories, met, and set timing round-trip through create and read', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);

      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'Energy workout',
            'start': '2026-08-08T10:00:00Z',
            'end': '2026-08-08T11:00:00Z',
            'calories': 512,
            'exercises': [
              {
                'exercise': exId,
                'order': 0,
                'met': 5.5,
                'sets': [
                  {
                    'weight': 100,
                    'reps': 5,
                    'completed': true,
                    'started_at': '2026-08-08T10:00:00Z',
                    'completed_at': '2026-08-08T10:01:30Z',
                  },
                ],
              },
            ],
          },
        ),
        imageUrl: imageUrl,
      );

      expect(created.calories, 512.0);
      expect(created.first.met, 5.5);
      expect(created.first.first.completedAt?.toUtc(), DateTime.utc(2026, 8, 8, 10, 1, 30));

      final read = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(read.calories, 512.0);
      expect(read.first.met, 5.5);
      expect(read.first.first.completedAt?.toUtc(), DateTime.utc(2026, 8, 8, 10, 1, 30));
    });

    test('a per-exercise note round-trips through create, read, and a full-replace update', () async {
      final exName = h.uniqueName('Ex');
      final exId = await h.seedGlobalExercise(name: exName);

      WorkoutRequest withNote(String note) => WorkoutRequest(
        userId: ownerId,
        body: {
          'name': 'Noted workout',
          'start': '2026-08-08T10:00:00Z',
          'end': '2026-08-08T11:00:00Z',
          'exercises': [
            {'exercise': exId, 'order': 0, 'note': note, 'sets': <Map>[]},
          ],
        },
      );

      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: withNote('do one hand at a time'),
        imageUrl: imageUrl,
      );
      expect(created.first.note, 'do one hand at a time');

      final read = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(read.first.note, 'do one hand at a time');

      // updateWorkout deletes and re-inserts workout_exercises; the note must survive
      final updated = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: created.id,
        body: withNote('pause at the bottom'),
        imageUrl: imageUrl,
      );
      expect(updated.first.note, 'pause at the bottom');
    });

    test('a calories-only patch sets calories and leaves the rest unchanged', () async {
      final id = await h.seedWorkout(userId: ownerId);

      final updated = await h.db.patchWorkout(userId: ownerId, workoutId: id, calories: 300.5, imageUrl: imageUrl);

      expect(updated.calories, 300.5);
      expect(updated.name, 'Original');
      expect(updated.start.toUtc(), DateTime.utc(2026, 7, 20, 18)); // original
    });

    test('a name-only patch preserves previously set calories', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await h.db.patchWorkout(userId: ownerId, workoutId: id, calories: 300.5, imageUrl: imageUrl);

      final updated = await h.db.patchWorkout(userId: ownerId, workoutId: id, name: 'Renamed', imageUrl: imageUrl);

      expect(updated.calories, 300.5);
      expect(updated.name, 'Renamed');
    });
  });

  group('set type and RPE', () {
    // stored by the importer before any client can send them, so a replace
    // from a client that doesn't know the fields must not erase them
    late String exId;
    late String workoutId;
    late String firstSetId;
    late String secondSetId;

    Map<String, dynamic> set(String id, num weight, [Map<String, dynamic> extra = const {}]) => {
      'id': id,
      'weight': weight,
      'reps': 5,
      'completed': true,
      ...extra,
    };

    Future<void> replace(List<Map<String, dynamic>> sets) async {
      await h.db.updateWorkout(
        userId: ownerId,
        workoutId: workoutId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'Typed',
            'start': '2026-09-26T08:00:00Z',
            'exercises': [
              {'exercise': exId, 'order': 0, 'sets': sets},
            ],
          },
        ),
        imageUrl: imageUrl,
      );
    }

    Future<Map<String, Map<String, dynamic>>> stored() async {
      final rows = await h.exec(
        'SELECT es.id::text AS id, _set_type_name(es.set_type) AS set_type, es.rpe::float8 AS rpe FROM exercise_sets es '
        'JOIN workout_exercises we ON we.id = es.workout_exercise_id WHERE we.workout_id = @w::uuid',
        {'w': workoutId},
      );
      return {for (final r in rows) r.toColumnMap()['id'] as String: r.toColumnMap()};
    }

    setUp(() async {
      exId = await h.seedGlobalExercise(name: h.uniqueName('Typed'));
      firstSetId = uuidV7();
      secondSetId = uuidV7();
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'Typed',
            'start': '2026-09-26T08:00:00Z',
            'exercises': [
              {
                'exercise': exId,
                'order': 0,
                'sets': [
                  set(firstSetId, 60, {'set_type': 'warmup', 'rpe': 6.5}),
                  set(secondSetId, 100, {'set_type': 'normal', 'rpe': 9}),
                ],
              },
            ],
          },
        ),
        imageUrl: imageUrl,
      );
      workoutId = created.id;
    });

    test('a create stores what it is sent', () async {
      final rows = await stored();
      expect(rows[firstSetId], containsPair('set_type', 'warmup'));
      expect(rows[firstSetId], containsPair('rpe', 6.5));
      expect(rows[secondSetId], containsPair('rpe', 9.0));
    });

    test('a replace whose sets leave the keys out keeps the stored values', () async {
      await replace([set(firstSetId, 62), set(secondSetId, 102)]);
      final rows = await stored();
      expect(rows[firstSetId], containsPair('set_type', 'warmup'));
      expect(rows[firstSetId], containsPair('rpe', 6.5));
      expect(rows[secondSetId], containsPair('set_type', 'normal'));
      expect(rows[secondSetId], containsPair('rpe', 9.0));
    });

    test('an explicit null clears, and a value replaces', () async {
      await replace([
        set(firstSetId, 60, {'set_type': null, 'rpe': null}),
        set(secondSetId, 100, {'set_type': 'failure', 'rpe': 10}),
      ]);
      final rows = await stored();
      expect(rows[firstSetId], containsPair('set_type', 'normal'));
      expect(rows[firstSetId], containsPair('rpe', null));
      expect(rows[secondSetId], containsPair('set_type', 'failure'));
      expect(rows[secondSetId], containsPair('rpe', 10.0));
    });

    test('a new set with no keys is a normal set with no RPE', () async {
      final added = uuidV7();
      await replace([set(firstSetId, 60), set(secondSetId, 100), set(added, 100)]);
      final rows = await stored();
      expect(rows[added], containsPair('set_type', 'normal'));
      expect(rows[added], containsPair('rpe', null));
    });

    test('a replace leaves the workout note alone', () async {
      await h.exec("UPDATE workouts SET note = 'from Strong' WHERE id = @w::uuid", {'w': workoutId});
      await replace([set(firstSetId, 60), set(secondSetId, 100)]);
      final rows = await h.exec('SELECT note FROM workouts WHERE id = @w::uuid', {'w': workoutId});
      expect(rows.single.toColumnMap()['note'], 'from Strong');
    });

    test('every read carries them to the model', () async {
      void check(Workout workout, String read) {
        final sets = workout.single.toList();
        expect(sets.map((s) => s.setType), [SetType.warmup, SetType.normal], reason: read);
        expect(sets.map((s) => s.rpe), [6.5, 9.0], reason: read);
      }

      check(await h.db.getWorkout(userId: ownerId, workoutId: workoutId, imageUrl: imageUrl), 'get');
      check(
        await h.db.getTargetWorkout(
          requesterId: peerId,
          targetUserId: ownerId,
          workoutId: workoutId,
          imageUrl: imageUrl,
        ),
        'a peer\'s get',
      );
      final page = await h.db.getWorkouts(userId: ownerId, targetUserId: ownerId, limit: 100, imageUrl: imageUrl);
      check(page.items.firstWhere((w) => w.id == workoutId), 'list');
      final patched = await h.db.patchWorkout(userId: ownerId, workoutId: workoutId, name: 'x', imageUrl: imageUrl);
      check(patched, 'patch');
    });

    test('the replace response carries what it wrote', () async {
      final replaced = await h.db.updateWorkout(
        userId: ownerId,
        workoutId: workoutId,
        body: WorkoutRequest(
          userId: ownerId,
          body: {
            'name': 'Typed',
            'start': '2026-09-26T08:00:00Z',
            'exercises': [
              {
                'exercise': exId,
                'order': 0,
                'sets': [
                  set(firstSetId, 60),
                  set(secondSetId, 100, {'set_type': 'drop', 'rpe': 7}),
                ],
              },
            ],
          },
        ),
        imageUrl: imageUrl,
      );
      final sets = replaced.single.toList();
      expect(sets.map((s) => s.setType), [SetType.warmup, SetType.drop]);
      expect(sets.map((s) => s.rpe), [6.5, 7.0]);
    });
  });

  group('the sides a set did (heart-api#445)', () {
    late String exId;
    late String workoutId;
    late String leftId;
    late String bothId;

    Map<String, dynamic> set(String id, [Map<String, dynamic> extra = const {}]) => {
      'id': id,
      'weight': 20,
      'reps': 8,
      'completed': true,
      ...extra,
    };

    WorkoutRequest body(List<Map<String, dynamic>> sets) => WorkoutRequest(
      userId: ownerId,
      body: {
        'name': 'One side',
        'start': '2026-12-05T08:00:00Z',
        'exercises': [
          {'exercise': exId, 'order': 0, 'sets': sets},
        ],
      },
    );

    Future<Workout> replace(List<Map<String, dynamic>> sets) {
      return h.db.updateWorkout(userId: ownerId, workoutId: workoutId, body: body(sets), imageUrl: imageUrl);
    }

    Future<Map<String, Object?>> stored() async {
      final rows = await h.exec(
        'SELECT es.id::text AS id, es.sides FROM exercise_sets es '
        'JOIN workout_exercises we ON we.id = es.workout_exercise_id WHERE we.workout_id = @w::uuid',
        {'w': workoutId},
      );
      return {for (final r in rows) r.toColumnMap()['id'] as String: r.toColumnMap()['sides']};
    }

    setUp(() async {
      exId = await h.seedGlobalExercise(name: h.uniqueName('Sided'));
      await h.exec('UPDATE exercises SET implements = 2, one_sided = true WHERE id = @id::uuid', {'id': exId});
      leftId = uuidV7();
      bothId = uuidV7();
      final (created, _) = await h.db.createWorkout(
        userId: ownerId,
        body: body([
          set(leftId, {'sides': 'left'}),
          set(bothId),
        ]),
        imageUrl: imageUrl,
      );
      workoutId = created.id;
    });

    test('a create stores one side as its word and both as nothing, and answers them spelled out', () async {
      expect(await stored(), {leftId: 'left', bothId: null});
      final read = await h.db.getWorkout(userId: ownerId, workoutId: workoutId, imageUrl: imageUrl);
      expect(read.single.map((s) => s.sides), [SetSides.left, SetSides.both]);
      expect(read.single.exercise.implementCount, 2);
      expect(read.single.exercise.oneSided, isTrue);
      expect(read.single.map((s) => s.volume), [320, 640], reason: 'two implements, times the sides done');
    });

    test('a replace from a build that never heard of sides keeps what is stored', () async {
      final replaced = await replace([
        set(leftId, {'weight': 22}),
        set(bothId),
      ]);
      expect(await stored(), {leftId: 'left', bothId: null});
      expect(replaced.single.map((s) => s.sides), [SetSides.left, SetSides.both], reason: 'the replace\'s answer');
      expect(replaced.single.first.weight, 22);
    });

    test('a replace that says them changes them: a word, both, or null for both', () async {
      await replace([
        set(leftId, {'sides': 'both'}),
        set(bothId, {'sides': 'right'}),
      ]);
      expect(await stored(), {leftId: null, bothId: 'right'});
      await replace([
        set(leftId, {'sides': 'right'}),
        set(bothId, {'sides': null}),
      ]);
      expect(await stored(), {leftId: 'right', bothId: null});
    });

    test('a new set that says nothing did both', () async {
      final added = uuidV7();
      await replace([set(leftId), set(bothId), set(added)]);
      expect(await stored(), {leftId: 'left', bothId: null, added: null});
    });

    test('every read carries them, and how the exercise counts its weight', () async {
      void check(Workout workout, String read) {
        expect(workout.single.map((s) => s.sides), [SetSides.left, SetSides.both], reason: read);
        expect(workout.single.exercise.implementCount, 2, reason: read);
        expect(workout.single.exercise.oneSided, isTrue, reason: read);
      }

      check(await h.db.getWorkout(userId: ownerId, workoutId: workoutId, imageUrl: imageUrl), 'get');
      final page = await h.db.getWorkouts(userId: ownerId, targetUserId: ownerId, limit: 100, imageUrl: imageUrl);
      check(page.items.firstWhere((w) => w.id == workoutId), 'list');
      check(await h.db.patchWorkout(userId: ownerId, workoutId: workoutId, name: 'x', imageUrl: imageUrl), 'patch');
    });

    test('records and history count the load: implements times the sides done; the weight stays as logged', () async {
      final sets = (await h.db.getRecordSets(userId: ownerId, exerciseId: exId)).single.sets;
      expect(sets.map((s) => s.multiplier), [2, 4]);
      expect(sets.map((s) => s.weight), [20, 20]);
      expect(sets.map((s) => s.volume), [320, 640]);
      final history = (await h.db.getExerciseHistory(userId: ownerId, exerciseId: exId))!;
      expect(history.sessions.items.single.sets.map((s) => s.multiplier), [2, 4]);
    });

    test('sides on an exercise that is not one-sided are kept and count for nothing', () async {
      await h.exec('UPDATE exercises SET implements = 1, one_sided = false WHERE id = @id::uuid', {'id': exId});
      expect(await stored(), {leftId: 'left', bothId: null});
      final sets = (await h.db.getRecordSets(userId: ownerId, exerciseId: exId)).single.sets;
      expect(sets.map((s) => s.multiplier), [1, 1]);
    });
  });

  group('targets round-trip (heart-api#286)', () {
    // a profile of its own, so every read below finds the workout on page one
    late String aimerId;
    late String aimerPeerId;
    late String exId;
    late String workoutId;
    late String aimedSetId;
    late String plainSetId;
    late Workout created;

    const range = {
      'reps': {'min': 6, 'max': 10},
      'rir': 2,
    };
    const open = {
      'reps': {'min': 8},
    };

    Map<String, dynamic> set(String id, [Map<String, dynamic> extra = const {}]) => {
      'id': id,
      'weight': 80,
      'reps': 8,
      'completed': true,
      ...extra,
    };

    WorkoutRequest body(List<Map<String, dynamic>> sets, {String? id}) => WorkoutRequest(
      userId: aimerId,
      body: {
        'id': ?id,
        'name': 'Aimed',
        'start': '2026-10-18T08:00:00Z',
        'exercises': [
          {'exercise': exId, 'order': 0, 'sets': sets},
        ],
      },
    );

    Future<Workout> replace(List<Map<String, dynamic>> sets) {
      return h.db.updateWorkout(userId: aimerId, workoutId: workoutId, body: body(sets), imageUrl: imageUrl);
    }

    Future<Object?> stored(String setId) async => (await h.exec(
      'SELECT target FROM exercise_sets WHERE id = @id::uuid',
      {'id': setId},
    )).single.toColumnMap()['target'];

    setUpAll(() async {
      aimerId = await h.seedProfile();
      aimerPeerId = await h.seedProfile();
      await h.seedConnection(initiator: aimerPeerId, target: aimerId);
    });

    setUp(() async {
      exId = await h.seedGlobalExercise(name: h.uniqueName('Aimed'));
      aimedSetId = uuidV7();
      plainSetId = uuidV7();
      (created, _) = await h.db.createWorkout(
        userId: aimerId,
        body: body([
          set(aimedSetId, {'target': range}),
          set(plainSetId),
        ], id: uuidV7()),
        imageUrl: imageUrl,
      );
      workoutId = created.id;
    });

    test('a create stores the target, a set without one stores NULL, and the response says so', () async {
      expect(await stored(aimedSetId), range);
      expect(await stored(plainSetId), isNull);

      final [aimed, plain] = created.single.toList();
      expect(aimed.target?[.reps], const TargetRange(min: 6, max: 10));
      expect(aimed.target?.rir, 2);
      expect(aimed.toMap()['target'], range);
      expect(plain.target, isNull);
      expect(plain.toMap(), containsPair('target', null));
    });

    test('a retried create answers with the stored target, not the retry\'s', () async {
      final (retried, created) = await h.db.createWorkout(
        userId: aimerId,
        body: body([
          set(aimedSetId, {'target': open}),
          set(plainSetId),
        ], id: workoutId),
        imageUrl: imageUrl,
      );
      expect(created, isFalse);
      expect(retried.single.first.target?[.reps], const TargetRange(min: 6, max: 10));
      expect(await stored(aimedSetId), range);
    });

    test('a replace without the key keeps the target; null and {} clear it; a value replaces it', () async {
      // a build that predates targets saves the workout
      final kept = await replace([set(aimedSetId), set(plainSetId)]);
      expect(kept.single.first.target?[.reps], const TargetRange(min: 6, max: 10));
      expect(await stored(aimedSetId), range);

      final replaced = await replace([
        set(aimedSetId, {'target': open}),
        set(plainSetId, {'target': range}),
      ]);
      expect(replaced.single.map((s) => s.target?[.reps]), [
        const TargetRange(min: 8),
        const TargetRange(min: 6, max: 10),
      ]);

      final cleared = await replace([
        set(aimedSetId, {'target': null}),
        set(plainSetId, {'target': <String, dynamic>{}}),
      ]);
      expect(cleared.single.map((s) => s.target), [isNull, isNull]);
      expect(await stored(aimedSetId), isNull);
      expect(await stored(plainSetId), isNull);
    });

    test('a set a replace adds stores what it carries', () async {
      final added = uuidV7();
      final replaced = await replace([
        set(aimedSetId),
        set(plainSetId),
        set(added, {'target': open}),
      ]);
      expect(replaced.single.last.target?[.reps], const TargetRange(min: 8));
      expect(await stored(added), open);
    });

    test('a target the input cannot read is left unsaid: the workout saves and keeps the stored one', () async {
      final kept = await replace([
        set(aimedSetId, {
          'target': {
            'reps': {'min': 10, 'max': 6},
          },
        }),
        set(plainSetId),
      ]);
      expect(kept.single.first.target?[.reps], const TargetRange(min: 6, max: 10));
      expect(await stored(aimedSetId), range);
    });

    test('every read carries it to the model', () async {
      void check(Workout workout, String read) {
        final [aimed, plain] = workout.single.toList();
        expect(aimed.target?[.reps], const TargetRange(min: 6, max: 10), reason: read);
        expect(plain.target, isNull, reason: read);
      }

      check(await h.db.getWorkout(userId: aimerId, workoutId: workoutId, imageUrl: imageUrl), 'get');
      check(
        await h.db.getTargetWorkout(
          requesterId: aimerPeerId,
          targetUserId: aimerId,
          workoutId: workoutId,
          imageUrl: imageUrl,
        ),
        'a peer\'s get',
      );
      final page = await h.db.getWorkouts(userId: aimerId, targetUserId: aimerId, limit: 100, imageUrl: imageUrl);
      check(page.items.firstWhere((w) => w.id == workoutId), 'list');
      // the feed waits for every transaction still writing, and the other
      // suites run theirs in parallel against the same database
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      Workout? changed;
      while (changed == null && DateTime.now().isBefore(deadline)) {
        final changes = await h.db.getWorkoutChanges(userId: aimerId, limit: 1000, imageUrl: imageUrl);
        changed = changes.upserted.where((w) => w.id == workoutId).firstOrNull;
        if (changed == null) await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(changed, isNotNull, reason: 'changes');
      check(changed!, 'changes');
      final patched = await h.db.patchWorkout(userId: aimerId, workoutId: workoutId, name: 'x', imageUrl: imageUrl);
      check(patched, 'patch');
    });

    test('deleting the workout archives its targets', () async {
      await h.db.deleteWorkout(userId: aimerId, workoutId: workoutId);
      final rows = await h.exec(
        "SELECT exercises->0->'sets'->0->'target' AS target FROM archive.deleted_workouts WHERE id = @w::uuid",
        {'w': workoutId},
      );
      expect(rows.single.toColumnMap()['target'], range);
    });
  });

  group('the workout note', () {
    late String exId;

    setUpAll(() async {
      exId = await h.seedGlobalExercise(name: h.uniqueName('Noted'));
    });

    Map<String, dynamic> workout([Map<String, dynamic> extra = const {}]) => {
      'name': 'Noted',
      'start': '2026-09-26T08:00:00Z',
      'exercises': [
        {
          'exercise': exId,
          'order': 0,
          'sets': [
            {'weight': 100, 'reps': 5, 'completed': true},
          ],
        },
      ],
      ...extra,
    };

    Future<Workout> create(Map<String, dynamic> body) async => (await h.db.createWorkout(
      userId: ownerId,
      body: WorkoutRequest(userId: ownerId, body: body),
      imageUrl: imageUrl,
    )).$1;

    Future<Workout> replace(String id, Map<String, dynamic> body) => h.db.updateWorkout(
      userId: ownerId,
      workoutId: id,
      body: WorkoutRequest(userId: ownerId, body: body),
      imageUrl: imageUrl,
    );

    Future<String?> stored(String id) async =>
        (await h.exec('SELECT note FROM workouts WHERE id = @w::uuid', {'w': id})).single.toColumnMap()['note']
            as String?;

    test('a create stores it trimmed and every read returns it', () async {
      final created = await create(workout({'note': '  felt strong  '}));
      expect(created.note, 'felt strong');
      expect(await stored(created.id), 'felt strong');

      final got = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(got.note, 'felt strong');
      final theirs = await h.db.getTargetWorkout(
        requesterId: peerId,
        targetUserId: ownerId,
        workoutId: created.id,
        imageUrl: imageUrl,
      );
      expect(theirs.note, 'felt strong');
      final page = await h.db.getWorkouts(userId: ownerId, targetUserId: ownerId, limit: 100, imageUrl: imageUrl);
      expect(page.items.firstWhere((w) => w.id == created.id).note, 'felt strong');
    });

    test('a create without one has none', () async {
      final created = await create(workout());
      expect(created.note, isNull);
      expect(await stored(created.id), isNull);
    });

    test('a retried create returns the stored note, not the retry\'s', () async {
      final id = uuidV7();
      await create(workout({'id': id, 'note': 'first'}));
      final again = await create(workout({'id': id, 'note': 'second'}));
      expect(again.note, 'first');
    });

    test('a replace sets it, leaves it alone without the key, and clears it on null or blank', () async {
      final created = await create(workout({'note': 'first'}));

      expect((await replace(created.id, workout({'note': 'second'}))).note, 'second');
      expect((await replace(created.id, workout())).note, 'second');
      expect(await stored(created.id), 'second');
      expect((await replace(created.id, workout({'note': null}))).note, isNull);
      expect(await stored(created.id), isNull);

      await replace(created.id, workout({'note': 'third'}));
      expect((await replace(created.id, workout({'note': '   '}))).note, isNull);
      expect(await stored(created.id), isNull);
    });

    test('a shallow replace without exercises still writes the note', () async {
      final created = await create(workout());
      final replaced = await replace(created.id, {'name': 'Noted', 'start': '2026-09-26T08:00:00Z', 'note': 'late'});
      expect(replaced.note, 'late');
      expect(replaced.single.length, 1);
    });

    test('a patch sets it, leaves it alone without it, and clears it', () async {
      final created = await create(workout());

      final set = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: created.id,
        note: (value: 'patched'),
        imageUrl: imageUrl,
      );
      expect(set.note, 'patched');

      final renamed = await h.db.patchWorkout(userId: ownerId, workoutId: created.id, name: 'R', imageUrl: imageUrl);
      expect(renamed.note, 'patched');

      final cleared = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: created.id,
        note: (value: null),
        imageUrl: imageUrl,
      );
      expect(cleared.note, isNull);
      expect(await stored(created.id), isNull);
    });

    test('a note of 1000 emoji fits: the column counts code points', () async {
      final created = await create(workout({'note': '💪' * 1000}));
      expect(created.note?.runes.length, 1000);
    });

    test('deleting the workout archives its note', () async {
      final created = await create(workout({'note': 'gone'}));
      await h.db.deleteWorkout(userId: ownerId, workoutId: created.id);
      final rows = await h.exec('SELECT note FROM archive.deleted_workouts WHERE id = @w::uuid', {'w': created.id});
      expect(rows.single.toColumnMap()['note'], 'gone');
    });
  });

  group('deleteWorkout', () {
    test('the owner deletes their workout', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await h.db.deleteWorkout(userId: ownerId, workoutId: id);
      await expectLater(
        h.db.getWorkout(userId: ownerId, workoutId: id, imageUrl: imageUrl),
        throwsA(isA<NotFound>()),
      );
    });

    test('deleting a workout you do not own is a no-op', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await h.db.deleteWorkout(userId: strangerId, workoutId: id);
      final w = await h.db.getWorkout(userId: ownerId, workoutId: id, imageUrl: imageUrl);
      expect(w.id, id); // still there
    });
  });

  group('patchWorkout', () {
    test('updates only the provided fields and preserves exercises', () async {
      final id = await h.seedWorkout(userId: ownerId, withExercise: true);
      final newStart = DateTime.utc(2026, 7, 20, 17, 30);
      final newEnd = DateTime.utc(2026, 7, 20, 18, 45);

      final updated = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: id,
        name: 'Evening push',
        start: newStart,
        end: newEnd,
        imageUrl: imageUrl,
      );

      expect(updated.name, 'Evening push');
      expect(updated.start.toUtc(), newStart);
      expect(updated.end?.toUtc(), newEnd);
      expect(updated.length, 1); // exercise untouched
    });

    test('leaves omitted fields unchanged (name-only patch keeps the times)', () async {
      final id = await h.seedWorkout(userId: ownerId);

      final updated = await h.db.patchWorkout(userId: ownerId, workoutId: id, name: 'Renamed only', imageUrl: imageUrl);

      expect(updated.name, 'Renamed only');
      expect(updated.start.toUtc(), DateTime.utc(2026, 7, 20, 18)); // original
      expect(updated.end?.toUtc(), DateTime.utc(2026, 7, 20, 19)); // original
    });

    test('does not touch a workout owned by someone else', () async {
      final id = await h.seedWorkout(userId: ownerId);
      await expectLater(
        h.db.patchWorkout(userId: strangerId, workoutId: id, name: 'Hijacked', imageUrl: imageUrl),
        throwsA(isA<NotFound>()),
      );
      final owned = await h.db.getWorkout(userId: ownerId, workoutId: id, imageUrl: imageUrl);
      expect(owned.name, 'Original');
    });
  });

  group('pauses', () {
    late String exId;

    setUpAll(() async {
      exId = await h.seedGlobalExercise(name: h.uniqueName('Paused'));
    });

    const first = {'start': '2026-10-03T18:10:00Z', 'end': '2026-10-03T18:20:00Z'};
    const second = {'start': '2026-10-03T18:40:00Z', 'end': '2026-10-03T18:50:00Z'};

    Map<String, dynamic> workout([Map<String, dynamic> extra = const {}]) => {
      'name': 'Paused',
      'start': '2026-10-03T18:00:00Z',
      'end': '2026-10-03T19:00:00Z',
      'exercises': [
        {
          'exercise': exId,
          'order': 0,
          'sets': [
            {'weight': 100, 'reps': 5, 'completed': true},
          ],
        },
      ],
      ...extra,
    };

    Future<Workout> create(Map<String, dynamic> body) async => (await h.db.createWorkout(
      userId: ownerId,
      body: WorkoutRequest(userId: ownerId, body: body),
      imageUrl: imageUrl,
    )).$1;

    Future<Workout> replace(String id, Map<String, dynamic> body) => h.db.updateWorkout(
      userId: ownerId,
      workoutId: id,
      body: WorkoutRequest(userId: ownerId, body: body),
      imageUrl: imageUrl,
    );

    List<(DateTime, DateTime)> spans(Workout w) => [for (final p in w.pauses) (p.start.toUtc(), p.end.toUtc())];
    (DateTime, DateTime) span(Map<String, String> p) => (DateTime.parse(p['start']!), DateTime.parse(p['end']!));

    test('a create stores them, every read returns them, and the duration leaves them out', () async {
      final created = await create(
        workout({
          'pauses': [second, first],
        }),
      );
      expect(spans(created), [span(first), span(second)]);
      expect(created.duration, const Duration(minutes: 40));

      final got = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(spans(got), [span(first), span(second)]);
      final theirs = await h.db.getTargetWorkout(
        requesterId: peerId,
        targetUserId: ownerId,
        workoutId: created.id,
        imageUrl: imageUrl,
      );
      expect(spans(theirs), [span(first), span(second)]);
      final page = await h.db.getWorkouts(userId: ownerId, targetUserId: ownerId, limit: 100, imageUrl: imageUrl);
      expect(spans(page.items.firstWhere((w) => w.id == created.id)), [span(first), span(second)]);
    });

    test('a create without them has none', () async {
      expect((await create(workout())).pauses, isEmpty);
    });

    test('a replace sets them, leaves them alone without the key, and clears them on []', () async {
      final created = await create(workout());

      expect(
        spans(
          await replace(
            created.id,
            workout({
              'pauses': [first],
            }),
          ),
        ),
        [span(first)],
      );
      expect(spans(await replace(created.id, workout())), [span(first)]);
      expect(spans(await replace(created.id, {'name': 'Shallow', 'start': '2026-10-03T18:00:00Z'})), [
        span(first),
      ], reason: 'a shallow replace without an end bounds them by the start only');
      expect((await replace(created.id, workout({'pauses': []}))).pauses, isEmpty);
    });

    test('a replace that moves the end without the key cuts the stored pauses to it', () async {
      final created = await create(
        workout({
          'pauses': [first, second],
        }),
      );
      final cut = await replace(created.id, workout({'end': '2026-10-03T18:15:00Z'}));
      expect(spans(cut), [(DateTime.utc(2026, 10, 3, 18, 10), DateTime.utc(2026, 10, 3, 18, 15))]);
      expect(cut.end, DateTime.utc(2026, 10, 3, 18, 15));
    });

    test('a patch sets them, keeps them without the key, and cuts them to a moved end', () async {
      final created = await create(workout());

      final set = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: created.id,
        pauses: [WorkoutPause(start: span(first).$1, end: span(first).$2)],
        imageUrl: imageUrl,
      );
      expect(spans(set), [span(first)]);

      final renamed = await h.db.patchWorkout(userId: ownerId, workoutId: created.id, name: 'R', imageUrl: imageUrl);
      expect(spans(renamed), [span(first)]);

      final cut = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: created.id,
        start: DateTime.utc(2026, 10, 3, 18, 15),
        imageUrl: imageUrl,
      );
      expect(spans(cut), [(DateTime.utc(2026, 10, 3, 18, 15), DateTime.utc(2026, 10, 3, 18, 20))]);

      final cleared = await h.db.patchWorkout(
        userId: ownerId,
        workoutId: created.id,
        pauses: const [],
        imageUrl: imageUrl,
      );
      expect(cleared.pauses, isEmpty);
    });

    test('pauses outside the workout are a 400 invalid_pauses, and nothing is written', () async {
      final created = await create(
        workout({
          'pauses': [first],
        }),
      );

      Future<void> rejected(Future<Object?> write) async {
        try {
          await write;
          fail('expected the pauses check to refuse it');
        } on ServerException catch (e) {
          expect(apiExceptionForDbError(e), isA<BadRequest>().having((e) => e.code, 'code', 'invalid_pauses'));
        }
      }

      await rejected(
        h.db.patchWorkout(
          userId: ownerId,
          workoutId: created.id,
          pauses: [WorkoutPause(start: DateTime.utc(2026, 10, 3, 18, 50), end: DateTime.utc(2026, 10, 3, 19, 10))],
          imageUrl: imageUrl,
        ),
      );
      await rejected(
        replace(
          created.id,
          workout({
            'pauses': [
              {'start': '2026-10-03T17:50:00Z', 'end': '2026-10-03T18:05:00Z'},
            ],
          }),
        ),
      );
      final kept = await h.db.getWorkout(userId: ownerId, workoutId: created.id, imageUrl: imageUrl);
      expect(spans(kept), [span(first)]);
    });
  });
}

class _Harness extends DatabaseTestBase;
