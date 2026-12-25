import 'dart:convert';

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
}
