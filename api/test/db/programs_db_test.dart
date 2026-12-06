@Tags(['db'])
library;

import 'package:heart/db/db.dart';
import 'package:heart/models/changes.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Integration coverage of the `ProgramService` query strings, and of the
/// template writes that carry a program and a note, against a live Postgres.
///
/// Tagged `db` — skipped by the default `dart test`. Run with:
///   dart test --run-skipped -t db
void main() {
  final h = _Harness();

  late String exerciseId;

  Program program({String? id, String name = 'Getting stronger'}) {
    return Program(
      id: id,
      name: name,
      perWeek: 3,
      days: {1, 3, 5},
      weeks: 12,
      source: 'getting_stronger_1',
      rules: {exerciseId: const AddWeight(step: 2.5)},
    );
  }

  TemplateRequest session(String userId, String name, int order, {String? id, String? folderId}) {
    return TemplateRequest(
      userId: userId,
      id: id,
      name: name,
      order: order,
      folderId: folderId,
      note: 'why $name',
      exercises: [
        TemplateExerciseRequest(
          exerciseId: exerciseId,
          order: 0,
          sets: [const TemplateSetRequest(weight: 60, reps: 5)],
        ),
      ],
    );
  }

  Future<int> count(String sql, Map<String, dynamic> params) async {
    final rows = await h.exec(sql, params);
    return rows.first.toColumnMap()['n'] as int;
  }

  setUpAll(() async {
    await h.setupDatabase();
    exerciseId = await h.seedGlobalExercise();
  });

  tearDownAll(h.teardownDatabase);

  group('createProgramOrExisting', () {
    test('creates the program and its sessions, in order, as templates of it', () async {
      final userId = await h.seedProfile();
      final (created, isNew) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'B', 1), session(userId, 'A', 0)],
      );

      expect(isNew, isTrue);
      expect(created.name, 'Getting stronger');
      expect(created.perWeek, 3);
      expect(created.days, {1, 3, 5});
      expect(created.rules[exerciseId], const AddWeight(step: 2.5));
      expect(created.sessions, hasLength(2));

      expect(created.joined.keys, unorderedEquals(created.sessions));
      final first = await h.db.getTemplate(userId: userId, templateId: created.sessions.first);
      expect(first.name, 'A');
      expect(first.programId, created.id);
      expect(first.note, 'why A');
      expect(first.single.single.reps, 5);
    });

    test('a session joins when the device says it did', () async {
      final userId = await h.seedProfile();
      final filed = DateTime.utc(2026, 1, 1, 8);
      final base = session(userId, 'A', 0);
      final (created, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [
          TemplateRequest(
            userId: userId,
            name: base.name,
            joined: filed,
            exercises: base.exercises,
          ),
        ],
      );

      expect(created.joined.values.single, filed);
      final template = await h.db.getTemplate(userId: userId, templateId: created.sessions.single);
      expect(template.joined, filed);
    });

    test('a replay returns the stored program and writes no sessions twice', () async {
      final userId = await h.seedProfile();
      final id = uuidV7();
      final body = program(id: id);
      await h.db.createProgramOrExisting(userId: userId, program: body, sessions: [session(userId, 'A', 0)]);
      final (again, isNew) = await h.db.createProgramOrExisting(
        userId: userId,
        program: body,
        sessions: [session(userId, 'A', 0)],
      );

      expect(isNew, isFalse);
      expect(again.id, id);
      expect(await count('SELECT count(*) AS n FROM templates WHERE program_id = @id::uuid', {'id': id}), 1);
    });

    test("another user's program id is id_taken", () async {
      final owner = await h.seedProfile();
      final stranger = await h.seedProfile();
      final id = uuidV7();
      await h.db.createProgramOrExisting(
        userId: owner,
        program: program(id: id),
        sessions: const [],
      );

      expect(
        () => h.db.createProgramOrExisting(
          userId: stranger,
          program: program(id: id),
          sessions: const [],
        ),
        throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
      );
    });

    test('a session filed in a folder the user does not own leaves nothing behind', () async {
      final userId = await h.seedProfile();
      final id = uuidV7();

      await expectLater(
        h.db.createProgramOrExisting(
          userId: userId,
          program: program(id: id),
          sessions: [session(userId, 'A', 0, folderId: uuidV7())],
        ),
        throwsA(isA<NotFound>()),
      );
      expect(await count('SELECT count(*) AS n FROM programs WHERE id = @id::uuid', {'id': id}), 0);
    });

    group('from templates the user already has (heart-api#244)', () {
      test("a folder's templates join as they are, in the order given, beside new ones", () async {
        final userId = await h.seedProfile();
        final folder = await h.db.createFolder(
          userId: userId,
          folder: TemplateFolder(name: 'Push pull'),
        );
        final push = await h.db.createTemplate(
          userId: userId,
          body: session(userId, 'Push', 0, folderId: folder.id),
        );
        final pull = await h.db.createTemplate(
          userId: userId,
          body: session(userId, 'Pull', 1, folderId: folder.id),
        );
        final filed = DateTime.utc(2026, 1, 1, 8);

        final (created, isNew) = await h.db.createProgramOrExisting(
          userId: userId,
          program: program(),
          sessions: [
            // the body of an existing template is not applied, only its place
            TemplateRequest(userId: userId, id: pull.id, name: 'ignored', order: 0, joined: filed),
            TemplateRequest(userId: userId, id: push.id, name: 'ignored', order: 1),
            session(userId, 'Legs', 2),
          ],
        );

        expect(isNew, isTrue);
        expect(created.sessions, hasLength(3));
        expect(created.sessions.take(2), [pull.id, push.id]);
        expect(created.joined[pull.id], filed);
        expect(created.joined[push.id], isNotNull);

        final joined = await h.db.getTemplate(userId: userId, templateId: pull.id);
        expect(joined.programId, created.id);
        expect(joined.name, 'Pull');
        expect(joined.note, 'why Pull');
        expect(joined.folder?.id, folder.id);
        expect(joined.single.single.reps, 5);
        final legs = await h.db.getTemplate(userId: userId, templateId: created.sessions.last);
        expect(legs.name, 'Legs');
        expect(
          await count('SELECT count(*) AS n FROM templates WHERE user_id = @userId', {'userId': userId}),
          3,
        );
      });

      test('one in another program moves to the new one', () async {
        final userId = await h.seedProfile();
        final (first, _) = await h.db.createProgramOrExisting(
          userId: userId,
          program: program(),
          sessions: [session(userId, 'A', 0)],
        );
        final templateId = first.sessions.single;

        final (second, _) = await h.db.createProgramOrExisting(
          userId: userId,
          program: program(name: 'Second'),
          sessions: [TemplateRequest(userId: userId, id: templateId)],
        );

        expect(second.sessions, [templateId]);
        expect((await h.db.getProgram(userId: userId, programId: first.id!)).sessions, isEmpty);
      });

      test("someone else's template is id_taken and nothing is written", () async {
        final owner = await h.seedProfile();
        final stranger = await h.seedProfile();
        final theirs = await h.db.createTemplate(userId: owner, body: session(owner, 'Theirs', 0));
        final id = uuidV7();

        await expectLater(
          h.db.createProgramOrExisting(
            userId: stranger,
            program: program(id: id),
            sessions: [
              session(stranger, 'Mine', 0),
              TemplateRequest(userId: stranger, id: theirs.id),
            ],
          ),
          throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
        );
        expect(await count('SELECT count(*) AS n FROM programs WHERE id = @id::uuid', {'id': id}), 0);
        expect(
          await count('SELECT count(*) AS n FROM templates WHERE user_id = @userId', {'userId': stranger}),
          0,
        );
        final untouched = await h.db.getTemplate(userId: owner, templateId: theirs.id);
        expect(untouched.programId, isNull);
      });

      test('a template sent twice joins once, at its first place', () async {
        final userId = await h.seedProfile();
        final push = await h.db.createTemplate(userId: userId, body: session(userId, 'Push', 5));

        final (created, _) = await h.db.createProgramOrExisting(
          userId: userId,
          program: program(),
          sessions: [
            TemplateRequest(userId: userId, id: push.id, order: 1),
            TemplateRequest(userId: userId, id: push.id, order: 9),
          ],
        );

        expect(created.sessions, [push.id]);
        expect((await h.db.getTemplate(userId: userId, templateId: push.id)).order, 1);
      });

      test('a replay of the program leaves its existing templates where they are', () async {
        final userId = await h.seedProfile();
        final id = uuidV7();
        await h.db.createProgramOrExisting(
          userId: userId,
          program: program(id: id),
          sessions: const [],
        );
        final loose = await h.db.createTemplate(userId: userId, body: session(userId, 'Loose', 0));

        final (again, isNew) = await h.db.createProgramOrExisting(
          userId: userId,
          program: program(id: id),
          sessions: [TemplateRequest(userId: userId, id: loose.id)],
        );

        expect(isNew, isFalse);
        expect(again.sessions, isEmpty);
      });
    });

    test('stops at the cap, archived programs included', () async {
      final userId = await h.seedProfile();
      await h.exec(
        '''
INSERT INTO programs (user_id, name, archived)
SELECT @userId, 'p' || n, n % 2 = 0
FROM generate_series(1, 100) n
''',
        {'userId': userId},
      );

      expect(
        () => h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'program_limit')),
      );
    });
  });

  group('getPrograms and getProgram', () {
    test('list only the caller\'s programs', () async {
      final owner = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (mine, _) = await h.db.createProgramOrExisting(userId: owner, program: program(), sessions: const []);

      expect((await h.db.getPrograms(owner)).map((p) => p.id), [mine.id]);
      expect(await h.db.getPrograms(stranger), isEmpty);
      expect(
        () => h.db.getProgram(userId: stranger, programId: mine.id!),
        throwsA(isA<NotFound>().having((e) => e.code, 'code', 'program_not_found')),
      );
    });
  });

  group('updateProgram', () {
    test('replaces the fields, keeps the source and the sessions', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );

      final updated = await h.db.updateProgram(
        userId: userId,
        programId: stored.id!,
        program: Program(
          name: 'Renamed',
          perWeek: 2,
          archived: true,
          rules: {exerciseId: const NoGrowth()},
          deload: const Deload(every: 6),
          phases: [
            ProgramPhase(name: 'Volume', sessions: [stored.sessions.single], cycles: 4),
          ],
          tests: {stored.sessions.single: const ProgramTest()},
        ),
      );

      expect(updated.name, 'Renamed');
      expect(updated.perWeek, 2);
      expect(updated.days, isEmpty);
      expect(updated.weeks, isNull);
      expect(updated.archived, isTrue);
      expect(updated.rules[exerciseId], const NoGrowth());
      expect(updated.source, 'getting_stronger_1');
      expect(updated.deload, const Deload(every: 6));
      expect(updated.phases.single.cycles, 4);
      expect(updated.tests.keys, [stored.sessions.single]);
      expect(updated.sessions, stored.sessions);
    });

    test("someone else's program is not found", () async {
      final owner = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: owner, program: program(), sessions: const []);

      expect(
        () => h.db.updateProgram(userId: stranger, programId: stored.id!, program: program()),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('deleteProgram', () {
    test('deletes its sessions with it', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );

      await h.db.deleteProgram(userId: userId, programId: stored.id!);

      expect(
        await count('SELECT count(*) AS n FROM templates WHERE id = @id::uuid', {'id': stored.sessions.single}),
        0,
      );
    });

    test('keepTemplates leaves them as plain templates', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );

      await h.db.deleteProgram(userId: userId, programId: stored.id!, keepTemplates: true);

      final kept = await h.db.getTemplate(userId: userId, templateId: stored.sessions.single);
      expect(kept.programId, isNull);
      expect(await h.db.getPrograms(userId), isEmpty);
    });
  });

  group('templates as sessions', () {
    test('an update without the keys keeps the program and the note', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );
      final templateId = stored.sessions.single;

      final updated = await h.db.updateTemplate(
        userId: userId,
        templateId: templateId,
        body: TemplateRequest(userId: userId, name: 'A, renamed by 1.13'),
      );

      expect(updated.programId, stored.id);
      expect(updated.note, 'why A');
    });

    test('an explicit null detaches and clears; an id attaches', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );
      final templateId = stored.sessions.single;

      final detached = await h.db.updateTemplate(
        userId: userId,
        templateId: templateId,
        body: TemplateRequest(userId: userId, name: 'A', movesProgram: true, changesNote: true),
      );
      expect(detached.programId, isNull);
      expect(detached.note, isNull);
      expect((await h.db.getProgram(userId: userId, programId: stored.id!)).sessions, isEmpty);

      final attached = await h.db.updateTemplate(
        userId: userId,
        templateId: templateId,
        body: TemplateRequest(userId: userId, name: 'A', programId: stored.id, movesProgram: true),
      );
      expect(attached.programId, stored.id);
    });

    test("a template can't join someone else's program", () async {
      final owner = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (theirs, _) = await h.db.createProgramOrExisting(userId: owner, program: program(), sessions: const []);

      Object? error;
      try {
        await h.db.createTemplate(
          userId: stranger,
          body: TemplateRequest(userId: stranger, name: 'sneaky', programId: theirs.id),
        );
      } catch (e) {
        error = e;
      }
      expect(apiExceptionForDbError(error!), isA<NotFound>().having((e) => e.code, 'code', 'unknown_program'));
    });
  });

  group('actions', () {
    test('created idempotently, listed in the order taken, deleted to undo', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final programId = stored.id!;
      final pause = ProgramAction(id: uuidV7(), kind: .pause, at: DateTime.utc(2026, 10, 2));

      final (first, isNew) = await h.db.createProgramAction(userId: userId, programId: programId, action: pause);
      final (again, againNew) = await h.db.createProgramAction(userId: userId, programId: programId, action: pause);
      await h.db.createProgramAction(
        userId: userId,
        programId: programId,
        action: ProgramAction(kind: .replay, week: 2, at: DateTime.utc(2026, 10, 1)),
      );

      expect((isNew, againNew), (true, false));
      expect(again.id, first.id);
      final listed = await h.db.getProgramActions(userId: userId, programId: programId);
      expect(listed.map((a) => a.kind), [ProgramActionKind.replay, ProgramActionKind.pause]);
      expect(listed.first.week, 2);

      await h.db.deleteProgramAction(userId: userId, programId: programId, actionId: first.id!);
      expect(await h.db.getProgramActions(userId: userId, programId: programId), hasLength(1));
    });

    test('an advance names its exercises and the workout, and goes with the workout (heart-api#231)', () async {
      final userId = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final workoutId = await h.seedWorkout(userId: userId);
      final next = await h.seedGlobalExercise();
      ProgramAction advance(String workout) => ProgramAction(
        kind: .advance,
        from: exerciseId,
        to: next,
        workoutId: workout,
        at: DateTime.utc(2026, 10, 15),
      );

      final (made, _) = await h.db.createProgramAction(
        userId: userId,
        programId: stored.id!,
        action: advance(workoutId),
      );
      expect((made.from, made.to, made.workoutId), (exerciseId, next, workoutId));

      final theirs = await h.seedWorkout(userId: stranger);
      expect(
        () => h.db.createProgramAction(userId: userId, programId: stored.id!, action: advance(theirs)),
        throwsA(isA<NotFound>().having((e) => e.code, 'code', 'unknown_workout')),
      );

      await h.exec('DELETE FROM workouts WHERE id = @id::uuid', {'id': workoutId});
      expect(await h.db.getProgramActions(userId: userId, programId: stored.id!), isEmpty);
    });

    test('a stage names its exercise, slot and stage, and goes with the workout (heart-api#256)', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final programId = stored.id!;
      final workoutId = await h.seedWorkout(userId: userId);
      final slot = uuidV7();
      expect(await h.db.getProgramActions(userId: userId, programId: programId), isEmpty);

      final (made, created) = await h.db.createProgramAction(
        userId: userId,
        programId: programId,
        action: ProgramAction(
          kind: .stage,
          exercise: exerciseId,
          slot: slot,
          stage: 1,
          workoutId: workoutId,
          at: DateTime.utc(2026, 10, 15),
        ),
      );
      expect(created, isTrue);
      expect(
        (made.kind, made.exercise, made.slot, made.stage, made.workoutId),
        (
          ProgramActionKind.stage,
          exerciseId,
          slot,
          1,
          workoutId,
        ),
      );
      final [read] = (await h.db.getProgramActions(userId: userId, programId: programId)).toList();
      expect(currentStages([read]), {slot: 1});

      await h.exec('DELETE FROM workouts WHERE id = @id::uuid', {'id': workoutId});
      expect(await h.db.getProgramActions(userId: userId, programId: programId), isEmpty);
    });

    test("someone else's program is unknown_program, and its actions are invisible", () async {
      final owner = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (theirs, _) = await h.db.createProgramOrExisting(userId: owner, program: program(), sessions: const []);
      await h.db.createProgramAction(
        userId: owner,
        programId: theirs.id!,
        action: ProgramAction(kind: .pause, at: DateTime.utc(2026, 10, 1)),
      );

      expect(await h.db.getProgramActions(userId: stranger, programId: theirs.id!), isEmpty);
      Object? error;
      try {
        await h.db.createProgramAction(
          userId: stranger,
          programId: theirs.id!,
          action: ProgramAction(kind: .pause, at: DateTime.utc(2026, 10, 1)),
        );
      } catch (e) {
        error = e;
      }
      expect(apiExceptionForDbError(error!), isA<NotFound>().having((e) => e.code, 'code', 'unknown_program'));
    });
  });

  group('bases', () {
    test('one move per workout: a second device replaying the bump gets the first back', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final workoutId = await h.seedWorkout(userId: userId);
      ProgramBase bump() => ProgramBase(
        id: uuidV7(),
        exerciseId: exerciseId,
        value: 102.5,
        workoutId: workoutId,
        at: DateTime.utc(2026, 10, 14),
      );

      final (first, isNew) = await h.db.createProgramBase(userId: userId, programId: stored.id!, base: bump());
      final (second, secondNew) = await h.db.createProgramBase(userId: userId, programId: stored.id!, base: bump());

      expect((isNew, secondNew), (true, false));
      expect(second.id, first.id);
      expect(await h.db.getProgramBases(userId: userId, programId: stored.id!), hasLength(1));
    });

    test('two occurrences of a lift each move their own base from the same workout (heart-api#232)', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final workoutId = await h.seedWorkout(userId: userId);
      final heavy = uuidV7();
      final light = uuidV7();
      ProgramBase bump(String slot, num value) => ProgramBase(
        exerciseId: exerciseId,
        slot: slot,
        value: value,
        workoutId: workoutId,
        at: DateTime.utc(2026, 10, 14),
      );

      final (first, firstNew) = await h.db.createProgramBase(
        userId: userId,
        programId: stored.id!,
        base: bump(heavy, 100),
      );
      final (second, secondNew) = await h.db.createProgramBase(
        userId: userId,
        programId: stored.id!,
        base: bump(light, 80),
      );
      final (again, againNew) = await h.db.createProgramBase(
        userId: userId,
        programId: stored.id!,
        base: bump(heavy, 100),
      );

      expect((firstNew, secondNew, againNew), (true, true, false));
      expect(again.id, first.id);
      expect(second.slot, light);
      final current = currentBases(await h.db.getProgramBases(userId: userId, programId: stored.id!));
      expect((current[heavy]?.value, current[light]?.value), (100, 80));
    });

    test('deleting the workout or the action deletes the move it caused', () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final programId = stored.id!;
      final workoutId = await h.seedWorkout(userId: userId);
      final (replay, _) = await h.db.createProgramAction(
        userId: userId,
        programId: programId,
        action: ProgramAction(kind: .replay, week: 1, at: DateTime.utc(2026, 10, 3)),
      );
      for (final base in [
        ProgramBase(exerciseId: exerciseId, value: 100, at: DateTime.utc(2026, 10, 1)),
        ProgramBase(exerciseId: exerciseId, value: 102.5, workoutId: workoutId, at: DateTime.utc(2026, 10, 2)),
        ProgramBase(exerciseId: exerciseId, value: 92.5, actionId: replay.id, at: DateTime.utc(2026, 10, 3)),
      ]) {
        await h.db.createProgramBase(userId: userId, programId: programId, base: base);
      }

      await h.exec('DELETE FROM workouts WHERE id = @id::uuid', {'id': workoutId});
      await h.db.deleteProgramAction(userId: userId, programId: programId, actionId: replay.id!);

      final left = await h.db.getProgramBases(userId: userId, programId: programId);
      expect(left.single.value, 100);
      expect(left.single.isManual, isTrue);
    });

    test("an exercise the caller can't see, or a workout they don't own, is not found", () async {
      final userId = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final theirWorkout = await h.seedWorkout(userId: stranger);

      expect(
        () => h.db.createProgramBase(
          userId: userId,
          programId: stored.id!,
          base: ProgramBase(exerciseId: uuidV7(), value: 100, at: DateTime.utc(2026, 10, 1)),
        ),
        throwsA(isA<NotFound>().having((e) => e.code, 'code', 'unknown_exercise')),
      );
      expect(
        () => h.db.createProgramBase(
          userId: userId,
          programId: stored.id!,
          base: ProgramBase(exerciseId: exerciseId, value: 100, workoutId: theirWorkout, at: DateTime.utc(2026, 10, 1)),
        ),
        throwsA(isA<NotFound>().having((e) => e.code, 'code', 'unknown_workout')),
      );
    });
  });

  group('marks', () {
    test("the program's workouts at their start and its skips, nobody else's", () async {
      final userId = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );
      final programId = stored.id!;
      final templateId = stored.sessions.single;
      final workoutId = await h.seedWorkout(userId: userId, start: DateTime.utc(2026, 10, 2, 18));
      await h.exec(
        'UPDATE workouts SET template_id = @t::uuid, program_id = @p::uuid WHERE id = @w::uuid',
        {'t': templateId, 'p': programId, 'w': workoutId},
      );
      await h.seedWorkout(userId: userId); // not the program's
      await h.db.createSkip(
        userId: userId,
        skip: TrainingSkip(at: DateTime.utc(2026, 10, 3), templateId: templateId, programId: programId),
      );

      final marks = (await h.db.getProgramMarks(userId: userId, programId: programId)).toList()
        ..sort((a, b) => a.at.compareTo(b.at));

      expect(marks.map((m) => (m.templateId, m.at, m.isWorkout)), [
        (templateId, DateTime.utc(2026, 10, 2, 18), true),
        (templateId, DateTime.utc(2026, 10, 3), false),
      ]);
      final position = ProgramPosition.of(
        await h.db.getProgram(userId: userId, programId: programId),
        marks: marks,
        actions: await h.db.getProgramActions(userId: userId, programId: programId),
        now: DateTime.utc(2026, 10, 4),
      );
      // one session three times a week: the workout and the skip are two of week 1's three
      expect(position.week, 1);
      expect(position.remaining, [templateId]);
    });
  });

  group('history (heart-api#260)', () {
    test("the program's skips oldest first with their reasons, and each workout's session", () async {
      final userId = await h.seedProfile();
      final stranger = await h.seedProfile();
      final (stored, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(),
        sessions: [session(userId, 'A', 0)],
      );
      final programId = stored.id!;
      final templateId = stored.sessions.single;

      expect(await h.db.getProgramSkips(userId: userId, programId: programId), isEmpty);
      expect(await h.db.getProgramWorkouts(userId: userId, programId: programId), isEmpty);

      final workoutId = await h.seedWorkout(userId: userId);
      final loose = await h.seedWorkout(userId: userId);
      await h.exec(
        'UPDATE workouts SET template_id = @t::uuid, program_id = @p::uuid WHERE id = @w::uuid',
        {'t': templateId, 'p': programId, 'w': workoutId},
      );
      await h.exec('UPDATE workouts SET program_id = @p::uuid WHERE id = @w::uuid', {'p': programId, 'w': loose});
      await h.seedWorkout(userId: userId); // not the program's
      for (final (day, reason) in [(5, 'sore'), (3, 'busy')]) {
        await h.db.createSkip(
          userId: userId,
          skip: TrainingSkip(
            at: DateTime.utc(2026, 10, day),
            reason: reason,
            templateId: templateId,
            programId: programId,
          ),
        );
      }
      await h.db.createSkip(
        userId: userId,
        skip: TrainingSkip(at: DateTime.utc(2026, 10, 4), reason: 'tired'),
      );

      final skips = await h.db.getProgramSkips(userId: userId, programId: programId);
      expect(skips.map((skip) => (skip.at, skip.reason, skip.templateId)), [
        (DateTime.utc(2026, 10, 3), 'busy', templateId),
        (DateTime.utc(2026, 10, 5), 'sore', templateId),
      ]);
      expect(await h.db.getProgramWorkouts(userId: userId, programId: programId), {workoutId: templateId, loose: null});
      expect(
        await h.db.getProgramSkips(userId: stranger, programId: programId),
        isEmpty,
        reason: 'only the owner',
      );
      expect(await h.db.getProgramWorkouts(userId: stranger, programId: programId), isEmpty);
    });
  });

  group('every program\'s history in one read (heart-api#458)', () {
    /// Polls until [done] holds. The read waits for every transaction still
    /// writing, and the other suites run theirs in parallel against the same
    /// database: what is due shows up once they finish, not instantly.
    Future<ProgramHistoryChanges> read(
      String userId, {
      String? since,
      bool Function(ProgramHistoryChanges page)? until,
    }) async {
      final done = until ?? (page) => page.programs.isNotEmpty;
      final cursor = switch (since) {
        final String raw => ChangeCursor.parse(raw),
        null => null,
      };
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (true) {
        final page = await h.db.getProgramHistoryChanges(userId: userId, since: cursor);
        if (done(page) || DateTime.now().isAfter(deadline)) return page;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    test('each program whose history changed comes whole, and only once until it changes again', () async {
      final userId = await h.seedProfile();
      final stranger = await h.seedProfile();
      final none = await h.db.getProgramHistoryChanges(userId: userId);
      expect(none.programs, isEmpty);
      expect((none.cursor, none.hasMore), (null, false));

      final (first, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final (second, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(name: 'Second'),
        sessions: const [],
      );
      final (untouched, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(name: 'Untouched'),
        sessions: const [],
      );
      final (theirs, _) = await h.db.createProgramOrExisting(userId: stranger, program: program(), sessions: const []);
      await h.db.createProgramAction(
        userId: stranger,
        programId: theirs.id!,
        action: ProgramAction(kind: .pause, at: DateTime.utc(2026, 10, 1)),
      );

      final (pause, _) = await h.db.createProgramAction(
        userId: userId,
        programId: first.id!,
        action: ProgramAction(kind: .pause, at: DateTime.utc(2026, 10, 2)),
      );
      await h.db.createProgramAction(
        userId: userId,
        programId: first.id!,
        action: ProgramAction(kind: .resume, at: DateTime.utc(2026, 10, 1)),
      );
      await h.db.createProgramBase(
        userId: userId,
        programId: second.id!,
        base: ProgramBase(exerciseId: exerciseId, value: 100, at: DateTime.utc(2026, 10, 3)),
      );

      final all = await read(userId, until: (page) => page.programs.length == 3);
      expect(
        all.programs.map((each) => each.programId),
        [untouched.id, first.id, second.id],
        reason: 'in the order they changed, one with no history among them',
      );
      expect(all.programs.first.actions, isEmpty);
      expect(all.programs.first.bases, isEmpty);
      expect(all.programs[1].actions.map((action) => action.kind), [
        ProgramActionKind.resume,
        ProgramActionKind.pause,
      ]);
      expect(all.programs[1].bases, isEmpty);
      expect(all.programs.last.bases.single.value, 100);
      expect(all.hasMore, isFalse);

      final quiet = await h.db.getProgramHistoryChanges(userId: userId, since: .parse(all.cursor!));
      expect(quiet.programs, isEmpty);
      expect(quiet.cursor, all.cursor, reason: 'nothing new keeps the cursor');

      await h.db.deleteProgramAction(userId: userId, programId: first.id!, actionId: pause.id!);
      await h.db.deleteProgram(userId: userId, programId: second.id!);
      final after = await read(userId, since: all.cursor);
      expect(after.programs.single.programId, first.id, reason: 'a deleted program is not in it');
      expect(after.programs.single.actions.map((action) => action.kind), [ProgramActionKind.resume]);

      final workoutId = await h.seedWorkout(userId: userId);
      await h.db.createProgramBase(
        userId: userId,
        programId: first.id!,
        base: ProgramBase(exerciseId: exerciseId, value: 60, workoutId: workoutId, at: DateTime.utc(2026, 10, 4)),
      );
      final moved = await read(userId, since: after.cursor);
      expect(moved.programs.single.bases.single.workoutId, workoutId);
      await h.db.deleteWorkout(userId: userId, workoutId: workoutId);
      final gone = await read(userId, since: moved.cursor);
      expect(gone.programs.single.bases, isEmpty, reason: 'a base goes with its workout, and the read says so');
    });

    test('a page stops at the program that fills it, and the next one picks up after it', () async {
      final userId = await h.seedProfile();
      final (long, _) = await h.db.createProgramOrExisting(userId: userId, program: program(), sessions: const []);
      final (short, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: program(name: 'Short'),
        sessions: const [],
      );
      await h.exec(
        '''
        INSERT INTO program_bases (user_id, program_id, exercise_id, value, at)
        SELECT @u, @p::uuid, @e::uuid, n, timestamptz '2026-10-01' + n * interval '1 minute'
        FROM generate_series(1, 7000) n
        ''',
        {'u': userId, 'p': long.id, 'e': exerciseId},
      );
      await h.db.createProgramBase(
        userId: userId,
        programId: short.id!,
        base: ProgramBase(exerciseId: exerciseId, value: 1, at: DateTime.utc(2026, 10, 1)),
      );

      final page = await read(userId, until: (page) => page.hasMore);
      expect(page.programs.single.programId, long.id);
      expect(page.programs.single.bases, hasLength(7000), reason: 'one history comes whole');
      expect(page.hasMore, isTrue);
      final next = await read(userId, since: page.cursor);
      expect(next.programs.single.programId, short.id);
      expect(next.hasMore, isFalse);
    });

    test('a page holds up to 50 programs', () async {
      final userId = await h.seedProfile();
      await h.exec(
        '''
        WITH p AS (
          INSERT INTO programs (user_id, name)
          SELECT @u, 'p' || n FROM generate_series(1, 51) n
          RETURNING id
        )
        INSERT INTO program_actions (user_id, program_id, kind, at)
        SELECT @u, id, 'pause', timestamptz '2026-10-01' FROM p
        ''',
        {'u': userId},
      );
      final page = await read(userId, until: (page) => page.programs.length == 50);
      expect((page.programs.length, page.hasMore), (50, true));
      final next = await read(userId, since: page.cursor);
      expect((next.programs.length, next.hasMore), (1, false));
    });

    test('a cursor from another database is stale', () async {
      final userId = await h.seedProfile();
      await expectLater(
        h.db.getProgramHistoryChanges(
          userId: userId,
          since: const ChangeCursor(xid: '18446744073709551000', id: '019a0000-0000-7000-8000-000000000000'),
        ),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'stale_cursor')),
      );
    });
  });
}

class _Harness extends DatabaseTestBase;
