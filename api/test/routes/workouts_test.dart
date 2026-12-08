import 'dart:convert';

import 'package:heart/core/handler.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/globals/globals.dart';
import 'package:heart/middleware/database.dart';
import 'package:heart/middleware/s3.dart';
import 'package:heart/models/changes.dart';
import 'package:heart/models/errors.dart';
import 'package:heart/models/imports.dart';
import 'package:heart/routes/workouts.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:relic_core/relic_core.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';
import '../helpers/request.dart';
import '../mocks.mocks.dart';

const _meId = 'u1';
const _targetUserId = 'target-1';

Workout _fakeWorkout(String id) => Workout.fromRow(
  {
    'id': id,
    'name': 'Push',
    'started_at': DateTime.utc(2026, 1, 1),
    'completed_at': null,
    'exercises': const [],
    'images': null,
  },
  imageUrl: (k) => k,
);

void main() {
  late MockApiWorkoutService workouts;
  late MockAppConfig config;

  setUp(() {
    workouts = MockApiWorkoutService();
    config = MockAppConfig();
    when(config.supportedLocales).thenReturn(['en']);
    when(config.defaultLocale).thenReturn('en');
  });

  Request wire(Request req) => req
    ..user = User(id: _meId)
    ..config = config
    ..workoutsService = workouts;

  void stubGetWorkouts(Page<Workout> page) {
    when(
      workouts.getWorkouts(
        locale: anyNamed('locale'),
        userId: anyNamed('userId'),
        targetUserId: anyNamed('targetUserId'),
        imageUrl: anyNamed('imageUrl'),
        cursor: anyNamed('cursor'),
        limit: anyNamed('limit'),
      ),
    ).thenAnswer((_) async => page);
  }

  Request getReq({Map<String, String> query = const {}}) => wire(
    bareRequest(method: Method.get, path: '/accounts/$_targetUserId/workouts', query: query),
  );

  group('getWorkoutChanges (heart-api#542)', () {
    test("answers the feed in the app's workout shape, with the cursor to pass back", () async {
      const since = ChangeCursor(xid: '41', id: '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6');
      when(
        workouts.getWorkoutChanges(
          userId: _meId,
          since: argThat(
            predicate<ChangeCursor?>((cursor) => cursor?.xid == '41' && cursor?.id == since.id),
            named: 'since',
          ),
          limit: 20,
          imageUrl: anyNamed('imageUrl'),
          locale: anyNamed('locale'),
        ),
      ).thenAnswer(
        (_) async => WorkoutChanges(
          upserted: [_fakeWorkout('w-1')],
          deleted: [(id: 'w-2', deletedAt: DateTime.utc(2026, 12, 1))],
          cursor: const ChangeCursor(xid: '42', id: '0198c1a2-b3c4-7d5e-8f60-718293a4b5c7'),
          hasMore: true,
        ),
      );

      final req = wire(
        bareRequest(method: Method.get, path: '/workouts/changes', query: {'since': '$since', 'limit': '20'}),
      );
      final page = (await getWorkoutChanges(req)).toMap();

      expect(page['workouts'], [_fakeWorkout('w-1').toMap()]);
      expect(page['deleted'], [
        {'id': 'w-2', 'deletedAt': '2026-12-01T00:00:00.000Z'},
      ]);
      expect(page['cursor'], const ChangeCursor(xid: '42', id: '0198c1a2-b3c4-7d5e-8f60-718293a4b5c7').toString());
      expect(page['hasMore'], isTrue);

      // and the app reads it back as it was sent
      final read = WorkoutChangesPage.fromJson(jsonDecode(jsonEncode(page)) as Map);
      expect(read.workouts.single.id, 'w-1');
      expect(read.deleted.single, (id: 'w-2', deletedAt: DateTime.utc(2026, 12, 1)));
      expect(read.cursor, page['cursor']);
      expect(read.hasMore, isTrue);
    });

    test('a cursor that is not one is the caller\'s mistake', () async {
      final req = wire(bareRequest(method: Method.get, path: '/workouts/changes', query: {'since': 'nonsense'}));
      await expectLater(getWorkoutChanges(req), throwsA(isA<BadRequest>()));
    });
  });

  group('getTargetUserWorkoutsFor', () {
    test('omits cursor when there is no next page', () async {
      stubGetWorkouts(Page(items: [_fakeWorkout('w-1')], hasMore: false));

      final result = await getTargetUserWorkoutsFor(getReq(), _targetUserId);

      expect(result.toMap()['workouts'], hasLength(1));
      expect(result.toMap().containsKey('cursor'), isFalse);
    });

    test('emits the last workout id as cursor when there is a next page', () async {
      stubGetWorkouts(Page(items: [_fakeWorkout('w-1'), _fakeWorkout('w-2')], hasMore: true));

      final result = await getTargetUserWorkoutsFor(getReq(), _targetUserId);

      expect(result.toMap()['cursor'], 'w-2');
    });

    test('clamps limit to the max and passes the cursor through', () async {
      stubGetWorkouts(const Page(items: [], hasMore: false));

      await getTargetUserWorkoutsFor(getReq(query: {'limit': '999', 'cursor': 'w-9'}), _targetUserId);

      verify(
        workouts.getWorkouts(
          locale: anyNamed('locale'),
          userId: argThat(equals(_meId), named: 'userId'),
          targetUserId: argThat(equals(_targetUserId), named: 'targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: argThat(equals('w-9'), named: 'cursor'),
          limit: argThat(equals(100), named: 'limit'),
        ),
      ).called(1);
    });

    test('defaults to a limit of 30 with no cursor when unspecified', () async {
      stubGetWorkouts(const Page(items: [], hasMore: false));

      await getTargetUserWorkoutsFor(getReq(), _targetUserId);

      verify(
        workouts.getWorkouts(
          locale: anyNamed('locale'),
          userId: argThat(equals(_meId), named: 'userId'),
          targetUserId: argThat(equals(_targetUserId), named: 'targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: argThat(isNull, named: 'cursor'),
          limit: argThat(equals(30), named: 'limit'),
        ),
      ).called(1);
    });

    test('propagates Forbidden from the service', () async {
      when(
        workouts.getWorkouts(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          targetUserId: anyNamed('targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenThrow(const Forbidden(reason: 'nope'));

      await expectLater(
        getTargetUserWorkoutsFor(getReq(), _targetUserId),
        throwsA(isA<Forbidden>()),
      );
    });
  });

  group('patchWorkoutById', () {
    void stubPatch() {
      when(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          name: anyNamed('name'),
          start: anyNamed('start'),
          end: anyNamed('end'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenAnswer((_) async => _fakeWorkout('w-1'));
    }

    Request patchReq(Map<String, dynamic> body) =>
        wire(jsonRequest(method: Method.patch, path: '/workouts/w-1', body: body));

    test('passes the provided fields through to the service', () async {
      stubPatch();
      const startIso = '2026-07-20T18:00:00Z';
      const endIso = '2026-07-20T19:05:00Z';

      final out = await patchWorkoutById(
        patchReq({'name': 'Evening push', 'start': startIso, 'end': endIso}),
        'w-1',
      );

      expect(out.id, 'w-1');
      verify(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: argThat(equals(_meId), named: 'userId'),
          workoutId: argThat(equals('w-1'), named: 'workoutId'),
          name: argThat(equals('Evening push'), named: 'name'),
          start: argThat(equals(DateTime.parse(startIso)), named: 'start'),
          end: argThat(equals(DateTime.parse(endIso)), named: 'end'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).called(1);
    });

    test('omitted fields arrive as null (left unchanged)', () async {
      stubPatch();

      await patchWorkoutById(patchReq({'start': '2026-07-20T18:00:00Z'}), 'w-1');

      verify(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: argThat(equals(_meId), named: 'userId'),
          workoutId: argThat(equals('w-1'), named: 'workoutId'),
          name: argThat(isNull, named: 'name'),
          start: argThat(equals(DateTime.parse('2026-07-20T18:00:00Z')), named: 'start'),
          end: argThat(isNull, named: 'end'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).called(1);
    });

    test('the note reaches the service, a null one as a clear', () async {
      when(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          note: anyNamed('note'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenAnswer((_) async => _fakeWorkout('w-1'));

      await patchWorkoutById(patchReq({'note': ' felt strong '}), 'w-1');
      await patchWorkoutById(patchReq({'note': null}), 'w-1');

      verify(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          note: argThat(equals((value: 'felt strong')), named: 'note'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).called(1);
      verify(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          note: argThat(equals((value: null)), named: 'note'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).called(1);
    });

    test('the pauses reach the service', () async {
      when(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          pauses: anyNamed('pauses'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenAnswer((_) async => _fakeWorkout('w-1'));

      await patchWorkoutById(
        patchReq({
          'pauses': [
            {'start': '2026-10-03T18:10:00Z', 'end': '2026-10-03T18:20:00Z'},
          ],
        }),
        'w-1',
      );

      final pauses =
          verify(
                workouts.patchWorkout(
                  locale: anyNamed('locale'),
                  userId: anyNamed('userId'),
                  workoutId: anyNamed('workoutId'),
                  pauses: captureAnyNamed('pauses'),
                  imageUrl: anyNamed('imageUrl'),
                ),
              ).captured.single
              as List<WorkoutPause>;
      expect(pauses.single.end, DateTime.utc(2026, 10, 3, 18, 20));
    });

    test('rejects an empty body (no fields to change)', () async {
      await expectLater(patchWorkoutById(patchReq({}), 'w-1'), throwsA(isA<BadRequest>()));
      verifyNever(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          name: anyNamed('name'),
          start: anyNamed('start'),
          end: anyNamed('end'),
          imageUrl: anyNamed('imageUrl'),
        ),
      );
    });

    test('rejects end before start', () async {
      await expectLater(
        patchWorkoutById(
          patchReq({'start': '2026-07-20T19:00:00Z', 'end': '2026-07-20T18:00:00Z'}),
          'w-1',
        ),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects a blank name', () async {
      await expectLater(patchWorkoutById(patchReq({'name': ''}), 'w-1'), throwsA(isA<BadRequest>()));
    });

    test('propagates NotFound for a workout the user does not own', () async {
      when(
        workouts.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          name: anyNamed('name'),
          start: anyNamed('start'),
          end: anyNamed('end'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenThrow(const NotFound(type: 'Workout', id: 'w-1'));

      await expectLater(
        patchWorkoutById(patchReq({'name': 'x'}), 'w-1'),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('createWorkout', () {
    Request createReq(Map<String, dynamic> body) => wire(jsonRequest(path: '/workouts', body: body));

    void stubCreate((Workout, bool) result) {
      when(
        workouts.createWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          body: anyNamed('body'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenAnswer((_) async => result);
    }

    test('a genuinely new workout comes back wrapped in Created (201)', () async {
      stubCreate((_fakeWorkout('w-1'), true));

      final result = await createWorkout(createReq({'name': 'Push', 'start': '2026-07-20T18:00:00Z'}));

      expect(result, isA<Created<Workout>>());
      expect((result as Created<Workout>).value.id, 'w-1');
    });

    test('a retry that resolved to an existing workout comes back bare (200)', () async {
      final id = uuidV7();
      stubCreate((_fakeWorkout('w-1'), false));

      final result = await createWorkout(
        createReq({'id': id, 'name': 'Push', 'start': '2026-07-20T18:00:00Z'}),
      );

      expect(result, isNot(isA<Created>()));
      expect((result as Workout).id, 'w-1');
    });

    test('propagates Forbidden id_taken when the client id belongs to another account', () async {
      final id = uuidV7();
      when(
        workouts.createWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          body: anyNamed('body'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenThrow(const Forbidden(code: 'id_taken', reason: 'this id belongs to another account'));

      await expectLater(
        createWorkout(createReq({'id': id, 'name': 'Push', 'start': '2026-07-20T18:00:00Z'})),
        throwsA(
          isA<Forbidden>().having((e) => e.statusCode, 'statusCode', 403).having((e) => e.code, 'code', 'id_taken'),
        ),
      );
    });

    // Unlike ExerciseCreateIn/TemplateCreateIn, WorkoutRequest.id is a lazy
    // getter the route never touches — only the real _Workouts.createWorkout
    // evaluates it (via toParams(), building the SQL params). With the service
    // mocked out here, a malformed id sails through the route unvalidated;
    // the "id must be a UUIDv7" 400 is exercised for real in
    // db/workouts_db_test.dart, against the live implementation.
  });

  group('importWorkouts', () {
    const csv =
        'Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds\n'
        '2023-01-15 17:35:12,Push Day,1h,Bench Press (Barbell),1,80,5,0,0\n';

    const report = WorkoutImportReport(
      source: 'strong',
      workoutsFound: 1,
      workoutsCreated: 1,
      workoutsEnriched: 0,
      setsCreated: 1,
      setsEnriched: 0,
      restTimersSet: 0,
      setsSkipped: 0,
      exercisesMatched: 1,
      exercisesCreated: [],
      exercisesSkipped: [],
      rowsSkipped: 0,
      workoutsDropped: 0,
      setsDropped: 0,
    );

    final imports = MockImportStorage();
    Request importReq({String body = csv, Map<String, String> query = const {'source': 'strong'}}) =>
        wire(textRequest(path: '/workouts/imports', body: body, query: query))..importStorage = imports;

    test('parses the CSV and hands the batch to the service under the caller id', () async {
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);

      final result = await importWorkouts(importReq());

      expect(result.toMap()['workoutsCreated'], 1);
      final captured = verify(
        workouts.importWorkouts(
          userId: _meId,
          batch: captureAnyNamed('batch'),
          createCustom: captureAnyNamed('createCustom'),
        ),
      ).captured;
      final batch = captured.first as WorkoutImport;
      expect(batch.source, 'strong');
      expect(batch.workouts.single.name, 'Push Day');
      // a raw CSV body carries no consent decision: create all
      expect(captured.last, isNull);
    });

    test('a JSON envelope carries the consent decision alongside the CSV', () async {
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);

      final req = wire(
        jsonRequest(
          path: '/workouts/imports',
          query: const {'source': 'strong'},
          body: {
            'csv': csv,
            'createCustom': ['Free motion Row'],
          },
        ),
      );
      await importWorkouts(req);

      final captured = verify(
        workouts.importWorkouts(
          userId: _meId,
          batch: captureAnyNamed('batch'),
          createCustom: captureAnyNamed('createCustom'),
        ),
      ).captured;
      expect((captured.first as WorkoutImport).workouts.single.name, 'Push Day');
      expect(captured.last, ['Free motion Row']);
    });

    test('rejects an envelope whose createCustom is not a list of strings', () async {
      final req = wire(
        jsonRequest(
          path: '/workouts/imports',
          query: const {'source': 'strong'},
          body: {'csv': csv, 'createCustom': 'Free motion Row'},
        ),
      );
      await expectLater(importWorkouts(req), throwsA(isA<BadRequest>()));
    });

    test('dryRun=true previews instead of importing', () async {
      const preview = WorkoutImportPreview(
        source: 'strong',
        workoutsFound: 1,
        workoutsAlreadyImported: 0,
        workoutsEnriched: 0,
        setsEnriched: 0,
        restTimersSet: 0,
        setsFound: 1,
        exercisesMatched: 1,
        exercisesUnmatched: [],
        rowsSkipped: 0,
        workoutsDropped: 0,
        setsDropped: 0,
      );
      when(
        workouts.previewImport(userId: anyNamed('userId'), batch: anyNamed('batch')),
      ).thenAnswer((_) async => preview);

      final result = await importWorkouts(importReq(query: {'source': 'strong', 'dryRun': 'true'}));

      expect(result.toMap()['workoutsFound'], 1);
      verify(workouts.previewImport(userId: _meId, batch: anyNamed('batch')));
      verifyNever(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      );
    });

    test('a large import triggers the monitoring alert without ever failing the request', () async {
      // 600 workouts created crosses the alert threshold; the test request
      // carries no AWS context, so the publish attempt itself throws — the
      // handler must swallow that and still return the report
      const large = WorkoutImportReport(
        source: 'strong',
        workoutsFound: 600,
        workoutsCreated: 600,
        workoutsEnriched: 0,
        setsCreated: 600,
        setsEnriched: 0,
        restTimersSet: 0,
        setsSkipped: 0,
        exercisesMatched: 1,
        exercisesCreated: [],
        exercisesSkipped: [],
        rowsSkipped: 0,
        workoutsDropped: 0,
        setsDropped: 0,
      );
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => large);

      final result = await importWorkouts(importReq());
      expect(result.toMap()['workoutsCreated'], 600);
    });

    test('rejects a malformed dryRun', () async {
      await expectLater(
        importWorkouts(importReq(query: {'source': 'strong', 'dryRun': 'yes'})),
        throwsA(isA<BadRequest>()),
      );
    });

    test('rejects a missing source', () async {
      await expectLater(importWorkouts(importReq(query: {})), throwsA(isA<BadRequest>()));
    });

    test('rejects an unsupported source, naming the three it reads', () async {
      await expectLater(
        importWorkouts(importReq(query: {'source': 'fitnotes'})),
        throwsA(
          isA<BadRequest>().having(
            (e) => e.reason,
            'reason',
            'unsupported source: fitnotes (supported: strong, hevy, heart)',
          ),
        ),
      );
    });

    test('parses a Heart export when source says so, reading the file\'s own instants and units', () async {
      // a row as the app's ExportSnapshot.toCsv writes it: a UUID workout id,
      // ISO instants in UTC, the unit on the row
      const heart =
          'workout_id,start,end,exercise_id,exercise_name,set_index,weight,unit,reps,duration,distance,notes\n'
          '019ca8d7-2d00-7b4a-8c5d-6e7f80910a01,2026-03-01T10:00:00.000Z,2026-03-01T11:00:00.000Z,'
          '019a4394-8c00-7a1e-8b2c-3d4e5f601001,Bench Press (Barbell),1,60,kg,8,,,\n';
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);

      // the offset and unit a client sends for the other sources are ignored
      await importWorkouts(
        importReq(body: heart, query: {'source': 'heart', 'tzOffset': '-04:00', 'unit': 'imperial'}),
      );

      final batch =
          verify(
                workouts.importWorkouts(userId: _meId, batch: captureAnyNamed('batch'), createCustom: null),
              ).captured.single
              as WorkoutImport;
      expect(batch.source, 'heart');
      final workout = batch.workouts.single;
      expect(workout.importId, 'heart:019ca8d7-2d00-7b4a-8c5d-6e7f80910a01');
      expect(workout.start, DateTime.utc(2026, 3, 1, 10));
      expect(workout.exercises.single.sets.single.weight, 60);
    });

    test('parses a Hevy export when source says so', () async {
      // a row from a real Hevy app export (test/fixtures/hevy/app-en.csv)
      const hevy =
          '"title","start_time","end_time","description","exercise_title","superset_id","exercise_notes","set_index","set_type","weight_lbs","reps","distance_km","duration_seconds","rpe"\r\n'
          '"P millis","3 Oct 2026, 05:30","3 Oct 2026, 06:00","","Bench Press (Barbell)",,"",0,"normal",110.23,5,,,';
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);

      await importWorkouts(importReq(body: hevy, query: {'source': 'hevy'}));

      final batch =
          verify(
                workouts.importWorkouts(userId: _meId, batch: captureAnyNamed('batch'), createCustom: null),
              ).captured.single
              as WorkoutImport;
      expect(batch.source, 'hevy');
      expect(batch.workouts.single.name, 'P millis');
    });

    // Hevy's layout with the dates in a shape hevy.com writes in none of its
    // languages (en-GB's numeric medium date): a file a person could import,
    // which the parser can't
    const hevyUnreadable =
        '"title","start_time","end_time","description","exercise_title","superset_id","exercise_notes","set_index","set_type","weight_lbs","reps","distance_km","duration_seconds","rpe"\n'
        '"Morning Lift","22/09/2026, 17:00","22/09/2026, 17:45","","Overhead Press (Barbell)",,"",0,"normal",93.7,8,,,\n';

    test('keeps a Hevy file whose dates it cannot read and answers 202 with a parked note', () async {
      when(
        imports.keep(
          userId: anyNamed('userId'),
          source: anyNamed('source'),
          bytes: anyNamed('bytes'),
          as: anyNamed('as'),
        ),
      ).thenAnswer((_) async => (key: 'imports/parked/abc/hevy-def.csv', already: false));

      final result = await importWorkouts(importReq(body: hevyUnreadable, query: {'source': 'hevy', 'dryRun': 'true'}));

      expect(result, isA<Accepted<WorkoutImportParked>>());
      final body = result.toMap();
      expect(body['status'], 'parked');
      expect(body['source'], 'hevy');
      expect(body['reason'], contains('Hevy app or hevy.com'));
      expect(body['message'], contains('message you'));
      final bytes =
          verify(
                imports.keep(
                  userId: _meId,
                  source: .hevy,
                  bytes: captureAnyNamed('bytes'),
                  as: .parked,
                ),
              ).captured.single
              as List<int>;
      expect(utf8.decode(bytes), hevyUnreadable);
      verifyNever(workouts.previewImport(userId: anyNamed('userId'), batch: anyNamed('batch')));
    });

    test('a body in no known layout is still a 400, for Strong, Hevy and Heart', () async {
      await expectLater(importWorkouts(importReq(body: 'a,b\n1,2\n')), throwsA(isA<BadRequest>()));
      await expectLater(importWorkouts(importReq(query: {'source': 'hevy'})), throwsA(isA<BadRequest>()));
      await expectLater(importWorkouts(importReq(query: {'source': 'heart'})), throwsA(isA<BadRequest>()));
      verifyNever(
        imports.keep(
          userId: anyNamed('userId'),
          source: anyNamed('source'),
          bytes: anyNamed('bytes'),
          as: anyNamed('as'),
        ),
      );
    });

    test('an import that skipped rows is kept as partial on commit, not on a dry run', () async {
      // the real Strong row with a NaN weight the parser skips
      const partial =
          '$csv'
          '2023-01-15 17:35:12,Push Day,1h,Squat (Barbell),2,NaN,5,0,0\n';
      when(
        imports.keep(
          userId: anyNamed('userId'),
          source: anyNamed('source'),
          bytes: anyNamed('bytes'),
          as: anyNamed('as'),
        ),
      ).thenAnswer((_) async => (key: 'imports/partial/abc/strong-def.csv', already: false));
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);
      when(workouts.previewImport(userId: anyNamed('userId'), batch: anyNamed('batch'))).thenAnswer(
        (_) async => const WorkoutImportPreview(
          source: 'strong',
          workoutsFound: 1,
          workoutsAlreadyImported: 0,
          workoutsEnriched: 0,
          setsEnriched: 0,
          restTimersSet: 0,
          setsFound: 1,
          exercisesMatched: 1,
          exercisesUnmatched: [],
          rowsSkipped: 1,
          workoutsDropped: 0,
          setsDropped: 0,
        ),
      );

      await importWorkouts(importReq(body: partial, query: {'source': 'strong', 'dryRun': 'true'}));
      verifyNever(
        imports.keep(
          userId: anyNamed('userId'),
          source: anyNamed('source'),
          bytes: anyNamed('bytes'),
          as: anyNamed('as'),
        ),
      );

      await importWorkouts(importReq(body: partial));
      verify(
        imports.keep(userId: _meId, source: .strong, bytes: anyNamed('bytes'), as: .partial),
      ).called(1);
    });

    test('a partial export that can\'t be kept loses the sample, not the import', () async {
      const partial =
          '$csv'
          '2023-01-15 17:35:12,Push Day,1h,Squat (Barbell),2,NaN,5,0,0\n';
      when(
        imports.keep(
          userId: anyNamed('userId'),
          source: anyNamed('source'),
          bytes: anyNamed('bytes'),
          as: anyNamed('as'),
        ),
      ).thenThrow(Exception('the bucket is down'));
      when(
        workouts.importWorkouts(
          userId: anyNamed('userId'),
          batch: anyNamed('batch'),
          createCustom: anyNamed('createCustom'),
        ),
      ).thenAnswer((_) async => report);

      expect(await importWorkouts(importReq(body: partial)), isA<WorkoutImportReport>());
      verify(imports.keep(userId: _meId, source: .strong, bytes: anyNamed('bytes'), as: .partial)).called(1);
    });

    test('rejects an empty body, which is nothing to keep', () async {
      await expectLater(importWorkouts(importReq(body: ' \n')), throwsA(isA<BadRequest>()));
    });

    test('rejects a malformed tzOffset', () async {
      await expectLater(
        importWorkouts(importReq(query: {'source': 'strong', 'tzOffset': 'PST'})),
        throwsA(isA<BadRequest>()),
      );
    });
  });

  group('through the real app', () {
    late AppHarness app;

    setUp(() async => app = await AppHarness.start());
    tearDown(() => app.stop());

    const workout = '01900000-0000-7000-8000-000000000001';

    test('lists someone else\'s workouts as the caller can read them', () async {
      when(
        app.db.getWorkouts(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          targetUserId: anyNamed('targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenAnswer((_) async => Page(items: [_fakeWorkout(workout)], hasMore: false));

      final res = await app.send('GET', '/accounts/$_targetUserId/workouts');

      expect(res.status, 200);
      expect(((jsonDecode(res.body) as Map)['workouts'] as List).single, containsPair('id', workout));
      verify(
        app.db.getWorkouts(
          locale: anyNamed('locale'),
          userId: _meId,
          targetUserId: _targetUserId,
          imageUrl: anyNamed('imageUrl'),
          cursor: null,
          limit: 30,
        ),
      ).called(1);
    });

    test('reads one of someone else\'s workouts as the caller', () async {
      when(
        app.db.getTargetWorkout(
          locale: anyNamed('locale'),
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: anyNamed('workoutId'),
          imageUrl: anyNamed('imageUrl'),
        ),
      ).thenAnswer((_) async => _fakeWorkout(workout));

      final res = await app.send('GET', '/accounts/$_targetUserId/workouts/$workout');

      expect(res.status, 200);
      verify(
        app.db.getTargetWorkout(
          locale: anyNamed('locale'),
          requesterId: _meId,
          targetUserId: _targetUserId,
          workoutId: workout,
          imageUrl: anyNamed('imageUrl'),
        ),
      ).called(1);
    });

    test('a patch goes to the workout in the path', () async {
      when(
        app.db.patchWorkout(
          locale: anyNamed('locale'),
          userId: anyNamed('userId'),
          workoutId: anyNamed('workoutId'),
          imageUrl: anyNamed('imageUrl'),
          name: anyNamed('name'),
          start: anyNamed('start'),
          end: anyNamed('end'),
          calories: anyNamed('calories'),
          note: anyNamed('note'),
          pauses: anyNamed('pauses'),
        ),
      ).thenAnswer((_) async => _fakeWorkout(workout));

      final res = await app.send('PATCH', '/workouts/$workout', body: {'name': 'Pull'});

      expect(res.status, 200);
      verify(
        app.db.patchWorkout(
          locale: anyNamed('locale'),
          userId: _meId,
          workoutId: workout,
          imageUrl: anyNamed('imageUrl'),
          name: 'Pull',
          start: anyNamed('start'),
          end: anyNamed('end'),
          calories: anyNamed('calories'),
          note: anyNamed('note'),
          pauses: anyNamed('pauses'),
        ),
      ).called(1);
    });

    test('deleting a workout deletes its images first, then the workout, 204', () async {
      when(
        app.db.getWorkoutImageKeys(userId: anyNamed('userId'), workoutId: anyNamed('workoutId')),
      ).thenAnswer((_) async => ['a.jpg', 'b.jpg']);
      when(app.storage.deleteObject(key: anyNamed('key'))).thenAnswer((_) async {});
      when(app.db.deleteWorkout(userId: anyNamed('userId'), workoutId: anyNamed('workoutId'))).thenAnswer((_) async {});

      final res = await app.send('DELETE', '/workouts/$workout');

      expect(res.status, 204);
      verifyInOrder([
        app.db.getWorkoutImageKeys(userId: _meId, workoutId: workout),
        app.storage.deleteObject(key: 'a.jpg'),
        app.storage.deleteObject(key: 'b.jpg'),
        app.db.deleteWorkout(userId: _meId, workoutId: workout),
      ]);
    });
  });
}
