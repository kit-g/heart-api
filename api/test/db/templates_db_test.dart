@Tags(['db'])
library;

import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Full integration coverage of the `ApiTemplateService` query strings against a
/// live Postgres: template CRUD, plus the sharing flow reworked for cursor
/// pagination (idempotent share create, `limit + 1` list keyed on the share id,
/// delete-by-uuid).
///
/// Tagged `db` — skipped by the default `dart test`. Run with:
///   dart test --run-skipped -t db
void main() {
  final h = _Harness();

  late String coachId; // owns templates; shares to student
  late String studentId;
  late String strangerId;
  late String listOwnerId; // isolated, for getTemplates pagination

  TemplateRequest tReq(String userId, String name, {int order = 0, String? id}) =>
      TemplateRequest(userId: userId, name: name, order: order, id: id);

  /// Number of `templates` rows for [id] — used to confirm a replayed create
  /// did not insert a second row.
  Future<int> templateRowCount(String id) async {
    final rows = await h.exec('SELECT count(*) AS n FROM templates WHERE id = @id::uuid', {'id': id});
    return rows.first.toColumnMap()['n'] as int;
  }

  /// A coach-owned master template with one exercise + set, ready to share.
  Future<String> seedMasterTemplate() async {
    final templateId = await h.insertId(
      'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
      {'u': coachId, 'n': h.uniqueName('Master')},
    );
    final exerciseId = await h.seedGlobalExercise();
    final teId = await h.insertId(
      'INSERT INTO template_exercises (template_id, exercise_id, exercise_order) VALUES (@t, @e, 0) RETURNING id',
      {'t': templateId, 'e': exerciseId},
    );
    await h.exec(
      'INSERT INTO template_exercise_sets (template_exercise_id, weight, reps, set_order) VALUES (@te, 100, 5, 0)',
      {'te': teId},
    );
    return templateId;
  }

  setUpAll(() async {
    await h.setupDatabase();
    coachId = await h.seedProfile();
    studentId = await h.seedProfile();
    strangerId = await h.seedProfile();
    listOwnerId = await h.seedProfile();
    await h.seedConnection(initiator: coachId, target: studentId, role: 'COACH');
  });

  tearDownAll(h.teardownDatabase);

  group('template CRUD', () {
    test('createTemplate persists and getTemplate reads it back', () async {
      final (created, isNew) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, 'Leg day'));
      expect(created.name, 'Leg day');
      expect(isNew, isTrue);

      final fetched = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(fetched.id, created.id);
      expect(fetched.name, 'Leg day');
    });

    test('getTemplate is owner-scoped (NotFound for another user)', () async {
      final (created, _) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, 'Private'));
      await expectLater(
        h.db.getTemplate(userId: strangerId, templateId: created.id),
        throwsA(isA<NotFound>()),
      );
    });

    test('getTemplates walks the owner\'s arrangement with limit+1 pagination', () async {
      // Deliberately out of creation order: the third one created sits first.
      final (t1, _) = await h.db.createTemplateOrExisting(userId: listOwnerId, body: tReq(listOwnerId, 'T1', order: 1));
      final (t2, _) = await h.db.createTemplateOrExisting(userId: listOwnerId, body: tReq(listOwnerId, 'T2', order: 2));
      final (t0, _) = await h.db.createTemplateOrExisting(userId: listOwnerId, body: tReq(listOwnerId, 'T0', order: 0));

      final page1 = await h.db.getTemplates(userId: listOwnerId, limit: 1);
      expect(page1.items, hasLength(1));
      expect(page1.hasMore, isTrue);
      expect(page1.items.single.id, t0.id, reason: 'order_index wins over creation order');

      OrderedCursor after(Template t) => OrderedCursor(order: t.order, id: t.id);

      final page2 = await h.db.getTemplates(userId: listOwnerId, cursor: after(page1.items.single), limit: 1);
      expect(page2.items.single.id, t1.id);
      expect(page2.hasMore, isTrue);

      final page3 = await h.db.getTemplates(userId: listOwnerId, cursor: after(page2.items.single), limit: 1);
      expect(page3.items.single.id, t2.id);
      expect(page3.hasMore, isFalse);
    });

    test('templates sharing an order_index page by id without repeating or skipping', () async {
      final owner = await h.seedProfile();
      final created = [
        for (var i = 0; i < 5; i++)
          (await h.db.createTemplateOrExisting(userId: owner, body: tReq(owner, 'Tied $i'))).$1,
      ];

      final walked = <String>[];
      OrderedCursor? cursor;
      do {
        final page = await h.db.getTemplates(userId: owner, cursor: cursor, limit: 2);
        walked.addAll(page.items.map((t) => t.id));
        cursor = page.hasMore ? OrderedCursor(order: page.items.last.order, id: page.items.last.id) : null;
      } while (cursor != null);

      // All at order 0, so the id tie-break has to carry the whole walk.
      expect(walked, created.map((t) => t.id).toList());
    });

    test('updateTemplate renames an owned template', () async {
      final (created, _) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, 'Before'));
      final updated = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: tReq(coachId, 'After'));
      expect(updated.id, created.id);
      expect(updated.name, 'After');
    });

    test('updateTemplate on a template you do not own throws NotFound', () async {
      final (created, _) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, 'Mine'));
      await expectLater(
        h.db.updateTemplate(userId: strangerId, templateId: created.id, body: tReq(strangerId, 'Yours')),
        throwsA(isA<NotFound>()),
      );
    });

    test('deleteTemplate removes an owned template', () async {
      final (created, _) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, 'Temp'));
      await h.db.deleteTemplate(coachId: coachId, templateId: created.id);
      await expectLater(
        h.db.getTemplate(userId: coachId, templateId: created.id),
        throwsA(isA<NotFound>()),
      );
    });
  });

  // heart-api#66: anonymous-account upsync replay. Templates have no
  // natural key (two may share a name — see the regression test below), so a
  // client-minted id owned by the caller is the only thing a retry can land
  // on; unlike exercises/workouts/goals there is no name-match fallback.
  group('idempotent create (heart-api#66)', () {
    test('reposting the same client id is idempotent: first creates, second is a no-op', () async {
      const id = '019def00-0000-7000-8000-00000000a001';
      final name = h.uniqueName('Idempotent');

      final (first, firstCreated) = await h.db.createTemplateOrExisting(
        userId: coachId,
        body: tReq(coachId, name, id: id),
      );
      expect(firstCreated, isTrue);
      expect(first.id, id);

      // Same id, different payload — the replay is ignored wholesale, not
      // merged; the original row comes back untouched.
      final (second, secondCreated) = await h.db.createTemplateOrExisting(
        userId: coachId,
        body: tReq(coachId, h.uniqueName('ShouldBeIgnored'), id: id),
      );
      expect(secondCreated, isFalse);
      expect(second.id, id);
      expect(second.name, name);

      expect(await templateRowCount(id), 1);
    });

    test('two templates may share a name — templates have no natural key', () async {
      final name = h.uniqueName('SameName');
      final (a, aCreated) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, name));
      final (b, bCreated) = await h.db.createTemplateOrExisting(userId: coachId, body: tReq(coachId, name));

      expect(aCreated, isTrue);
      expect(bCreated, isTrue);
      expect(a.id, isNot(b.id));
    });

    test('an id already owned by a different user is Forbidden with id_taken', () async {
      const id = '019def00-0000-7000-8000-00000000a002';
      await h.db.createTemplateOrExisting(
        userId: coachId,
        body: tReq(coachId, h.uniqueName('Theirs'), id: id),
      );

      await expectLater(
        h.db.createTemplateOrExisting(
          userId: strangerId,
          body: tReq(strangerId, h.uniqueName('AttemptedTake'), id: id),
        ),
        throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
      );
    });

    // Regression: the foreign-id check and the folder-ownership guard are two
    // independent conditions on the same INSERT guard; if a bad folderId
    // alone were allowed to block the insert, a hostile id_taken attempt that
    // also happened to name a folder it didn't own would never trip the pkey
    // violation, and would see a misleading 404 instead. The foreign id must win.
    test('a foreign id with an invalid folderId is still id_taken, not folder NotFound', () async {
      const id = '019def00-0000-7000-8000-00000000a003';
      await h.db.createTemplateOrExisting(
        userId: coachId,
        body: tReq(coachId, h.uniqueName('Theirs'), id: id),
      );

      await expectLater(
        h.db.createTemplateOrExisting(
          userId: strangerId,
          body: TemplateRequest(
            userId: strangerId,
            id: id,
            name: h.uniqueName('AttemptedTake'),
            folderId: '00000000-0000-7000-8000-000000000000', // owned by no one
          ),
        ),
        throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
      );
    });
  });

  group('template shares', () {
    test('shareTemplate returns the share uuid and is idempotent', () async {
      final master = await seedMasterTemplate();

      final first = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master);
      expect(first.id, isNotEmpty);
      expect(first.id, contains('-')); // a uuid, not the old composite

      // Second call hits the `_existing` branch — COALESCE must surface ex.id.
      final again = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master);
      expect(again.id, equals(first.id));
    });

    test('getTemplateShares paginates with limit+1 and walks by share id', () async {
      // A fresh coach so the share list is isolated from other cases.
      final coach = await h.seedProfile();
      final student = await h.seedProfile();
      await h.seedConnection(initiator: coach, target: student, role: 'COACH');
      final mA = await h.insertId(
        'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
        {'u': coach, 'n': h.uniqueName('MA')},
      );
      final mB = await h.insertId(
        'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
        {'u': coach, 'n': h.uniqueName('MB')},
      );

      await h.db.shareTemplate(coachId: coach, targetUserId: student, masterTemplateId: mA);
      final shareB = await h.db.shareTemplate(coachId: coach, targetUserId: student, masterTemplateId: mB);

      final firstPage = await h.db.getTemplateShares(userId: coach, limit: 1);
      expect(firstPage.items, hasLength(1));
      expect(firstPage.hasMore, isTrue);
      expect(firstPage.items.single.id, equals(shareB.id)); // newest first

      final secondPage = await h.db.getTemplateShares(userId: coach, cursor: firstPage.items.single.id, limit: 1);
      expect(secondPage.items, hasLength(1));
      expect(secondPage.hasMore, isFalse);
      expect(secondPage.items.single.id, isNot(equals(shareB.id)));
    });

    test('copying an exercise into the student library carries its movement over', () async {
      // A fresh pair so the student's library starts without the exercise and
      // the share is forced down the _copied_exercises branch.
      final coach = await h.seedProfile();
      final student = await h.seedProfile();
      await h.seedConnection(initiator: coach, target: student, role: 'COACH');

      // Coach-owned, not global: a global would resolve by name for the student
      // and never reach the _copied_exercises INSERT this test is about.
      final name = h.uniqueName('Movement');
      final exerciseId = await h.insertId(
        'INSERT INTO exercises (name, category, target, user_id, movement) '
        'VALUES (@n, @c, @t, @u, @m::jsonb) RETURNING id',
        {
          'n': name,
          'c': 'Barbell',
          't': 'Legs',
          'u': coach,
          'm':
              '{"groups": ["squat_bilateral"], "axialLoad": "high", "stability": "free", '
              '"unilateral": false, "impact": "none", "skill": "moderate"}',
        },
      );

      final templateId = await h.insertId(
        'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
        {'u': coach, 'n': h.uniqueName('MovementMaster')},
      );
      await h.exec(
        'INSERT INTO template_exercises (template_id, exercise_id, exercise_order) VALUES (@t, @e, 0)',
        {'t': templateId, 'e': exerciseId},
      );

      await h.db.shareTemplate(coachId: coach, targetUserId: student, masterTemplateId: templateId);

      // The student's copy must keep the substitution data, or a shared
      // exercise silently loses the ability to offer swaps.
      final rows = await h.db.getExercises(student);
      final copy = (rows['exercises'] as List).cast<Map<String, dynamic>>().firstWhere(
        (e) => e['name'] == name && e['own'] == true,
      );
      expect((copy['movement'] as Map)['groups'], ['squat_bilateral']);
      expect((copy['movement'] as Map)['axialLoad'], 'high');
      expect(
        (await h.db.getCoachedExercises(student)).keys,
        [copy['id']],
        reason: 'the copy says whose words its name is',
      );
    });

    test('a coach\'s exercise matches the student\'s whatever its case', () async {
      final coach = await h.seedProfile();
      final student = await h.seedProfile();
      await h.seedConnection(initiator: coach, target: student, role: 'COACH');
      final name = h.uniqueName('Bench');
      Future<String> custom(String owner, String name) => h.insertId(
        "INSERT INTO exercises (name, category, target, user_id) VALUES (@n, 'Barbell', 'Chest', @u) RETURNING id",
        {'n': name, 'u': owner},
      );
      final coaches = await custom(coach, name);
      final students = await custom(student, name.toLowerCase());
      final master = await h.insertId(
        'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
        {'u': coach, 'n': h.uniqueName('CaseMaster')},
      );
      await h.exec(
        'INSERT INTO template_exercises (template_id, exercise_id, exercise_order) VALUES (@t, @e, 0)',
        {'t': master, 'e': coaches},
      );

      await h.db.shareTemplate(coachId: coach, targetUserId: student, masterTemplateId: master);

      final used = await h.exec(
        'SELECT te.exercise_id::text FROM template_exercises te JOIN templates t ON t.id = te.template_id '
        'WHERE t.user_id = @s AND t.source_template_id = @m::uuid',
        {'s': student, 'm': master},
      );
      expect(used.single[0], students);
      expect(await h.db.getCoachedExercises(student), isEmpty, reason: 'nothing was copied');
    });

    test('shareTemplate reports the master it came from', () async {
      final master = await seedMasterTemplate();
      final share = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master);
      expect(share.masterTemplateId, master);
    });

    // The permission gate used to check only that a connection row existed, so
    // anyone who had ever sent a request — or been blocked — could push
    // templates into the other person's library.
    for (final status in ['pending', 'declined', 'severed', 'blocked', 'paused']) {
      test('a $status connection is not permission to assign', () async {
        final coach = await h.seedProfile();
        final student = await h.seedProfile();
        await h.seedConnection(initiator: coach, target: student, role: 'COACH', status: status);
        final master = await h.insertId(
          'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
          {'u': coach, 'n': h.uniqueName('Gated')},
        );

        await expectLater(
          h.db.shareTemplate(coachId: coach, targetUserId: student, masterTemplateId: master),
          throwsA(isA<Forbidden>()),
        );
      });
    }

    test('deleteShare removes the share by its uuid', () async {
      final master = await seedMasterTemplate();
      final share = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master);

      await h.db.deleteShare(coachId: coachId, shareId: share.id);

      final after = await h.db.getTemplateShares(userId: coachId, limit: 50);
      expect(after.items.map((s) => s.id), isNot(contains(share.id)));
    });
  });

  group('ids and set types round-trip (heart-api#83)', () {
    late String exerciseA;
    late String exerciseB;

    setUpAll(() async {
      exerciseA = await h.seedGlobalExercise();
      exerciseB = await h.seedGlobalExercise();
    });

    TemplateRequest body(String owner, List<TemplateExerciseRequest> exercises, {String? id}) =>
        TemplateRequest(userId: owner, name: 'Typed', id: id, exercises: exercises);

    List<ExerciseSet> setsOf(Template t, int exercise) => t.elementAt(exercise).toList();

    Future<Map<String, dynamic>> stored(String setId) async => (await h.exec(
      'SELECT template_exercise_id, set_type, weight FROM template_exercise_sets WHERE id = @id::uuid',
      {'id': setId},
    )).single.toColumnMap();

    Future<int> rowsOf(String setId) async =>
        (await h.exec(
              'SELECT count(*) AS n FROM template_exercise_sets WHERE id = @id::uuid',
              {'id': setId},
            )).single.toColumnMap()['n']
            as int;

    test('a create keeps the payload ids and set types, and reads them back', () async {
      final exerciseId = uuidV7();
      final warmUp = uuidV7();
      final working = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: warmUp, weight: 40, reps: 10, setType: .warmup),
              TemplateSetRequest(id: working, weight: 100, reps: 5),
            ],
          ),
        ]),
      );

      expect(created.single.id, exerciseId);
      expect(setsOf(created, 0).map((s) => s.id), [warmUp, working]);
      expect(setsOf(created, 0).map((s) => s.setType), [SetType.warmup, SetType.normal]);

      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(read.single.id, exerciseId);
      expect(setsOf(read, 0).map((s) => s.id), [warmUp, working]);
      expect(setsOf(read, 0).map((s) => s.setType), [SetType.warmup, SetType.normal]);
      expect((await stored(working))['set_type'], isNull);
    });

    test('sides: a create stores them, a replace that leaves them out keeps them (heart-api#445)', () async {
      final exerciseId = uuidV7();
      final left = uuidV7();
      final both = uuidV7();
      Future<Object?> sides(String setId) async => (await h.exec(
        'SELECT sides FROM template_exercise_sets WHERE id = @id::uuid',
        {'id': setId},
      )).single.toColumnMap()['sides'];
      await h.exec('UPDATE exercises SET one_sided = true WHERE id = @id::uuid', {'id': exerciseA});
      addTearDown(() => h.exec('UPDATE exercises SET one_sided = false WHERE id = @id::uuid', {'id': exerciseA}));

      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: left, weight: 20, reps: 8, sides: .left),
              TemplateSetRequest(id: both, weight: 20, reps: 8),
            ],
          ),
        ]),
      );
      expect(setsOf(created, 0).map((s) => s.sides), [SetSides.left, SetSides.both]);
      expect(created.single.exercise.oneSided, isTrue);
      expect(await sides(left), 'left');
      expect(await sides(both), isNull);

      // as a build that never heard of sides replaces it
      final replaced = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: left, weight: 22, reps: 8),
              TemplateSetRequest(id: both, weight: 22, reps: 8),
            ],
          ),
        ]),
      );
      expect(setsOf(replaced, 0).map((s) => s.sides), [SetSides.left, SetSides.both]);
      expect(await sides(left), 'left');

      final said = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: left, weight: 22, reps: 8, sides: .both),
              TemplateSetRequest(id: both, weight: 22, reps: 8, sides: .right),
            ],
          ),
        ]),
      );
      expect(setsOf(said, 0).map((s) => s.sides), [SetSides.both, SetSides.right]);
      expect(await sides(left), isNull);
      expect(await sides(both), 'right');

      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(setsOf(read, 0).map((s) => s.sides), [SetSides.both, SetSides.right]);
      expect(read.single.exercise.oneSided, isTrue);
    });

    test('a replace updates kept rows in place, inserts new ones and deletes the dropped', () async {
      final keptExercise = uuidV7();
      final droppedExercise = uuidV7();
      final kept = uuidV7();
      final moved = uuidV7();
      final dropped = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: keptExercise,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: kept, weight: 100, reps: 5, setType: .warmup),
              TemplateSetRequest(id: dropped, weight: 100, reps: 5),
            ],
          ),
          TemplateExerciseRequest(
            id: droppedExercise,
            exerciseId: exerciseB,
            order: 1,
            sets: [TemplateSetRequest(id: moved, weight: 20, reps: 12, setType: .drop)],
          ),
        ]),
      );

      final added = uuidV7();
      final replaced = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: keptExercise,
            exerciseId: exerciseA,
            order: 0,
            sets: [
              TemplateSetRequest(id: kept, weight: 105, reps: 5),
              // moved here from the exercise this body drops
              TemplateSetRequest(id: moved, weight: 20, reps: 12),
              TemplateSetRequest(id: added, weight: 60, reps: 8, setType: .failure),
            ],
          ),
        ]),
      );

      expect(replaced.single.id, keptExercise);
      expect(setsOf(replaced, 0).map((s) => s.id), [kept, moved, added]);
      // an absent set_type keeps what is stored
      expect(setsOf(replaced, 0).map((s) => s.setType), [SetType.warmup, SetType.drop, SetType.failure]);
      expect(setsOf(replaced, 0).first.weight, 105.0);

      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(read.single.id, keptExercise);
      expect(setsOf(read, 0).map((s) => s.id), [kept, moved, added]);
      expect((await stored(moved))['template_exercise_id'], keptExercise);
      expect(await rowsOf(dropped), 0);
      final exercises = await h.exec(
        'SELECT id FROM template_exercises WHERE template_id = @t::uuid',
        {'t': created.id},
      );
      expect(exercises.map((r) => r.toColumnMap()['id']), [keptExercise]);
    });

    test('a replace that swaps two exercises and trades their sets keeps every id and type', () async {
      final first = uuidV7();
      final second = uuidV7();
      final a = uuidV7();
      final b = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: first,
            exerciseId: exerciseA,
            order: 0,
            sets: [TemplateSetRequest(id: a, weight: 40, reps: 10, setType: .warmup)],
          ),
          TemplateExerciseRequest(
            id: second,
            exerciseId: exerciseB,
            order: 1,
            sets: [TemplateSetRequest(id: b, weight: 20, reps: 12, setType: .drop)],
          ),
        ]),
      );

      await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: second,
            exerciseId: exerciseB,
            order: 0,
            sets: [TemplateSetRequest(id: a, weight: 40, reps: 10)],
          ),
          TemplateExerciseRequest(
            id: first,
            exerciseId: exerciseA,
            order: 1,
            sets: [TemplateSetRequest(id: b, weight: 20, reps: 12)],
          ),
        ]),
      );

      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(read.map((e) => e.id), [second, first]);
      expect(setsOf(read, 0).single.id, a);
      expect(setsOf(read, 0).single.setType, SetType.warmup);
      expect(setsOf(read, 1).single.id, b);
      expect(setsOf(read, 1).single.setType, SetType.drop);
    });

    test('an explicit normal clears a stored set type', () async {
      final setId = uuidV7();
      final exerciseId = uuidV7();
      TemplateRequest withType(SetType? type) => body(coachId, [
        TemplateExerciseRequest(
          id: exerciseId,
          exerciseId: exerciseA,
          order: 0,
          sets: [TemplateSetRequest(id: setId, weight: 40, reps: 10, setType: type)],
        ),
      ]);
      final created = await h.db.createTemplate(userId: coachId, body: withType(.warmup));

      await h.db.updateTemplate(userId: coachId, templateId: created.id, body: withType(null));
      expect((await stored(setId))['set_type'], 'w');

      final cleared = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: withType(.normal));
      expect(setsOf(cleared, 0).single.setType, SetType.normal);
      expect((await stored(setId))['set_type'], isNull);
    });

    test('saving the same workout as a template twice mints fresh ids for the second', () async {
      final exerciseId = uuidV7();
      final setId = uuidV7();
      TemplateRequest fromWorkout() => body(coachId, [
        TemplateExerciseRequest(
          id: exerciseId,
          exerciseId: exerciseA,
          order: 0,
          sets: [TemplateSetRequest(id: setId, weight: 100, reps: 5, setType: .warmup)],
        ),
      ]);

      final first = await h.db.createTemplate(userId: coachId, body: fromWorkout());
      final second = await h.db.createTemplate(userId: coachId, body: fromWorkout());

      expect(first.single.id, exerciseId);
      expect(second.single.id, isNot(exerciseId));
      expect(setsOf(second, 0).single.id, isNot(setId));
      expect(setsOf(second, 0).single.setType, SetType.warmup);
      // the first template is untouched
      final read = await h.db.getTemplate(userId: coachId, templateId: first.id);
      expect(setsOf(read, 0).single.id, setId);
    });

    test('a replace naming another template\'s ids inserts fresh rows and leaves that template alone', () async {
      final foreignSet = uuidV7();
      final foreignExercise = uuidV7();
      final other = await h.db.createTemplate(
        userId: strangerId,
        body: body(strangerId, [
          TemplateExerciseRequest(
            id: foreignExercise,
            exerciseId: exerciseA,
            order: 0,
            sets: [TemplateSetRequest(id: foreignSet, weight: 1, reps: 1)],
          ),
        ]),
      );
      final mine = await h.db.createTemplate(userId: coachId, body: body(coachId, []));

      final replaced = await h.db.updateTemplate(
        userId: coachId,
        templateId: mine.id,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: foreignExercise,
            exerciseId: exerciseA,
            order: 0,
            sets: [TemplateSetRequest(id: foreignSet, weight: 999, reps: 1)],
          ),
        ]),
      );

      expect(replaced.single.id, isNot(foreignExercise));
      expect(setsOf(replaced, 0).single.id, isNot(foreignSet));
      final theirs = await h.db.getTemplate(userId: strangerId, templateId: other.id);
      expect(theirs.single.id, foreignExercise);
      expect(setsOf(theirs, 0).single.weight, 1.0);
    });

    test('a replace refused for its folder writes nothing', () async {
      final setId = uuidV7();
      final exerciseId = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [TemplateSetRequest(id: setId, weight: 100, reps: 5)],
          ),
        ]),
      );

      await expectLater(
        h.db.updateTemplate(
          userId: coachId,
          templateId: created.id,
          body: TemplateRequest(
            userId: coachId,
            folderId: uuidV7(),
            movesFolder: true,
            exercises: [
              TemplateExerciseRequest(
                id: exerciseId,
                exerciseId: exerciseA,
                order: 0,
                sets: [TemplateSetRequest(id: setId, weight: 1, reps: 1, setType: .failure)],
              ),
            ],
          ),
        ),
        throwsA(isA<NotFound>()),
      );

      final row = await stored(setId);
      expect(row['weight'], 100.0);
      expect(row['set_type'], isNull);
    });

    test('a replace by someone else touches nothing', () async {
      final setId = uuidV7();
      final exerciseId = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            id: exerciseId,
            exerciseId: exerciseA,
            order: 0,
            sets: [TemplateSetRequest(id: setId, weight: 100, reps: 5)],
          ),
        ]),
      );

      await expectLater(
        h.db.updateTemplate(
          userId: strangerId,
          templateId: created.id,
          body: body(strangerId, [
            TemplateExerciseRequest(
              id: exerciseId,
              exerciseId: exerciseA,
              order: 0,
              sets: [TemplateSetRequest(id: setId, weight: 1, reps: 1)],
            ),
          ]),
        ),
        throwsA(isA<NotFound>()),
      );
      expect((await stored(setId))['weight'], 100.0);
    });

    test('an assigned copy carries the master\'s set types', () async {
      final master = await h.db.createTemplate(
        userId: coachId,
        body: body(coachId, [
          TemplateExerciseRequest(
            exerciseId: exerciseA,
            order: 0,
            sets: [
              const TemplateSetRequest(weight: 40, reps: 10, setType: .warmup),
              const TemplateSetRequest(weight: 100, reps: 5),
            ],
          ),
        ]),
      );

      final share = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master.id);
      final copy = await h.db.getTemplate(userId: studentId, templateId: share.studentTemplateId);

      expect(setsOf(copy, 0).map((s) => s.setType), [SetType.warmup, SetType.normal]);
      expect(setsOf(copy, 0).map((s) => s.id), isNot(anyElement(isIn(setsOf(master, 0).map((s) => s.id)))));
    });
  });

  group('rest and the new targets (heart-api#230)', () {
    late String exerciseId;

    setUpAll(() async {
      exerciseId = await h.seedGlobalExercise();
    });

    TemplateRequest body({String? teId, int? rest, bool setsRest = false, SetTarget? target}) => TemplateRequest(
      userId: coachId,
      name: 'Rested',
      exercises: [
        TemplateExerciseRequest(
          id: teId,
          exerciseId: exerciseId,
          order: 0,
          rest: rest,
          setsRest: setsRest,
          sets: [TemplateSetRequest(reps: 5, target: target)],
        ),
      ],
    );

    test('rest is stored, kept by a replace that leaves it out, and cleared by null', () async {
      final teId = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(teId: teId, rest: 150, setsRest: true),
      );
      expect(created.single.rest, 150);
      expect((await h.db.getTemplate(userId: coachId, templateId: created.id)).single.rest, 150);

      final kept = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(teId: teId),
      );
      expect(kept.single.rest, 150, reason: 'a build that predates rest');

      final cleared = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: body(teId: teId, setsRest: true),
      );
      expect(cleared.single.rest, isNull);
    });

    test('a superset is stored, kept by a replace that leaves it out, and cleared by null', () async {
      final teId = uuidV7();
      TemplateRequest grouped({int? superset, bool sets = false}) => TemplateRequest(
        userId: coachId,
        name: 'Paired',
        exercises: [
          TemplateExerciseRequest(
            id: teId,
            exerciseId: exerciseId,
            order: 0,
            superset: superset,
            setsSuperset: sets,
            sets: [const TemplateSetRequest(reps: 10)],
          ),
        ],
      );
      final created = await h.db.createTemplate(userId: coachId, body: grouped(superset: 1, sets: true));
      expect(created.single.superset, 1);
      final kept = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: grouped());
      expect(kept.single.superset, 1);
      final cleared = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: grouped(sets: true));
      expect(cleared.single.superset, isNull);
    });

    test('an open slot keeps its pattern and total reps, unless a body speaks about them', () async {
      final teId = uuidV7();
      TemplateRequest slot({bool speaks = false, String? pattern, TargetRange? totalReps}) => TemplateRequest(
        userId: coachId,
        name: 'Open',
        exercises: [
          TemplateExerciseRequest(
            id: teId,
            exerciseId: exerciseId,
            order: 0,
            pattern: pattern,
            setsPattern: speaks,
            totalReps: totalReps,
            setsTotalReps: speaks,
            sets: [const TemplateSetRequest(reps: 10)],
          ),
        ],
      );
      final created = await h.db.createTemplate(
        userId: coachId,
        body: slot(speaks: true, pattern: 'vertical_pull', totalReps: const TargetRange(min: 50, max: 100)),
      );
      expect(created.single.pattern, 'vertical_pull');
      expect(created.single.totalReps, const TargetRange(min: 50, max: 100));
      final kept = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: slot());
      expect(kept.single.pattern, 'vertical_pull');
      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(read.single.totalReps, const TargetRange(min: 50, max: 100));
      final cleared = await h.db.updateTemplate(userId: coachId, templateId: created.id, body: slot(speaks: true));
      expect((cleared.single.pattern, cleared.single.totalReps), (null, null));
    });

    test('reps in reserve and a capped AMRAP round-trip', () async {
      final target = SetTarget({.reps: const TargetRange(min: 5, max: 10, amrap: true)}, rir: 1);
      final created = await h.db.createTemplate(
        userId: coachId,
        body: body(target: target),
      );
      final read = (await h.db.getTemplate(userId: coachId, templateId: created.id)).single.single.target!;
      expect(read.rir, 1);
      expect(read[TargetMeasure.reps], const TargetRange(min: 5, max: 10, amrap: true));
    });
  });

  group('targets round-trip (heart-api#195)', () {
    late String exerciseId;

    setUpAll(() async {
      exerciseId = await h.seedGlobalExercise();
    });

    final range = SetTarget({.reps: const TargetRange(min: 6, max: 10)});
    final open = SetTarget({.reps: const TargetRange(min: 8)});

    TemplateRequest withTarget(String setId, SetTarget? target, {String? templateExerciseId}) => TemplateRequest(
      userId: coachId,
      name: 'Targeted',
      exercises: [
        TemplateExerciseRequest(
          id: templateExerciseId,
          exerciseId: exerciseId,
          order: 0,
          sets: [TemplateSetRequest(id: setId, weight: 60, reps: 8, target: target)],
        ),
      ],
    );

    Future<Object?> stored(String setId) async => (await h.exec(
      'SELECT target FROM template_exercise_sets WHERE id = @id::uuid',
      {'id': setId},
    )).single.toColumnMap()['target'];

    test('a create stores the target and every read carries it', () async {
      final setId = uuidV7();
      final created = await h.db.createTemplate(userId: coachId, body: withTarget(setId, range));
      expect(created.first.single.target?[.reps], const TargetRange(min: 6, max: 10));

      final read = await h.db.getTemplate(userId: coachId, templateId: created.id);
      expect(read.first.single.target?[.reps], const TargetRange(min: 6, max: 10));
      expect(read.first.single.toMap()['target'], {
        'reps': {'min': 6, 'max': 10},
      });
    });

    test('a set without a target stores NULL and reads null', () async {
      final setId = uuidV7();
      final created = await h.db.createTemplate(userId: coachId, body: withTarget(setId, SetTarget.none));
      expect(await stored(setId), isNull);
      expect(created.first.single.target, isNull);
      expect(created.first.single.toMap(), containsPair('target', null));
    });

    test('a replace without the key keeps the target; none clears it; a value replaces it', () async {
      final setId = uuidV7();
      final teId = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: withTarget(setId, range, templateExerciseId: teId),
      );

      // a build that predates targets saves the template
      final kept = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: withTarget(setId, null, templateExerciseId: teId),
      );
      expect(kept.first.single.target?[.reps], const TargetRange(min: 6, max: 10));

      final replaced = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: withTarget(setId, open, templateExerciseId: teId),
      );
      expect(replaced.first.single.target?[.reps], const TargetRange(min: 8));

      final cleared = await h.db.updateTemplate(
        userId: coachId,
        templateId: created.id,
        body: withTarget(setId, SetTarget.none, templateExerciseId: teId),
      );
      expect(cleared.first.single.target, isNull);
      expect(await stored(setId), isNull);
    });

    test('a target this server version would not write still round-trips', () async {
      final setId = uuidV7();
      final created = await h.db.createTemplate(
        userId: coachId,
        body: withTarget(
          setId,
          SetTarget.fromJson(const {
            'weight': {'share': 0.8},
          }),
        ),
      );
      expect(created.first.single.toMap()['target'], {
        'weight': {'share': 0.8},
      });
    });

    test('an assigned copy carries the master\'s targets', () async {
      final master = await h.db.createTemplate(userId: coachId, body: withTarget(uuidV7(), range));

      final share = await h.db.shareTemplate(coachId: coachId, targetUserId: studentId, masterTemplateId: master.id);
      final copy = await h.db.getTemplate(userId: studentId, templateId: share.studentTemplateId);

      expect(copy.first.single.target?[.reps], const TargetRange(min: 6, max: 10));
    });
  });
}

class _Harness extends DatabaseTestBase;
