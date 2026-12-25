import 'dart:convert';

import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';

const _id = '019def00-0000-7000-8000-000000000040';
const _exercise = '019def00-0000-7000-8000-000000000041';

Map<String, dynamic> _body([Map<String, dynamic> more = const {}]) {
  return {
    'day': '2026-12-31',
    'template': {
      'id': '019def00-0000-7000-8000-000000000042',
      'order': 0,
      'name': 'Push',
      'fromTheFuture': true,
      'exercises': [
        {
          'exercise': {'id': _exercise, 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'},
          'sets': [
            {'weight': 60, 'reps': 5},
          ],
        },
      ],
    },
    'updatedAt': '2026-12-24T18:00:00.000Z',
    ...more,
  };
}

void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  void stands(PlannedDay? Function(PlannedDay sent) plan, {bool created = false}) {
    when(
      app.db.saveDayPlan(userId: anyNamed('userId'), plan: anyNamed('plan')),
    ).thenAnswer((i) async => (plan(i.namedArguments[#plan] as PlannedDay), created));
  }

  test('a new plan is 201 and comes back as it was written, a replay of it 200', () async {
    stands((sent) => sent, created: true);
    final created = await app.send('PUT', '/day-plans/$_id', body: _body());
    expect(created.status, 201);
    expect(jsonDecode(created.body), {'id': _id, ..._body()});

    stands((sent) => sent);
    expect((await app.send('PUT', '/day-plans/$_id', body: _body())).status, 200);
  });

  test('a plan removed since is 409 plan_removed', () async {
    stands((_) => null);
    final res = await app.send('PUT', '/day-plans/$_id', body: _body());
    expect(res.status, 409);
    expect(jsonDecode(res.body), containsPair('code', 'plan_removed'));
  });

  test('a workout without an order is stored with one, as devices need it to read it', () async {
    stands((sent) => sent);
    final res = await app.send(
      'PUT',
      '/day-plans/$_id',
      body: _body({
        'template': {'id': _id, 'name': r'a \u0000 typed out', 'exercises': <Object>[]},
      }),
    );
    final plan = PlannedDay.fromJson(jsonDecode(res.body) as Map);
    expect((plan.template.order, plan.template.name), (0, r'a \u0000 typed out'));
  });

  test('what is not a plan is a 400', () async {
    stands((sent) => sent);
    for (final (body, why) in [
      (_body({'day': '2026-02-30'}), 'no such day'),
      (_body({'day': '0000-01-01'}), 'nor such a year'),
      (
        _body({
          'template': {'name': 'Push\u0000'},
        }),
        'a NUL',
      ),
      (
        _body({
          'template': {'name': 'Push\ud800'},
        }),
        'half a character',
      ),
      (_body({'day': '2026-12-31T10:00:00Z'}), 'a day has no time'),
      (_body({'day': null}), 'no day'),
      (_body({'template': null}), 'no workout'),
      (_body({'updatedAt': null}), 'no time of change'),
      (
        _body({
          'template': {
            'exercises': [
              {
                'exercise': 'bench',
                'sets': [<String, Object>{}],
              },
            ],
          },
        }),
        'an exercise nobody can find',
      ),
      (
        _body({
          'template': {'heartRate': 120},
        }),
        'a health reading',
      ),
    ]) {
      expect((await app.send('PUT', '/day-plans/$_id', body: body)).status, 400, reason: why);
    }
    expect((await app.send('PUT', '/day-plans/nope', body: _body())).status, 400);
    final large = await app.send(
      'PUT',
      '/day-plans/$_id',
      body: _body({
        'template': {'filler': 'x' * (256 * 1024)},
      }),
    );
    expect(jsonDecode(large.body), containsPair('code', 'plan_too_large'));
    verifyNever(app.db.saveDayPlan(userId: anyNamed('userId'), plan: anyNamed('plan')));
  });

  test('a removal carries when the device made it', () async {
    when(
      app.db.removeDayPlan(userId: anyNamed('userId'), planId: anyNamed('planId'), at: anyNamed('at')),
    ).thenAnswer((_) async => null);

    expect((await app.send('DELETE', '/day-plans/$_id?at=2026-12-24T18:00:00Z')).status, 204);
    expect((await app.send('DELETE', '/day-plans/$_id')).status, 204);
    expect((await app.send('DELETE', '/day-plans/$_id?at=earlier')).status, 400);
    verifyInOrder([
      app.db.removeDayPlan(userId: anyNamed('userId'), planId: _id, at: DateTime.utc(2026, 12, 24, 18)),
      app.db.removeDayPlan(userId: anyNamed('userId'), planId: _id),
    ]);
  });

  test('a removal made before the last change answers the plan that stands', () async {
    final plan = PlannedDay.fromJson({'id': _id, ..._body()});
    when(
      app.db.removeDayPlan(userId: anyNamed('userId'), planId: anyNamed('planId'), at: anyNamed('at')),
    ).thenAnswer((_) async => plan);
    final res = await app.send('DELETE', '/day-plans/$_id?at=2026-12-24T17:00:00Z');
    expect(res.status, 200);
    expect(jsonDecode(res.body), plan.toMap());
  });

  test('a page answers what changed and what went', () async {
    when(
      app.db.getDayPlans(userId: anyNamed('userId'), since: anyNamed('since'), limit: anyNamed('limit')),
    ).thenAnswer(
      (_) async => PlannedDayChanges(
        plans: const [],
        deleted: [(id: _id, deletedAt: DateTime.utc(2026, 12, 24))],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final res = await app.send('GET', '/day-plans?limit=10');
    expect(res.status, 200);
    expect(jsonDecode(res.body), {
      'plans': <Object>[],
      'deleted': [
        {'id': _id, 'deletedAt': '2026-12-24T00:00:00.000Z'},
      ],
      'cursor': 'c',
      'hasMore': false,
    });
    expect((await app.send('GET', '/day-plans?since=nonsense')).status, 400);
  });

  group('a coach\'s plans', () {
    const custom = '019def00-0000-7000-8000-000000000050';
    const theirs = '019def00-0000-7000-8000-000000000051';
    const gone = '019def00-0000-7000-8000-000000000052';

    String days(int ahead) => PlannedDay.dateOf(DateTime.now().toUtc().add(Duration(days: ahead)));

    Map<String, dynamic> planned(String id, {String? exercise, String? day}) {
      return {
        'id': id,
        ..._body({'day': day ?? days(2)}),
        if (exercise != null)
          'template': {
            'order': 0,
            'name': 'Push',
            'folder': {'id': custom, 'name': 'Difficult clients'},
            'programId': custom,
            'exercises': [
              {
                'exercise': {'id': exercise, 'name': 'Mine', 'category': 'Barbell', 'target': 'Chest', 'own': 1},
                'sets': <Object>[],
              },
            ],
          },
      };
    }

    void coaching({bool allowed = true}) {
      when(
        app.db.canLogFor(coachId: anyNamed('coachId'), studentId: anyNamed('studentId')),
      ).thenAnswer((_) async => allowed);
      when(
        app.db.matchExercisesForStudent(
          ids: anyNamed('ids'),
          coachId: anyNamed('coachId'),
          studentId: anyNamed('studentId'),
        ),
      ).thenAnswer((_) async => {_exercise: _exercise, custom: theirs});
      when(
        app.db.screenCoachDayPlans(
          coachId: anyNamed('coachId'),
          userId: anyNamed('userId'),
          planIds: anyNamed('planIds'),
          exerciseIds: anyNamed('exerciseIds'),
        ),
      ).thenAnswer((_) async => (refused: <String, String>{gone: 'plan_removed'}, exercises: {_exercise, custom}));
      when(app.db.exercisesInBrief(userId: anyNamed('userId'), ids: anyNamed('ids'))).thenAnswer(
        (_) async => {
          theirs: {'id': theirs, 'name': 'Carry', 'category': 'Weighted Distance', 'target': 'Core'},
        },
      );
      when(app.config.eventsQueueUrl).thenReturn('queue');
      when(
        app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')),
      ).thenAnswer((_) async {});
    }

    void saves({bool changes = true}) {
      when(
        app.db.saveCoachDayPlans(coachId: anyNamed('coachId'), userId: anyNamed('userId'), plans: anyNamed('plans')),
      ).thenAnswer((i) async {
        final plans = i.namedArguments[#plans] as List<PlannedDay>;
        return (
          saved: PlannedDaysSaved(plans: plans),
          changed: changes ? {for (final plan in plans) plan.id} : <String>{},
          connectionId: 'c1',
        );
      });
    }

    Future<({int status, String body, Map<String, String> headers})> put(List<Map<String, dynamic>> plans) {
      return app.send('PUT', '/accounts/client/day-plans', body: {'plans': plans});
    }

    test('several are one push, a retry of them none', () async {
      coaching();
      saves();
      final res = await put([planned(_id), planned(custom)]);
      expect(res.status, 200);
      expect((jsonDecode(res.body) as Map)['plans'], hasLength(2));
      final sent = verify(app.events.publish(queueUrl: 'queue', message: captureAnyNamed('message'))).captured;
      expect(sent, [
        allOf(
          containsPair('topic', 'coaching.plans_received'),
          containsPair('userId', 'client'),
          containsPair('connectionId', 'c1'),
        ),
      ]);

      saves(changes: false);
      expect((await put([planned(_id)])).status, 200);
      verifyNever(app.events.publish(queueUrl: anyNamed('queueUrl'), message: anyNamed('message')));
    });

    test(
      'an exercise of the coach\'s own reaches the client as theirs, and one nobody can pass on is refused',
      () async {
        coaching();
        saves();
        final res = await put([
          planned(_id, exercise: custom),
          planned(custom, exercise: '019def00-0000-7000-8000-000000000099'),
        ]);
        final body = jsonDecode(res.body) as Map;
        expect(body['refused'], [
          {'id': custom, 'reason': 'unknown_exercise'},
        ]);
        final exercises = ((body['plans'] as List).single as Map)['template'] as Map;
        expect(
          exercises.keys,
          unorderedEquals(['order', 'name', 'exercises']),
          reason: 'the coach\'s filing is theirs',
        );
        expect(((exercises['exercises'] as List).single as Map)['exercise'], {
          'id': theirs,
          'name': 'Carry',
          'category': 'Weighted Distance',
          'target': 'Core',
        }, reason: 'what the client\'s own is, not what the coach\'s said');
      },
    );

    test('one that can\'t be taken is refused alone, and nothing is copied for it', () async {
      coaching();
      saves();
      final res = await put([planned(_id), planned(custom, day: days(-3)), planned(gone, exercise: custom)]);
      final body = jsonDecode(res.body) as Map;
      expect([for (final plan in body['plans'] as List) (plan as Map)['id']], [_id]);
      expect(body['refused'], [
        {'id': custom, 'reason': 'invalid_day'},
        {'id': gone, 'reason': 'plan_removed'},
      ]);
      verify(
        app.db.matchExercisesForStudent(ids: [_exercise], coachId: anyNamed('coachId'), studentId: 'client'),
      ).called(1);
    });

    test('a client with no room for another exercise still gets the plans that bring none', () async {
      coaching();
      saves();
      when(
        app.db.matchExercisesForStudent(
          ids: argThat(contains(custom), named: 'ids'),
          coachId: anyNamed('coachId'),
          studentId: anyNamed('studentId'),
        ),
      ).thenThrow(const BadRequest(code: 'exercise_limit', reason: 'full'));
      final res = await put([planned(_id), planned(gone.replaceFirst('52', '53'), exercise: custom)]);
      final body = jsonDecode(res.body) as Map;
      expect(body['plans'], hasLength(1));
      expect(((body['refused'] as List).single as Map)['reason'], 'exercise_limit');
    });

    test('what cannot be planned is a 400, and for someone else\'s client a 403', () async {
      coaching();
      saves();
      for (final (plans, why) in [
        (<Map<String, dynamic>>[], 'nothing'),
        ([planned(_id), planned(_id)], 'one plan twice'),
        ([planned('nope')], 'no id'),
        (List.generate(51, (_) => planned(uuidV7())), 'too many'),
      ]) {
        expect((await put(plans)).status, 400, reason: why);
      }
      coaching(allowed: false);
      expect((await put([planned(_id)])).status, 403);
      expect((await app.send('DELETE', '/accounts/client/day-plans/$_id')).status, 403);
    });

    test('taking one back, and reading what became of them', () async {
      coaching();
      when(
        app.db.removeCoachDayPlan(
          coachId: anyNamed('coachId'),
          userId: anyNamed('userId'),
          planId: anyNamed('planId'),
          at: anyNamed('at'),
        ),
      ).thenAnswer((_) async => null);
      expect((await app.send('DELETE', '/accounts/client/day-plans/$_id')).status, 204);

      when(
        app.db.getCoachDayPlans(
          coachId: anyNamed('coachId'),
          userId: anyNamed('userId'),
          from: anyNamed('from'),
          to: anyNamed('to'),
          cursor: anyNamed('cursor'),
          limit: anyNamed('limit'),
        ),
      ).thenAnswer((_) async => const ClientPlannedDays(plans: [], cursor: _id));
      final page = await app.send('GET', '/accounts/client/day-plans?from=2026-12-01&to=2026-12-31');
      expect(jsonDecode(page.body), {'plans': <Object>[], 'cursor': _id});
      verify(
        app.db.getCoachDayPlans(
          coachId: anyNamed('coachId'),
          userId: 'client',
          from: DateTime(2026, 12),
          to: DateTime(2026, 12, 31),
          limit: anyNamed('limit'),
        ),
      );
      for (final query in ['from=soon', 'cursor=nope']) {
        expect((await app.send('GET', '/accounts/client/day-plans?$query')).status, 400, reason: query);
      }
    });
  });

  test('hiding a plan and showing it are 204', () async {
    when(
      app.db.hideDayPlan(
        userId: anyNamed('userId'),
        planId: anyNamed('planId'),
        hidden: anyNamed('hidden'),
        at: anyNamed('at'),
      ),
    ).thenAnswer((_) async {});
    expect((await app.send('PUT', '/day-plans/$_id/hidden', body: <String, dynamic>{})).status, 204);
    expect((await app.send('DELETE', '/day-plans/$_id/hidden')).status, 204);
    verifyInOrder([
      app.db.hideDayPlan(userId: anyNamed('userId'), planId: _id, hidden: true),
      app.db.hideDayPlan(userId: anyNamed('userId'), planId: _id, hidden: false),
    ]);
  });

  test('a plan started says as which workout', () async {
    when(
      app.db.removeDayPlan(
        userId: anyNamed('userId'),
        planId: anyNamed('planId'),
        at: anyNamed('at'),
        workoutId: anyNamed('workoutId'),
      ),
    ).thenAnswer((_) async => null);
    expect((await app.send('DELETE', '/day-plans/$_id?workoutId=$_exercise')).status, 204);
    verify(app.db.removeDayPlan(userId: anyNamed('userId'), planId: _id, workoutId: _exercise)).called(1);
    expect((await app.send('DELETE', '/day-plans/$_id?workoutId=nope')).status, 400);
  });
}
