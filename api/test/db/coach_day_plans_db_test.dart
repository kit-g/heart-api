@Tags(['db'])
library;

import 'package:heart/models/changes.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:postgres/postgres.dart' show Sql;
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// A coach's plans for a client, and what the coach reads of the client's own
/// (heart-api#565). Tagged `db`.
void main() {
  final h = _Harness();

  setUpAll(h.setupDatabase);
  tearDownAll(h.teardownDatabase);

  // the server's clock dates what arrives, so a test coaching began an hour ago
  final now = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
  final accepted = now.subtract(const Duration(hours: 1));

  Future<String> connect(String coach, String client, {DateTime? since, List<String> shares = const []}) {
    return h.insertId(
      '''
      INSERT INTO connections (initiator_id, target_id, initiator_role, target_role, domain, status, status_by, accepted_at, shares)
      VALUES (@c, @s, 'COACH', 'STUDENT', 'fitness', 'active', @s, @at::timestamptz, @shares::text[])
      RETURNING id
      ''',
      {'c': coach, 's': client, 'at': since ?? accepted, 'shares': shares},
    );
  }

  Future<(String coach, String client)> pair({DateTime? since, List<String> shares = const []}) async {
    final (coach, client) = (await h.seedProfile(), await h.seedProfile());
    await connect(coach, client, since: since, shares: shares);
    return (coach, client);
  }

  PlannedDay plan({String? id, int day = 31, String name = 'Push', DateTime? at}) {
    return PlannedDay.raw(
      id: id ?? uuidV7(),
      day: DateTime(2026, 12, day),
      updatedAt: at ?? now,
      content: {'order': 0, 'name': name, 'exercises': <Object>[]},
    );
  }

  Future<PlannedDaysSaved> send(String coach, String client, List<PlannedDay> plans) async {
    return (await h.db.saveCoachDayPlans(coachId: coach, userId: client, plans: plans)).saved;
  }

  Future<List<PlannedDay>> readBy(String coach, String client) async {
    return (await h.db.getCoachDayPlans(coachId: coach, userId: client)).plans;
  }

  Future<List<PlannedDay>> stored(String client) async {
    // past the feed's wait for open transactions, which other suites hold
    final rows = await h.exec('SELECT id FROM day_plans WHERE user_id = @u AND removed_at IS NULL', {'u': client});
    final ids = {for (final row in rows) row[0].toString()};
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (true) {
      final page = await h.db.getDayPlans(userId: client);
      if (page.plans.length == ids.length || DateTime.now().isAfter(deadline)) return page.plans;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  DateTime later(int minutes) => now.add(Duration(minutes: minutes));

  group('a coach plans for a client', () {
    test('several at once: the client gets them as the coach\'s, by the name they use', () async {
      final (coach, client) = await pair();
      await h.exec("UPDATE profiles SET username = 'Dana' WHERE id = @c", {'c': coach});
      final (monday, tuesday) = (plan(day: 28), plan(day: 29));

      final (:saved, :changed, :connectionId) = await h.db.saveCoachDayPlans(
        coachId: coach,
        userId: client,
        plans: [monday, tuesday],
      );

      expect([for (final plan in saved.plans) plan.id], [monday.id, tuesday.id]);
      expect(changed, {monday.id, tuesday.id});
      expect(connectionId, isNotNull);
      final got = await stored(client);
      expect({for (final plan in got) plan.id}, {monday.id, tuesday.id});
      expect([for (final plan in got) plan.coachName], everyElement('Dana'));
      expect(got.first.isFromCoach, isTrue);

      final again = await h.db.saveCoachDayPlans(coachId: coach, userId: client, plans: [monday, tuesday]);
      expect(again.changed, isEmpty, reason: 'a retry has nothing new to tell the client');
      expect(again.saved.plans, hasLength(2));
    });

    test('a move by the client shows, and a later change by the coach moves it back', () async {
      final (coach, client) = await pair();
      final sent = plan(day: 28);
      await send(coach, client, [sent]);
      final (moved, _) = await h.db.saveDayPlan(
        userId: client,
        plan: plan(id: sent.id, day: 30, at: later(1)),
      );
      expect((moved!.coachId, moved.coachDay), (coach, DateTime(2026, 12, 28)));

      final seen = (await readBy(coach, client)).single;
      expect((seen.day, seen.coachDay), (DateTime(2026, 12, 30), DateTime(2026, 12, 28)));

      final stale = await send(coach, client, [plan(id: sent.id, day: 27)]);
      expect(stale.plans.single.day, DateTime(2026, 12, 30), reason: 'made before the client\'s move');
      final fresh = await send(coach, client, [plan(id: sent.id, day: 29, at: later(2))]);
      expect((fresh.plans.single.day, fresh.plans.single.coachDay), (DateTime(2026, 12, 29), DateTime(2026, 12, 29)));
    });

    test('one the client took away reads as removed, and stays so', () async {
      final (coach, client) = await pair();
      final sent = plan();
      await send(coach, client, [sent]);
      await h.db.removeDayPlan(userId: client, planId: sent.id, at: later(1));

      expect((await readBy(coach, client)).single.removedAt, later(1));
      final again = await send(coach, client, [plan(id: sent.id, at: later(2))]);
      expect(again.plans, isEmpty);
      expect(again.refused, [(id: sent.id, reason: 'plan_removed')]);
      expect(await stored(client), isEmpty);
    });

    test('the coach takes one back, unless the client changed it since', () async {
      final (coach, client) = await pair();
      final (one, two) = (plan(), plan());
      await send(coach, client, [one, two]);
      await h.db.saveDayPlan(
        userId: client,
        plan: plan(id: two.id, day: 30, at: later(2)),
      );

      expect(
        await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: one.id, at: later(1)),
        isNull,
      );
      final stands = await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: two.id, at: later(1));
      expect(stands!.day, DateTime(2026, 12, 30));
      expect([for (final plan in await stored(client)) plan.id], [two.id]);
      expect([for (final plan in await readBy(coach, client)) plan.id], [two.id], reason: 'not as the client\'s doing');
    });

    test('never touches a plan of the client\'s own, or another coach\'s', () async {
      final (coach, client) = await pair();
      final other = await h.seedProfile();
      await connect(other, client);
      final (own, theirs) = (plan(), plan());
      await h.db.saveDayPlan(userId: client, plan: own);
      await send(other, client, [theirs]);

      final saved = await send(coach, client, [
        plan(id: own.id, name: 'Mine now', at: later(1)),
        plan(id: theirs.id, name: 'Mine now', at: later(1)),
        plan(),
      ]);

      expect(saved.refused, [(id: own.id, reason: 'id_taken'), (id: theirs.id, reason: 'id_taken')]);
      expect(saved.plans, hasLength(1));
      await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: own.id, at: later(1));
      expect(await stored(client), hasLength(3));
      final seen = {for (final plan in await readBy(coach, client)) plan.id: plan};
      expect(seen[theirs.id]!.isFromCoach, isFalse, reason: 'whose it is is the client\'s to know');
    });

    test('past the cap the rest are refused', () async {
      final (coach, client) = await pair();
      await h.exec(
        '''
        INSERT INTO day_plans (id, user_id, day, template, updated_at, coach_id, coach_day)
        SELECT uuidv7(), @u, '2026-12-31', '{}', now(), @c, '2026-12-31' FROM generate_series(1, 399)
        ''',
        {'u': client, 'c': coach},
      );
      final (fits, over) = (plan(), plan());
      final saved = await send(coach, client, [fits, over]);
      expect(saved.plans.single.id, fits.id);
      expect(saved.refused, [(id: over.id, reason: 'plan_limit')]);
      final (own, _) = await h.db.saveDayPlan(userId: client, plan: plan());
      expect(own, isNotNull, reason: 'a coach\'s plans leave the client\'s own room alone');
    });
  });

  test('two requests with one plan both have it', () async {
    final (coach, client) = await pair();
    final sent = plan();
    final both = await h.runBlocked<PlannedDaysSaved>(
      hold: (tx) => tx.execute(
        Sql.named("""
        INSERT INTO day_plans (id, user_id, day, template, updated_at, coach_id, coach_day)
        VALUES (@id::uuid, @u, '2026-12-31', '{"name": "Push"}', @at::timestamptz, @c, '2026-12-31')
        """),
        parameters: {'id': sent.id, 'u': client, 'c': coach, 'at': now},
      ),
      calls: [
        () => send(coach, client, [sent]),
      ],
    );
    expect(both.single.refused, isEmpty);
    expect(both.single.plans.single.id, sent.id);
  });

  test('plans from an earlier coaching take no room', () async {
    final (coach, client) = await pair();
    await h.exec(
      '''
      INSERT INTO day_plans (id, user_id, day, template, updated_at, coach_id, coach_day, created_at)
      SELECT uuidv7(), @u, '2026-12-31', '{}', now(), @c, '2026-12-31', now() - interval '1 day' FROM generate_series(1, 400)
      ''',
      {'u': client, 'c': coach},
    );
    expect(await readBy(coach, client), isEmpty);
    expect((await send(coach, client, [plan()])).refused, isEmpty);
  });

  test('screening says what would be refused, and which exercises could be passed on', () async {
    final (coach, client) = await pair();
    final stranger = await h.seedProfile();
    Future<String> custom(String owner) => h.insertId(
      "INSERT INTO exercises (name, category, target, user_id) VALUES (@n, 'Barbell', 'Chest', @u) RETURNING id",
      {'n': h.uid('custom'), 'u': owner},
    );
    final (mine, theirs, nobodys) = (await custom(coach), await custom(client), await custom(stranger));
    final (own, fresh) = (plan(), plan());
    await h.db.saveDayPlan(userId: client, plan: own);
    final (:refused, :exercises) = await h.db.screenCoachDayPlans(
      coachId: coach,
      userId: client,
      planIds: [own.id, fresh.id],
      exerciseIds: [mine, theirs, nobodys],
    );
    expect(refused, {own.id: 'id_taken'});
    expect(exercises, {mine, theirs});
    final brief = await h.db.exercisesInBrief(userId: client, ids: [mine, theirs]);
    expect(brief.keys, [theirs]);
    expect(brief[theirs], containsPair('category', 'Barbell'));
  });

  test('a removal sent again from a clock running ahead spares what the client did since', () async {
    final (coach, client) = await pair();
    final sent = plan();
    await send(coach, client, [sent]);
    final ahead = DateTime.now().toUtc().add(const Duration(minutes: 10));
    await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: sent.id, at: ahead);
    await h.db.saveDayPlan(
      userId: client,
      plan: plan(id: sent.id, day: 30, at: DateTime.now().toUtc()),
    );
    final stands = await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: sent.id, at: ahead);
    expect(stands?.day, DateTime(2026, 12, 30));
  });

  group('what a coach reads', () {
    test('without where the client keeps it', () async {
      final (coach, client) = await pair();
      await h.db.saveDayPlan(
        userId: client,
        plan: PlannedDay.raw(
          id: uuidV7(),
          day: DateTime(2026, 12, 31),
          updatedAt: now,
          content: {
            'order': 0,
            'name': 'Push',
            'folder': {'id': uuidV7(), 'name': 'Private'},
          },
        ),
      );
      expect((await readBy(coach, client)).single.toMap()['template'], {'order': 0, 'name': 'Push'});
    });

    test('the client\'s own plans from acceptance on, or all with history shared', () async {
      for (final (shares, count) in [
        (const <String>[], 1),
        (const ['history'], 2),
      ]) {
        final (coach, client) = await pair(shares: shares);
        await h.db.saveDayPlan(
          userId: client,
          plan: plan(at: accepted.subtract(const Duration(days: 1))),
        );
        await h.db.saveDayPlan(userId: client, plan: plan());
        expect(await readBy(coach, client), hasLength(count), reason: '$shares');
      }
    });

    test('never a hidden one, theirs or the client\'s', () async {
      final (coach, client) = await pair();
      final (own, sent) = (plan(), plan());
      await h.db.saveDayPlan(userId: client, plan: own);
      await send(coach, client, [sent]);
      for (final id in [own.id, sent.id]) {
        await h.db.hideDayPlan(userId: client, planId: id, hidden: true);
      }

      expect(await readBy(coach, client), isEmpty);
      expect([for (final plan in await stored(client)) plan.hiddenAt], everyElement(isNotNull));
      expect((await send(coach, client, [plan(id: sent.id, at: later(1))])).refused.single.reason, 'plan_removed');

      await h.db.hideDayPlan(userId: client, planId: own.id, hidden: false);
      expect((await readBy(coach, client)).single.id, own.id);
      await expectLater(
        h.db.hideDayPlan(userId: coach, planId: own.id, hidden: true),
        throwsA(isA<NotFound>()),
      );
    });

    test('none written while paused, and no writing then', () async {
      final (coach, client) = await pair();
      Future<void> become(ConnectionStatus status) {
        return h.db.changeConnectionStatus(
          actorId: client,
          targetId: coach,
          role: .student,
          domain: .fitness,
          newStatus: status,
        );
      }

      final sent = plan();
      await send(coach, client, [sent]);
      await become(.paused);
      final during = plan(at: DateTime.now().toUtc());
      await h.db.saveDayPlan(userId: client, plan: during);
      await expectLater(send(coach, client, [plan()]), throwsA(isA<Forbidden>()));
      await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: sent.id);
      expect([for (final plan in await readBy(coach, client)) plan.id], [sent.id]);

      await become(.active);
      expect([for (final plan in await readBy(coach, client)) plan.id], [sent.id]);
      expect((await send(coach, client, [plan()])).plans, hasLength(1));
    });

    test('a started plan names the workout, and reads as not started when they can\'t read it', () async {
      final (coach, client) = await pair();
      final (sent, own, hidden) = (plan(), plan(), plan());
      await send(coach, client, [sent, hidden]);
      await h.db.saveDayPlan(userId: client, plan: own);
      final started = <String, String>{};
      for (final id in [sent.id, own.id, hidden.id]) {
        started[id] = await h.seedWorkout(userId: client, start: now);
        await h.db.removeDayPlan(userId: client, planId: id, at: later(1), workoutId: started[id]);
      }
      await h.db.hideWorkout(userId: client, workoutId: started[hidden.id]!);

      final seen = {for (final plan in await readBy(coach, client)) plan.id: plan};
      expect(seen[sent.id]!.workoutId, started[sent.id]);
      expect(seen[own.id]!.workoutId, started[own.id]);
      expect(seen[own.id]!.template.name, 'Push', reason: 'what was planned stays to be read');
      final masked = seen[hidden.id]!;
      expect((masked.workoutId, masked.removedAt), (null, null));
      expect(masked.updatedAt, now, reason: 'it reads as it did before it was started');

      await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: hidden.id, at: later(2));
      expect({for (final plan in await readBy(coach, client)) plan.id}, {sent.id, own.id});
      expect(await stored(client), isEmpty);
    });

    test('the client\'s own removals say nothing', () async {
      final (coach, client) = await pair();
      final own = plan();
      await h.db.saveDayPlan(userId: client, plan: own);
      await h.db.removeDayPlan(userId: client, planId: own.id, at: later(1));
      expect(await readBy(coach, client), isEmpty);
    });

    test('a page at a time, within the days asked for', () async {
      final (coach, client) = await pair();
      final sent = [for (var day = 27; day <= 31; day++) plan(day: day)];
      await send(coach, client, sent);
      final first = await h.db.getCoachDayPlans(coachId: coach, userId: client, limit: 3);
      final rest = await h.db.getCoachDayPlans(coachId: coach, userId: client, limit: 3, cursor: first.cursor);
      expect((first.plans.length, rest.plans.length), (3, 2));
      expect({for (final plan in first.plans.followedBy(rest.plans)) plan.id}, {for (final plan in sent) plan.id});
      expect(rest.cursor, isNull);

      final two = await h.db.getCoachDayPlans(
        coachId: coach,
        userId: client,
        from: DateTime(2026, 12, 28),
        to: DateTime(2026, 12, 29),
      );
      expect({for (final plan in two.plans) plan.day.day}, {28, 29});
    });

    test('only a coach, and only while there is something between them', () async {
      final (coach, client) = await pair();
      final stranger = await h.seedProfile();
      for (final reader in [stranger, client]) {
        await expectLater(readBy(reader, client), throwsA(isA<Forbidden>()));
      }
      await expectLater(send(stranger, client, [plan()]), throwsA(isA<Forbidden>()));

      final kept = plan();
      await send(coach, client, [kept]);
      await h.db.changeConnectionStatus(
        actorId: client,
        targetId: coach,
        role: .student,
        domain: .fitness,
        newStatus: .severed,
      );
      await expectLater(readBy(coach, client), throwsA(isA<Forbidden>()));
      await expectLater(send(coach, client, [plan()]), throwsA(isA<Forbidden>()));
      await h.db.removeCoachDayPlan(coachId: coach, userId: client, planId: kept.id, at: later(3));
      final stays = (await stored(client)).single;
      expect((stays.id, stays.isFromCoach), (kept.id, true), reason: 'it is the client\'s to keep');
    });
  });

  test('a hidden plan started makes a hidden workout, whichever arrives first', () async {
    final client = await h.seedProfile();
    final (one, two) = (plan(), plan());
    for (final each in [one, two]) {
      await h.db.saveDayPlan(userId: client, plan: each);
      await h.db.hideDayPlan(userId: client, planId: each.id, hidden: true);
    }
    final here = await h.seedWorkout(userId: client);
    final coming = uuidV7();
    await h.db.removeDayPlan(userId: client, planId: one.id, at: later(1), workoutId: here);
    await h.db.removeDayPlan(userId: client, planId: two.id, at: later(1), workoutId: coming);
    await h.exec('INSERT INTO workouts (id, user_id, name) VALUES (@w::uuid, @u, @n)', {
      'w': coming,
      'u': client,
      'n': 'later',
    });
    final hidden = await h.exec('SELECT id FROM workouts WHERE user_id = @u AND hidden_at IS NOT NULL', {'u': client});
    expect({for (final row in hidden) row[0].toString()}, {here, coming});
  });

  test('a workout shown since stays shown, and one named by a removal that came second is still hidden', () async {
    final client = await h.seedProfile();
    final (one, two) = (plan(), plan());
    for (final each in [one, two]) {
      await h.db.saveDayPlan(userId: client, plan: each);
      await h.db.hideDayPlan(userId: client, planId: each.id, hidden: true);
    }
    final (shown, late) = (await h.seedWorkout(userId: client), await h.seedWorkout(userId: client));
    await h.db.removeDayPlan(userId: client, planId: one.id, at: later(1), workoutId: shown);
    await h.db.unhideWorkout(userId: client, workoutId: shown);
    await h.db.removeDayPlan(userId: client, planId: one.id, at: later(1), workoutId: shown);
    await h.db.removeDayPlan(userId: client, planId: two.id, at: later(3));
    await h.db.removeDayPlan(userId: client, planId: two.id, at: later(1), workoutId: late);

    final hidden = await h.exec('SELECT id FROM workouts WHERE user_id = @u AND hidden_at IS NOT NULL', {'u': client});
    expect([for (final row in hidden) row[0].toString()], [late]);
  });

  test('a coach whose account is gone leaves the plan, still marked as from a coach', () async {
    final (coach, client) = await pair();
    await send(coach, client, [plan()]);
    await h.exec('DELETE FROM profiles WHERE id = @c', {'c': coach});
    final left = (await stored(client)).single;
    expect((left.coachId, left.coachName, left.isFromCoach), (null, null, true));
  });

  test('a client\'s own exercise in a plan is theirs already', () async {
    final (coach, client) = await pair();
    final own = await h.insertId(
      "INSERT INTO exercises (name, category, target, user_id) VALUES (@n, 'Barbell', 'Chest', @u) RETURNING id",
      {'n': h.uid('own'), 'u': client},
    );
    final matched = await h.db.matchExercisesForStudent(ids: [own], coachId: coach, studentId: client);
    expect(matched, {own: own});
  });

  test('a cursor the feed gives survives a coach\'s write', () async {
    final (coach, client) = await pair();
    await send(coach, client, [plan()]);
    await stored(client);
    final cursor = (await h.db.getDayPlans(userId: client)).cursor;
    expect((await h.db.getDayPlans(userId: client, since: ChangeCursor.parse(cursor!))).plans, isEmpty);
  });
}

class _Harness extends DatabaseTestBase;
