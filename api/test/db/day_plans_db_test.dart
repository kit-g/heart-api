@Tags(['db'])
library;

import 'package:heart/models/changes.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Integration coverage of the `DayPlanService` query strings (heart-api#546).
/// Tagged `db`.
void main() {
  final h = _Harness();

  setUpAll(h.setupDatabase);
  tearDownAll(h.teardownDatabase);

  final noon = DateTime.utc(2026, 10, 14, 12);

  PlannedDay plan({String? id, int day = 31, String name = 'Push', DateTime? at}) {
    return PlannedDay.raw(
      id: id ?? uuidV7(),
      day: DateTime(2026, 12, day),
      templateId: uuidV7(),
      updatedAt: at ?? noon,
      content: {'name': name, 'exercises': <Object>[], 'fromTheFuture': true},
    );
  }

  /// Waits until the feed can show everything written so far: it holds back what
  /// is newer than the oldest open transaction, and the other suites run theirs
  /// in parallel against the same database.
  Future<void> settled(String userId) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final waiting = await h.exec(
        '''
        SELECT 1 FROM day_plans
        WHERE user_id = @userId AND changed_xid >= pg_snapshot_xmin(pg_current_snapshot())
        ''',
        {'userId': userId},
      );
      if (waiting.isEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<PlannedDayChanges> since(String userId, [String? cursor, int limit = 100]) async {
    await settled(userId);
    return h.db.getDayPlans(
      userId: userId,
      since: cursor == null ? null : ChangeCursor.parse(cursor),
      limit: limit,
    );
  }

  test('stored as written, once, and read back by its owner alone', () async {
    final userId = await h.seedProfile();
    final sent = plan();

    final (stored, isNew) = await h.db.saveDayPlan(userId: userId, plan: sent);
    final (again, againNew) = await h.db.saveDayPlan(userId: userId, plan: sent);

    expect((isNew, againNew), (true, false));
    expect(stored!.toMap(), sent.toMap());
    expect(again!.toMap(), sent.toMap());
    expect((await since(userId)).plans.single.toMap(), sent.toMap());

    final stranger = await h.seedProfile();
    expect((await since(stranger)).plans, isEmpty);
    expect((await since(stranger)).cursor, isNull);
    await expectLater(
      h.db.saveDayPlan(userId: stranger, plan: sent),
      throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
    );
    await h.db.removeDayPlan(userId: stranger, planId: sent.id);
    expect((await since(userId)).plans, hasLength(1));
  });

  test('the later change stands, and the device that lost is sent it again', () async {
    final userId = await h.seedProfile();
    final first = plan();
    await h.db.saveDayPlan(userId: userId, plan: first);
    final later = plan(id: first.id, day: 30, name: 'Pull', at: noon.add(const Duration(hours: 1)));
    expect((await h.db.saveDayPlan(userId: userId, plan: later)).$1!.toMap(), later.toMap());
    final seen = (await since(userId)).cursor;

    final (stands, _) = await h.db.saveDayPlan(userId: userId, plan: first);

    expect(stands!.toMap(), later.toMap());
    expect((await since(userId, seen)).plans.single.toMap(), later.toMap());
  });

  test('a removal reaches every device, one without a cursor too', () async {
    final userId = await h.seedProfile();
    final kept = plan();
    final gone = plan();
    await h.db.saveDayPlan(userId: userId, plan: kept);
    await h.db.saveDayPlan(userId: userId, plan: gone);
    final seen = (await since(userId)).cursor;

    final at = noon.add(const Duration(hours: 1));
    await h.db.removeDayPlan(userId: userId, planId: gone.id, at: at);

    final changes = await since(userId, seen);
    expect(changes.plans, isEmpty);
    expect(changes.deleted, [(id: gone.id, deletedAt: at)]);
    expect((await since(userId, changes.cursor)).deleted, isEmpty);
    final fresh = await since(userId);
    expect([for (final plan in fresh.plans) plan.id], [kept.id]);
    expect(fresh.deleted, [(id: gone.id, deletedAt: at)], reason: 'it may hold the plan and have no cursor');
  });

  test('a removal and a change are settled by which was later', () async {
    final userId = await h.seedProfile();
    final edited = plan(at: noon.add(const Duration(hours: 1)));
    await h.db.saveDayPlan(userId: userId, plan: edited);
    final seen = (await since(userId)).cursor;

    final lost = await h.db.removeDayPlan(userId: userId, planId: edited.id, at: noon);
    expect(lost!.toMap(), edited.toMap());
    expect((await since(userId, seen)).plans.single.id, edited.id, reason: 'edited after the removal: it stands');

    await h.db.removeDayPlan(userId: userId, planId: edited.id, at: noon.add(const Duration(hours: 2)));
    final (stands, _) = await h.db.saveDayPlan(userId: userId, plan: edited);
    expect(stands, isNull, reason: 'removed after the edit: it stays removed');

    final revived = plan(id: edited.id, at: noon.add(const Duration(hours: 3)));
    expect((await h.db.saveDayPlan(userId: userId, plan: revived)).$1!.toMap(), revived.toMap());
    expect((await since(userId)).plans.single.id, edited.id);
  });

  test('a change between two removals stays lost, whichever arrives first', () async {
    final userId = await h.seedProfile();
    final first = plan();
    await h.db.saveDayPlan(userId: userId, plan: first);
    await h.db.removeDayPlan(userId: userId, planId: first.id, at: noon.add(const Duration(hours: 1)));
    await h.db.removeDayPlan(userId: userId, planId: first.id, at: noon.add(const Duration(hours: 3)));

    final between = plan(id: first.id, at: noon.add(const Duration(hours: 2)));
    expect((await h.db.saveDayPlan(userId: userId, plan: between)).$1, isNull);
  });

  test('a removal that arrives before its plan still removes it', () async {
    final userId = await h.seedProfile();
    final late = plan();
    expect(
      await h.db.removeDayPlan(userId: userId, planId: late.id, at: noon.add(const Duration(minutes: 1))),
      isNull,
    );
    expect((await h.db.saveDayPlan(userId: userId, plan: late)).$1, isNull);
    expect((await since(userId)).plans, isEmpty);
  });

  test('at the same time a removal stands over a change, and the first change over the next', () async {
    final userId = await h.seedProfile();
    final first = plan();
    await h.db.saveDayPlan(userId: userId, plan: first);
    final (stands, _) = await h.db.saveDayPlan(
      userId: userId,
      plan: plan(id: first.id, name: 'Pull'),
    );
    expect(stands!.toMap(), first.toMap());
    expect(await h.db.removeDayPlan(userId: userId, planId: first.id, at: noon), isNull);
    expect((await h.db.saveDayPlan(userId: userId, plan: first)).$1, isNull);
  });

  test('a change sent again from a clock running ahead does not undo what came after it', () async {
    final userId = await h.seedProfile();
    final ahead = plan(at: DateTime.now().toUtc().add(const Duration(minutes: 10)));
    await h.db.saveDayPlan(userId: userId, plan: ahead);
    await h.db.removeDayPlan(userId: userId, planId: ahead.id);

    expect((await h.db.saveDayPlan(userId: userId, plan: ahead)).$1, isNull);
    final next = plan(id: ahead.id, at: ahead.updatedAt.add(const Duration(seconds: 1)));
    expect(
      (await h.db.saveDayPlan(userId: userId, plan: next)).$1,
      isNotNull,
      reason: 'a new change is not a replay',
    );
  });

  test('a page stops short of what a response can carry', () async {
    final userId = await h.seedProfile();
    for (var day = 1; day <= 5; day++) {
      await h.db.saveDayPlan(
        userId: userId,
        plan: PlannedDay.raw(
          id: uuidV7(),
          day: DateTime(2026, 12, day),
          updatedAt: noon,
          content: {'filler': 'x' * (1024 * 1024)},
        ),
      );
    }
    final first = await since(userId);
    expect((first.plans.length, first.hasMore), (3, true));
    final rest = await since(userId, first.cursor);
    expect((rest.plans.length, rest.hasMore), (2, false));
  });

  test('the account summary counts the plans that stand', () async {
    final userId = await h.seedProfile();
    final kept = plan();
    final gone = plan();
    await h.db.saveDayPlan(userId: userId, plan: kept);
    await h.db.saveDayPlan(userId: userId, plan: gone);
    await h.db.removeDayPlan(userId: userId, planId: gone.id);
    final summary = await h.db.getAccountSummary(userId);
    expect((summary[.dayPlans].count, summary[.dayPlans].latestId), (1, kept.id));
  });

  test('a clock running ahead is held to the server\'s', () async {
    final userId = await h.seedProfile();
    final ahead = plan(at: DateTime.now().toUtc().add(const Duration(days: 400)));

    final (stored, _) = await h.db.saveDayPlan(userId: userId, plan: ahead);

    expect(stored!.updatedAt.isBefore(DateTime.now().toUtc().add(const Duration(minutes: 5))), isTrue);
    await h.db.removeDayPlan(userId: userId, planId: ahead.id);
    expect((await since(userId)).plans, isEmpty);
  });

  test('two devices\' plans for one day both arrive', () async {
    final userId = await h.seedProfile();
    await h.db.saveDayPlan(userId: userId, plan: plan());
    await h.db.saveDayPlan(userId: userId, plan: plan());
    expect((await since(userId)).plans, hasLength(2));
  });

  test('pages follow one another without a gap or a repeat', () async {
    final userId = await h.seedProfile();
    final sent = [for (var day = 1; day <= 5; day++) plan(day: day)];
    for (final each in sent) {
      await h.db.saveDayPlan(userId: userId, plan: each);
    }
    final read = <String>[];
    String? cursor;
    for (var more = true; more;) {
      final page = await since(userId, cursor, 2);
      read.addAll([for (final plan in page.plans) plan.id]);
      (cursor, more) = (page.cursor, page.hasMore);
    }
    expect(read, [for (final each in sent) each.id]);
  });

  test('a cursor from another cluster is stale', () async {
    final userId = await h.seedProfile();
    await expectLater(
      since(userId, ChangeCursor(xid: '18446744073709551000', id: uuidV7()).toString()),
      throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'stale_cursor')),
    );
  });

  test('past the cap a new plan is refused, and one already there still changes', () async {
    final userId = await h.seedProfile();
    final first = plan();
    await h.db.saveDayPlan(userId: userId, plan: first);
    await h.exec(
      '''
      INSERT INTO day_plans (id, user_id, day, template, updated_at)
      SELECT uuidv7(), @userId, '2026-12-31', '{}', now() FROM generate_series(1, 999)
      ''',
      {'userId': userId},
    );
    await expectLater(
      h.db.saveDayPlan(userId: userId, plan: plan()),
      throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'plan_limit')),
    );
    final moved = plan(id: first.id, day: 1, at: noon.add(const Duration(hours: 1)));
    expect((await h.db.saveDayPlan(userId: userId, plan: moved)).$1!.toMap(), moved.toMap());
  });
}

class _Harness extends DatabaseTestBase;
