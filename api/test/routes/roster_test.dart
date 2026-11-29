import 'dart:convert';

import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';

void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  const one = '01900000-0000-7000-8000-000000000001';
  const two = '01900000-0000-7000-8000-000000000002';

  test('one client who can\'t be worked out leaves the rest of the roster, through the real app', () async {
    when(app.db.getDirtySummaries(coachId: anyNamed('coachId'))).thenAnswer(
      (_) async => [
        (connectionId: one, coachId: 'u1', studentId: 's1', generation: 1, program: null),
        (connectionId: two, coachId: 'u1', studentId: 's2', generation: 1, program: null),
      ],
    );
    when(
      app.db.refreshSummary(
        connectionId: one,
        coachId: anyNamed('coachId'),
        studentId: anyNamed('studentId'),
        generation: anyNamed('generation'),
        programId: anyNamed('programId'),
        programName: anyNamed('programName'),
        programWeek: anyNamed('programWeek'),
        programWeeks: anyNamed('programWeeks'),
        ending: anyNamed('ending'),
      ),
    ).thenThrow(StateError('a bad row'));
    when(
      app.db.refreshSummary(
        connectionId: two,
        coachId: anyNamed('coachId'),
        studentId: anyNamed('studentId'),
        generation: anyNamed('generation'),
        programId: anyNamed('programId'),
        programName: anyNamed('programName'),
        programWeek: anyNamed('programWeek'),
        programWeeks: anyNamed('programWeeks'),
        ending: anyNamed('ending'),
      ),
    ).thenAnswer((_) async {});
    when(
      app.db.getRoster(
        coachId: anyNamed('coachId'),
        reason: anyNamed('reason'),
        former: anyNamed('former'),
        cursor: anyNamed('cursor'),
        limit: anyNamed('limit'),
      ),
    ).thenAnswer(
      (_) async => Page(
        items: [ClientSummary(connectionId: two, studentId: 's2', status: 'active')],
        hasMore: false,
      ),
    );

    final res = await app.send('GET', '/coach/clients');
    expect(res.status, 200);
    expect(((jsonDecode(res.body) as Map)['clients'] as List), hasLength(1));
    verify(
      app.db.refreshSummary(
        connectionId: two,
        coachId: anyNamed('coachId'),
        studentId: anyNamed('studentId'),
        generation: anyNamed('generation'),
        programId: anyNamed('programId'),
        programName: anyNamed('programName'),
        programWeek: anyNamed('programWeek'),
        programWeeks: anyNamed('programWeeks'),
        ending: anyNamed('ending'),
      ),
    ).called(1);
  });

  test('the feed answers through the real app', () async {
    when(app.db.getDirtySummaries(coachId: anyNamed('coachId'))).thenAnswer((_) async => const []);
    when(
      app.db.getCoachFeed(coachId: anyNamed('coachId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
    ).thenAnswer((_) async => const Page(items: [], hasMore: false));
    final res = await app.send('GET', '/coach/feed');
    expect(res.status, 200);
  });

  void stubRoster() {
    when(
      app.db.getRoster(
        coachId: anyNamed('coachId'),
        reason: anyNamed('reason'),
        former: anyNamed('former'),
        cursor: anyNamed('cursor'),
        limit: anyNamed('limit'),
      ),
    ).thenAnswer((_) async => const Page(items: [], hasMore: false));
  }

  test('a later page reads what the first left, so nobody moves between pages', () async {
    stubRoster();
    final res = await app.send('GET', '/coach/clients?cursor=1:$one');
    expect(res.status, 200);
    verifyNever(app.db.getDirtySummaries(coachId: anyNamed('coachId')));
    final cursor =
        verify(
              app.db.getRoster(
                coachId: anyNamed('coachId'),
                reason: anyNamed('reason'),
                former: anyNamed('former'),
                cursor: captureAnyNamed('cursor'),
                limit: anyNamed('limit'),
              ),
            ).captured.single
            as OrderedCursor;
    expect((cursor.order, cursor.id), (1, one));
  });

  test('former clients show nothing a refresh would change', () async {
    stubRoster();
    expect((await app.send('GET', '/coach/clients?former=true')).status, 200);
    verifyNever(app.db.getDirtySummaries(coachId: anyNamed('coachId')));
  });

  for (final query in ['cursor=99999999999:$one', 'cursor=2:$one', 'cursor=1:not-an-id', 'former=1']) {
    test('$query is refused before anything is worked out', () async {
      final res = await app.send('GET', '/coach/clients?$query');
      expect(res.status, 400);
      verifyNever(app.db.getDirtySummaries(coachId: anyNamed('coachId')));
    });
  }

  test('a feed cursor that is none is refused', () async {
    expect((await app.send('GET', '/coach/feed?cursor=nonsense')).status, 400);
    verifyNever(app.db.getDirtySummaries(coachId: anyNamed('coachId')));
  });

  group('marking a client reviewed', () {
    void stubReviewed({required bool found}) {
      when(
        app.db.markReviewed(coachId: anyNamed('coachId'), connectionId: anyNamed('connectionId'), at: anyNamed('at')),
      ).thenAnswer((_) async => found);
    }

    test('answers 204', () async {
      stubReviewed(found: true);
      expect((await app.send('PUT', '/coach/clients/$one/reviewed', body: const {})).status, 204);
    });

    test('is a 404 for someone who isn\'t their client', () async {
      stubReviewed(found: false);
      expect((await app.send('PUT', '/coach/clients/$one/reviewed', body: const {})).status, 404);
    });

    test('is a 404 for an id that can\'t be one, not a database error', () async {
      final res = await app.send('PUT', '/coach/clients/abc/reviewed', body: const {});
      expect(res.status, 404);
      verifyNever(
        app.db.markReviewed(coachId: anyNamed('coachId'), connectionId: anyNamed('connectionId'), at: anyNamed('at')),
      );
    });
  });

  for (final (who, query, reasons, cursor) in [
    ('a client with something to look at', 'cursor=0:$one', ['quiet'], '0:$two'),
    ('a client with nothing to look at', 'cursor=1:$one', <String>[], '1:$two'),
    ('a former client', 'former=true', <String>[], '0:$two'),
  ]) {
    test('the next page starts after $who, in the order the list is in', () async {
      when(
        app.db.getRoster(
          coachId: anyNamed('coachId'),
          reason: anyNamed('reason'),
          former: anyNamed('former'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenAnswer(
        (_) async => Page(
          items: [ClientSummary(connectionId: two, studentId: 's2', status: 'active', reasons: reasons)],
          hasMore: true,
        ),
      );

      final res = await app.send('GET', '/coach/clients?$query');

      expect(res.status, 200);
      expect((jsonDecode(res.body) as Map)['cursor'], cursor);
    });
  }

  group('GET /accounts/:id/record', () {
    Workout workout(String id) {
      return Workout.fromRow({
        'id': id,
        'name': 'Push',
        'started_at': DateTime.utc(2026, 11, 20),
        'completed_at': null,
        'exercises': const [],
        'images': null,
      }, imageUrl: (key) => key);
    }

    void stub({
      Page<Workout> workouts = const Page(items: [], hasMore: false),
      Page<TrainingSkip> skips = const Page(items: [], hasMore: false),
    }) {
      when(
        app.db.getWorkouts(
          userId: anyNamed('userId'),
          targetUserId: anyNamed('targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
          locale: anyNamed('locale'),
        ),
      ).thenAnswer((_) async => workouts);
      when(
        app.db.getCopies(coachId: anyNamed('coachId'), studentId: anyNamed('studentId')),
      ).thenAnswer((_) async => [Program(id: one, name: 'Plan')]);
      when(
        app.db.getTargetSkips(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenAnswer((_) async => skips);
    }

    test('answers each part as its own read does, each list from its start', () async {
      stub(
        workouts: Page(items: [workout('w-2'), workout('w-1')], hasMore: true),
        skips: Page(
          items: [TrainingSkip(id: two, at: DateTime.utc(2026, 11, 21))],
          hasMore: false,
        ),
      );

      final res = await app.send('GET', '/accounts/student-1/record?limit=2');

      expect(res.status, 200);
      final body = jsonDecode(res.body) as Map;
      expect(body.keys, ['workouts', 'programs', 'skips']);
      final separately = [
        for (final part in ['workouts', 'programs', 'skips'])
          jsonDecode((await app.send('GET', '/accounts/student-1/$part?limit=2')).body),
      ];
      expect([body['workouts'], body['programs'], body['skips']], separately);
      expect(((body['workouts'] as Map)['workouts'] as List).map((each) => (each as Map)['id']), ['w-2', 'w-1']);
      expect((body['workouts'] as Map)['cursor'], 'w-1', reason: 'the next page comes from the workouts\' own read');
      expect((body['skips'] as Map).containsKey('cursor'), isFalse);
      expect(((body['programs'] as Map)['programs'] as List).single, containsPair('id', one));

      // once for the record and once for the read beside it
      verify(
        app.db.getWorkouts(
          userId: 'u1',
          targetUserId: 'student-1',
          imageUrl: anyNamed('imageUrl'),
          cursor: null,
          limit: 2,
          locale: anyNamed('locale'),
        ),
      ).called(2);
      verify(app.db.getTargetSkips(requesterId: 'u1', targetUserId: 'student-1', cursor: null, limit: 2)).called(2);
      verify(app.db.getCopies(coachId: 'u1', studentId: 'student-1')).called(2);
    });

    test('a page is thirty of each unless it says, and at most a hundred', () async {
      stub();
      for (final (query, limit) in [('', 30), ('?limit=999', 100)]) {
        expect((await app.send('GET', '/accounts/student-1/record$query')).status, 200);
        verify(
          app.db.getWorkouts(
            userId: anyNamed('userId'),
            targetUserId: anyNamed('targetUserId'),
            imageUrl: anyNamed('imageUrl'),
            cursor: null,
            limit: limit,
            locale: anyNamed('locale'),
          ),
        ).called(1);
        verify(
          app.db.getTargetSkips(requesterId: 'u1', targetUserId: 'student-1', cursor: null, limit: limit),
        ).called(1);
      }
    });

    test('a cursor is refused, since it would be one list\'s alone', () async {
      stub();
      final res = await app.send('GET', '/accounts/student-1/record?cursor=w-9');
      expect((res.status, (jsonDecode(res.body) as Map)['code']), (400, 'no_cursor'));
      verifyZeroInteractions(app.db);
    });

    test('a part the caller may not read refuses the whole', () async {
      stub();
      when(
        app.db.getTargetSkips(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenThrow(const Forbidden(reason: 'You do not have permission to view these skips.'));

      final res = await app.send('GET', '/accounts/student-1/record');

      final body = jsonDecode(res.body) as Map;
      expect((res.status, body['code']), (403, 'forbidden'));
      expect(body['reason'], contains('skips'));
      // the skips read is the one that answers a coach alone, so it goes first
      verifyNever(
        app.db.getWorkouts(
          userId: anyNamed('userId'),
          targetUserId: anyNamed('targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
          locale: anyNamed('locale'),
        ),
      );
      verifyNever(app.db.getCopies(coachId: anyNamed('coachId'), studentId: anyNamed('studentId')));
    });

    test('a later part refused refuses the whole too', () async {
      stub();
      when(
        app.db.getWorkouts(
          userId: anyNamed('userId'),
          targetUserId: anyNamed('targetUserId'),
          imageUrl: anyNamed('imageUrl'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
          locale: anyNamed('locale'),
        ),
      ).thenThrow(const Forbidden(reason: 'no'));

      expect((await app.send('GET', '/accounts/student-1/record')).status, 403);
    });
  });
}
