import 'dart:convert';

import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';

/// Route-level HTTP tests for `routes/exercises.dart`, driven through the real
/// app. The exercise services return plain maps, so stubs stay trivial and the
/// focus is the handler glue: locale/owned query parsing, the required-field
/// validation on create, and path-parameter capture on update.
void main() {
  late AppHarness app;

  setUp(() async {
    app = await AppHarness.start();
    when(app.config.supportedLocales).thenReturn(const ['en']);
    when(app.config.defaultLocale).thenReturn('en');
  });

  tearDown(() => app.stop());

  group('GET /exercises', () {
    test('returns the library and threads userId + owned flag to the service', () async {
      when(
        app.db.getExercises(any, locale: anyNamed('locale'), owned: anyNamed('owned')),
      ).thenAnswer((_) async => {'squat': <String, dynamic>{}});

      final res = await app.send('GET', '/exercises?owned=true');
      expect(res.status, 200);
      expect(jsonDecode(res.body), containsPair('squat', anything));
      verify(app.db.getExercises('u1', locale: 'en', owned: true)).called(1);
    });

    test('defaults owned to false when the query flag is absent', () async {
      when(
        app.db.getExercises(any, locale: anyNamed('locale'), owned: anyNamed('owned')),
      ).thenAnswer((_) async => <String, dynamic>{});

      await app.send('GET', '/exercises');
      verify(app.db.getExercises('u1', locale: 'en', owned: false)).called(1);
    });
  });

  group('POST /exercises', () {
    test('creates an exercise from a valid body', () async {
      when(
        app.db.createExercise(
          userId: anyNamed('userId'),
          name: anyNamed('name'),
          category: anyNamed('category'),
          target: anyNamed('target'),
          instructions: anyNamed('instructions'),
        ),
      ).thenAnswer((_) async => {'id': 'e1', 'name': 'Squat', 'created': true});

      final res = await app.send(
        'POST',
        '/exercises',
        body: {
          'name': 'Squat',
          'category': 'legs',
          'target': 'quads',
        },
      );
      // A fresh custom row was actually inserted → 201, not the 200 an
      // idempotent replay resolves to (heart-api#66).
      expect(res.status, 201);
      final decoded = jsonDecode(res.body);
      expect(decoded, containsPair('name', 'Squat'));
      expect(decoded, isNot(contains('created'))); // internal-only, never on the wire
      verify(
        app.db.createExercise(
          userId: 'u1',
          name: 'Squat',
          category: 'legs',
          target: 'quads',
          instructions: null,
        ),
      ).called(1);
    });

    test('an idempotent replay (created: false) responds 200, not 201', () async {
      when(
        app.db.createExercise(
          userId: anyNamed('userId'),
          name: anyNamed('name'),
          category: anyNamed('category'),
          target: anyNamed('target'),
          instructions: anyNamed('instructions'),
        ),
      ).thenAnswer((_) async => {'id': 'e1', 'name': 'Squat', 'created': false});

      final res = await app.send(
        'POST',
        '/exercises',
        body: {
          'name': 'Squat',
          'category': 'legs',
          'target': 'quads',
        },
      );
      expect(res.status, 200);
      final decoded = jsonDecode(res.body);
      expect(decoded, containsPair('name', 'Squat'));
      expect(decoded, isNot(contains('created')));
    });

    test('an id belonging to another account is Forbidden with id_taken', () async {
      when(
        app.db.createExercise(
          userId: anyNamed('userId'),
          name: anyNamed('name'),
          category: anyNamed('category'),
          target: anyNamed('target'),
          instructions: anyNamed('instructions'),
        ),
      ).thenThrow(const Forbidden(code: 'id_taken', reason: 'this id belongs to another account'));

      final res = await app.send(
        'POST',
        '/exercises',
        body: {
          'name': 'Squat',
          'category': 'legs',
          'target': 'quads',
        },
      );
      expect(res.status, 403);
      expect(jsonDecode(res.body), containsPair('code', 'id_taken'));
    });

    test('rejects a missing name / category / target with 400', () async {
      expect((await app.send('POST', '/exercises', body: {'category': 'legs', 'target': 'quads'})).status, 400);
      expect((await app.send('POST', '/exercises', body: {'name': 'Squat', 'target': 'quads'})).status, 400);
      expect((await app.send('POST', '/exercises', body: {'name': 'Squat', 'category': 'legs'})).status, 400);
      verifyNever(
        app.db.createExercise(
          userId: anyNamed('userId'),
          name: anyNamed('name'),
          category: anyNamed('category'),
          target: anyNamed('target'),
          instructions: anyNamed('instructions'),
        ),
      );
    });
  });

  group('POST /exercises/:exerciseId/moves', () {
    const source = '019def00-0000-7000-8000-000000000001';
    const target = '019def00-0000-7000-8000-000000000002';

    ExerciseMoveReport report({bool dryRun = false}) => ExerciseMoveReport(
      sourceId: source,
      targetId: target,
      dryRun: dryRun,
      workoutExercises: 12,
      templateExercises: 2,
      preferences: 1,
      preferencesDropped: 0,
      chartPreferences: 0,
      goals: 1,
      sourceDeleted: true,
    );

    void stubMove() {
      when(
        app.db.moveExerciseHistory(
          userId: anyNamed('userId'),
          sourceId: anyNamed('sourceId'),
          targetId: anyNamed('targetId'),
          dryRun: anyNamed('dryRun'),
          locale: anyNamed('locale'),
        ),
      ).thenAnswer((i) async => report(dryRun: i.namedArguments[#dryRun] as bool));
    }

    test('moves the path exercise onto the body target and answers the report', () async {
      stubMove();

      final res = await app.send('POST', '/exercises/$source/moves', body: {'targetId': target});
      expect(res.status, 200);
      expect(jsonDecode(res.body), {
        'sourceId': source,
        'targetId': target,
        'dryRun': false,
        'workoutExercises': 12,
        'templateExercises': 2,
        'preferences': 1,
        'preferencesDropped': 0,
        'chartPreferences': 0,
        'goals': 1,
        'programs': 0,
        'dayPlans': 0,
        'sourceDeleted': true,
      });
      verify(
        app.db.moveExerciseHistory(
          userId: 'u1',
          sourceId: source,
          targetId: target,
          dryRun: false,
          locale: anyNamed('locale'),
        ),
      ).called(1);
    });

    test('?dryRun=true is forwarded and echoed', () async {
      stubMove();

      final res = await app.send('POST', '/exercises/$source/moves?dryRun=true', body: {'targetId': target});
      expect(res.status, 200);
      expect(jsonDecode(res.body), containsPair('dryRun', true));
      verify(
        app.db.moveExerciseHistory(
          userId: 'u1',
          sourceId: source,
          targetId: target,
          dryRun: true,
          locale: anyNamed('locale'),
        ),
      ).called(1);
    });

    test('moving an exercise onto itself is a 400 same_exercise before any service call', () async {
      final res = await app.send('POST', '/exercises/$source/moves', body: {'targetId': source});
      expect(res.status, 400);
      expect(jsonDecode(res.body), containsPair('code', 'same_exercise'));
      verifyNever(
        app.db.moveExerciseHistory(
          userId: anyNamed('userId'),
          sourceId: anyNamed('sourceId'),
          targetId: anyNamed('targetId'),
          dryRun: anyNamed('dryRun'),
          locale: anyNamed('locale'),
        ),
      );
    });

    test('a missing, malformed or non-v7 target, or a malformed path id, is a 400', () async {
      expect((await app.send('POST', '/exercises/$source/moves', body: <String, dynamic>{})).status, 400);
      expect((await app.send('POST', '/exercises/$source/moves', body: {'targetId': 'crunch'})).status, 400);
      expect(
        (await app.send(
          'POST',
          '/exercises/$source/moves',
          body: {'targetId': '8a6e0804-2bd0-4672-b79d-d97027f9071a'},
        )).status,
        400,
      );
      expect((await app.send('POST', '/exercises/crunch/moves', body: {'targetId': target})).status, 400);
      verifyNever(
        app.db.moveExerciseHistory(
          userId: anyNamed('userId'),
          sourceId: anyNamed('sourceId'),
          targetId: anyNamed('targetId'),
          dryRun: anyNamed('dryRun'),
          locale: anyNamed('locale'),
        ),
      );
    });

    test('a target whose sets cannot hold the source\'s is the service\'s 400 incompatible_exercise', () async {
      when(
        app.db.moveExerciseHistory(
          userId: anyNamed('userId'),
          sourceId: anyNamed('sourceId'),
          targetId: anyNamed('targetId'),
          dryRun: anyNamed('dryRun'),
          locale: anyNamed('locale'),
        ),
      ).thenThrow(
        const BadRequest(
          code: 'incompatible_exercise',
          reason: "the target's sets cannot hold the source's: Reps Only cannot move onto Cardio",
        ),
      );

      final res = await app.send('POST', '/exercises/$source/moves?dryRun=true', body: {'targetId': target});
      expect(res.status, 400);
      expect(jsonDecode(res.body), containsPair('code', 'incompatible_exercise'));
    });

    test('an exercise the user cannot reference is the service\'s 404 unknown_exercise', () async {
      when(
        app.db.moveExerciseHistory(
          userId: anyNamed('userId'),
          sourceId: anyNamed('sourceId'),
          targetId: anyNamed('targetId'),
          dryRun: anyNamed('dryRun'),
          locale: anyNamed('locale'),
        ),
      ).thenThrow(const NotFound(type: 'Exercise', id: target, code: 'unknown_exercise'));

      final res = await app.send('POST', '/exercises/$source/moves', body: {'targetId': target});
      expect(res.status, 404);
      expect(jsonDecode(res.body), containsPair('code', 'unknown_exercise'));
    });
  });

  group('PUT /exercises/:exerciseId', () {
    const e1 = '01900000-0000-7000-8000-0000000000e1';

    test('an id that couldn\'t be an exercise\'s is a 404 that never reaches the database', () async {
      final res = await app.send('PUT', '/exercises/not-a-uuid', body: {'archived': true});
      expect(res.status, 404);
      verifyZeroInteractions(app.db);
    });

    test('captures the path id and forwards the patch fields', () async {
      when(
        app.db.updateExercise(
          userId: anyNamed('userId'),
          exerciseId: anyNamed('exerciseId'),
          category: anyNamed('category'),
          target: anyNamed('target'),
          instructions: anyNamed('instructions'),
          archived: anyNamed('archived'),
        ),
      ).thenAnswer((_) async => {'id': 'e1', 'archived': true});

      final res = await app.send('PUT', '/exercises/$e1', body: {'archived': true});
      expect(res.status, 200);
      verify(
        app.db.updateExercise(
          userId: 'u1',
          exerciseId: e1,
          category: null,
          target: null,
          instructions: null,
          archived: true,
        ),
      ).called(1);
    });

    test('instructions: text sets them, null or an empty string clears them, no key keeps them', () async {
      when(
        app.db.updateExercise(
          userId: anyNamed('userId'),
          exerciseId: anyNamed('exerciseId'),
          instructions: anyNamed('instructions'),
        ),
      ).thenAnswer((_) async => {'id': 'e1'});

      for (final (body, sent) in <(Map<String, dynamic>, ({String? value})?)>[
        ({'instructions': 'Brace first.'}, (value: 'Brace first.')),
        ({'instructions': null}, (value: null)),
        ({'instructions': ''}, (value: null)),
        ({'instructions': ' \n '}, (value: null)),
        (<String, dynamic>{}, null),
      ]) {
        final res = await app.send('PUT', '/exercises/$e1', body: body);
        expect(res.status, 200, reason: '$body');
        final captured = verify(
          app.db.updateExercise(
            userId: 'u1',
            exerciseId: e1,
            instructions: captureAnyNamed('instructions'),
          ),
        ).captured.single;
        expect(captured, sent, reason: '$body');
      }

      for (final bad in [42, 'x' * 10001]) {
        expect((await app.send('PUT', '/exercises/$e1', body: {'instructions': bad})).status, 400);
      }
    });

    test('a rename forwards the name trimmed', () async {
      when(
        app.db.updateExercise(userId: anyNamed('userId'), exerciseId: anyNamed('exerciseId'), name: anyNamed('name')),
      ).thenAnswer((_) async => {'id': 'e1', 'name': 'Bench Press'});

      final res = await app.send('PUT', '/exercises/$e1', body: {'name': '  Bench Press '});
      expect(res.status, 200);
      verify(app.db.updateExercise(userId: 'u1', exerciseId: e1, name: 'Bench Press')).called(1);
    });

    for (final name in ['', '   ']) {
      test('a blank name ("$name") is a 400 and never reaches the database', () async {
        final res = await app.send('PUT', '/exercises/$e1', body: {'name': name});
        expect(res.status, 400);
        verifyNever(app.db.updateExercise(userId: anyNamed('userId'), exerciseId: anyNamed('exerciseId')));
      });
    }

    test('a name over 200 characters is a 400', () async {
      final res = await app.send('PUT', '/exercises/$e1', body: {'name': 'x' * 201});
      expect(res.status, 400);
    });

    test('a name the user already has is a 409 name_taken', () async {
      when(
        app.db.updateExercise(userId: anyNamed('userId'), exerciseId: anyNamed('exerciseId'), name: anyNamed('name')),
      ).thenThrow(const Conflict(code: 'name_taken', reason: 'taken'));

      final res = await app.send('PUT', '/exercises/$e1', body: {'name': 'Squat'});
      expect(res.status, 409);
      expect(jsonDecode(res.body), containsPair('code', 'name_taken'));
    });
  });
}
