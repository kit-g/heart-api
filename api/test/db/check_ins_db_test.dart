@Tags(['db'])
library;

import 'package:heart/models/changes.dart';
import 'package:heart/models/check_ins.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

typedef _Pair = ({String coach, String client, String connection});

/// Integration coverage of the `CheckInService` query strings (heart-api#564). Tagged
/// `db`.
void main() {
  final h = _Harness();

  setUpAll(h.setupDatabase);
  tearDownAll(h.teardownDatabase);

  // what arrives is dated by the server, so a test coaching began an hour ago
  final now = DateTime.now().toUtc().subtract(const Duration(minutes: 30));
  DateTime later(int minutes) => now.add(Duration(minutes: minutes));
  final today = DateTime(now.year, now.month, now.day);

  Future<_Pair> pair({String since = '1 hour'}) async {
    final (coach, client) = (await h.seedProfile(), await h.seedProfile());
    final connection = await h.insertId(
      '''
      INSERT INTO connections (initiator_id, target_id, initiator_role, target_role, domain, status, status_by, accepted_at)
      VALUES (@c, @s, 'COACH', 'STUDENT', 'fitness', 'active', @s, now() - @since::text::interval)
      RETURNING id
      ''',
      {'c': coach, 's': client, 'since': since},
    );
    return (coach: coach, client: client, connection: connection);
  }

  Future<void> become(_Pair pair, ConnectionStatus status) {
    return h.db.changeConnectionStatus(
      actorId: pair.client,
      targetId: pair.coach,
      role: .student,
      domain: .fitness,
      newStatus: status,
    );
  }

  /// What accepting an invitation again does, over the same row: now, and with the
  /// roles the other way round if [turned].
  Future<void> restart(_Pair pair, {bool turned = false}) {
    return h.exec(
      '''
      UPDATE connections
      SET status = 'active', accepted_at = clock_timestamp(),
          initiator_role = CASE WHEN @turned THEN 'STUDENT' ELSE 'COACH' END,
          target_role = CASE WHEN @turned THEN 'COACH' ELSE 'STUDENT' END
      WHERE id = @id::uuid
      ''',
      {'id': pair.connection, 'turned': turned},
    );
  }

  CheckInSchedule schedule(
    _Pair pair, {
    CheckInCadence every = .week,
    DateTime? startsOn,
    String fill = 'A',
    DateTime? at,
  }) {
    return CheckInSchedule(
      connectionId: pair.connection,
      every: every,
      startsOn: startsOn ?? today,
      content: fill * 512,
      updatedAt: at ?? now,
    );
  }

  /// All a coach's device said, without what the server adds for whoever reads it.
  Map<String, dynamic> said(CheckInSchedule? schedule) {
    return schedule!.toMap()..removeWhere((key, _) => const {'due', 'reminders'}.contains(key));
  }

  Future<(CheckInSchedule?, bool)> ask(_Pair pair, CheckInSchedule schedule, {String? by}) {
    return h.db.saveCheckInSchedule(coachId: by ?? pair.coach, schedule: schedule);
  }

  Future<CheckInSchedule?> stop(_Pair pair, {String? by, DateTime? at}) {
    return h.db.removeCheckInSchedule(coachId: by ?? pair.coach, connectionId: pair.connection, at: at);
  }

  Future<List<CheckInSchedule>> schedulesOf(String userId) async => (await h.db.getCheckInSchedules(userId)).schedules;

  CheckIn checkIn(_Pair pair, {String? id, DateTime? dueOn, String fill = 'A', DateTime? at, String? by}) {
    return CheckIn(
      id: id ?? uuidV7(),
      connectionId: pair.connection,
      clientId: by ?? pair.client,
      dueOn: dueOn,
      content: fill * 512,
      sentAt: at ?? now,
      updatedAt: at ?? now,
    );
  }

  Future<CheckIn?> takeBack(_Pair pair, String id, [DateTime? at]) {
    return h.db.removeCheckIn(clientId: pair.client, checkInId: id, at: at);
  }

  /// Waits until the feed can show everything written so far: the other suites run
  /// their transactions in parallel against the same database.
  Future<void> settled(String connection) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final waiting = await h.exec(
        '''
        SELECT 1 FROM check_ins
        WHERE connection_id = @c::uuid AND changed_xid >= pg_snapshot_xmin(pg_current_snapshot())
        ''',
        {'c': connection},
      );
      if (waiting.isEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<CheckInChanges> readBy(String userId, _Pair pair, {String? since, int limit = 100}) async {
    await settled(pair.connection);
    return h.db.getCheckIns(
      userId: userId,
      connectionId: pair.connection,
      since: since == null ? null : ChangeCursor.parse(since),
      limit: limit,
    );
  }

  Future<List<String>> idsReadBy(String userId, _Pair pair) async {
    return [for (final each in (await readBy(userId, pair)).checkIns) each.id];
  }

  Matcher refused<T>([String? code]) {
    return switch (code) {
      null => throwsA(isA<T>()),
      _ => throwsA(isA<T>().having((e) => (e as ApiException).code, 'code', code)),
    };
  }

  group('a schedule', () {
    test('is stored as sent, once, and read by both people and nobody else', () async {
      final p = await pair();
      final sent = schedule(p, every: .halfMonth);
      final (stored, isNew) = await ask(p, sent);
      expect(said(stored), said(sent));
      expect((isNew, (await ask(p, sent)).$2), (true, false));

      for (final reader in [p.coach, p.client]) {
        final read = (await schedulesOf(reader)).single;
        expect(said(read), said(sent));
      }
      expect(await schedulesOf(await h.seedProfile()), isEmpty);
    });

    test('is the coach\'s to set and to stop', () async {
      final p = await pair();
      final stranger = await h.seedProfile();
      await expectLater(ask(p, schedule(p), by: p.client), refused<Forbidden>());
      await expectLater(ask(p, schedule(p), by: stranger), refused<NotFound>());
      await ask(p, schedule(p));
      await expectLater(stop(p, by: p.client), refused<Forbidden>());
      await expectLater(stop(p, by: stranger), refused<NotFound>());
      expect(await schedulesOf(p.client), hasLength(1));
    });

    test('the later change stands, a stop included', () async {
      final p = await pair();
      expect(await stop(p), isNull, reason: 'there was none');
      await ask(p, schedule(p));
      final edited = schedule(p, every: .month, fill: 'B', at: later(2));
      await ask(p, edited);
      expect(said((await ask(p, schedule(p, at: later(1)))).$1), said(edited));
      expect(said(await stop(p, at: later(1))), said(edited));

      expect(await stop(p, at: later(3)), isNull);
      expect(await schedulesOf(p.coach), isEmpty);
      expect((await ask(p, edited)).$1, isNull);
      expect((await ask(p, schedule(p, at: later(4)))).$1, isNotNull);
    });

    test('a change from a clock running ahead, sent again, is no newer', () async {
      final p = await pair();
      final ahead = schedule(p, at: DateTime.now().toUtc().add(const Duration(days: 40)));
      await ask(p, ahead);
      await stop(p);
      expect((await ask(p, ahead)).$1, isNull);
    });

    test('can\'t be set while paused, still stands then, and can be stopped', () async {
      final p = await pair();
      await ask(p, schedule(p));
      await become(p, .paused);
      await expectLater(ask(p, schedule(p, at: later(1))), refused<Forbidden>());
      expect(await schedulesOf(p.client), hasLength(1));
      expect(await stop(p, at: later(1)), isNull);
      expect(await schedulesOf(p.client), isEmpty);
    });

    test('goes with the coaching, and a new coaching starts without it', () async {
      final p = await pair();
      await ask(p, schedule(p, at: later(20)));
      await become(p, .severed);
      expect([...await schedulesOf(p.client), ...await schedulesOf(p.coach)], isEmpty);
      await expectLater(ask(p, schedule(p, at: later(25))), refused<Forbidden>());

      await restart(p);
      expect(await schedulesOf(p.client), isEmpty);
      final (fresh, _) = await ask(p, schedule(p, fill: 'B', at: later(1)));
      expect(fresh!.content, 'B' * 512, reason: 'whatever the old one says of when it was changed');
      expect(await schedulesOf(p.client), hasLength(1));
    });

    test('says what came due and what arrived, the first for a date there are two for', () async {
      final p = await pair(since: '90 days');
      final first = today.subtract(const Duration(days: 14));
      final startsOn = DateTime(first.year, first.month, first.day);
      await ask(p, schedule(p, startsOn: startsOn, at: now.subtract(const Duration(days: 60))));
      final (sent, again) = (checkIn(p, dueOn: startsOn), checkIn(p, dueOn: startsOn, at: later(1)));
      final (gone, unasked) = (checkIn(p, dueOn: today), checkIn(p));
      for (final each in [again, sent, gone, unasked]) {
        await h.db.saveCheckIn(each);
      }
      await takeBack(p, gone.id);

      final due = (await schedulesOf(p.coach)).single.due;
      expect([for (final each in due) each.checkInId], [null, null, sent.id]);
      expect([due.first.dueOn, due.last.dueOn], [today, startsOn]);
      expect(due.last.sentAt, sent.sentAt);
      final edited = schedule(p, startsOn: startsOn, fill: 'B');
      final (answer, _) = await ask(p, edited);
      expect(answer!.due, due, reason: 'the answer to a change says so too');
      expect((await stop(p, at: now.subtract(const Duration(days: 1))))!.due, due);
    });

    test('one set before a new coaching asks for nothing from before it', () async {
      final p = await pair();
      final startsOn = DateTime(today.year, today.month, today.day - 25);
      await ask(p, schedule(p, startsOn: startsOn, at: now.subtract(const Duration(days: 60))));
      expect((await schedulesOf(p.client)).single.due, isEmpty);
    });

    test('new dates ask for nothing that passed before them, and new fields change no date', () async {
      final p = await pair(since: '90 days');
      final startsOn = DateTime(today.year, today.month, today.day - 21);
      final long = now.subtract(const Duration(days: 60));
      await ask(p, schedule(p, startsOn: startsOn, at: long));
      Future<int> asked() async => (await schedulesOf(p.client)).single.due.length;
      expect(await asked(), 4);
      await ask(p, schedule(p, startsOn: startsOn, fill: 'B'));
      expect(await asked(), 4);
      final shifted = DateTime(today.year, today.month, today.day - 18);
      await ask(p, schedule(p, startsOn: shifted, at: later(1)));
      expect(await asked(), 0);
    });

    test('dates in a pause aren\'t missed', () async {
      final p = await pair(since: '90 days');
      final startsOn = DateTime(today.year, today.month, today.day - 14);
      await ask(p, schedule(p, startsOn: startsOn, at: now.subtract(const Duration(days: 60))));
      await h.exec(
        '''
        INSERT INTO connection_events (connection_id, status, at)
        VALUES (@c::uuid, 'paused', now() - interval '9 days'), (@c::uuid, 'active', now() - interval '4 days')
        ''',
        {'c': p.connection},
      );
      expect((await schedulesOf(p.client)).single.due, hasLength(2));
    });
  });

  group('a check-in', () {
    test('is stored as sent, once, and read by both people and nobody else', () async {
      final p = await pair();
      final sent = checkIn(p, dueOn: today);
      final stored = await h.db.saveCheckIn(sent);
      expect(stored.checkIn!.toMap(), sent.toMap());
      expect((stored.created, stored.arrived, stored.coachId), (true, true, p.coach));
      final again = await h.db.saveCheckIn(sent);
      expect((again.created, again.arrived), (false, false));

      for (final reader in [p.coach, p.client]) {
        expect((await readBy(reader, p)).checkIns.single.toMap(), sent.toMap());
      }
      await expectLater(readBy(await h.seedProfile(), p), refused<NotFound>());
    });

    test('is the client\'s to send, to a coach of theirs, under an id of their own', () async {
      final p = await pair();
      final other = await pair();
      await expectLater(h.db.saveCheckIn(checkIn(p, by: p.coach)), refused<Forbidden>());
      await expectLater(h.db.saveCheckIn(checkIn(p, by: other.client)), refused<NotFound>());
      final sent = checkIn(p);
      await h.db.saveCheckIn(sent);
      await expectLater(h.db.saveCheckIn(checkIn(other, id: sent.id)), refused<Forbidden>('id_taken'));
      expect(await h.db.removeCheckIn(clientId: p.coach, checkInId: sent.id), isNull);
      expect(await idsReadBy(p.coach, p), [sent.id]);
    });

    test('a correction reaches the coach and keeps when it was first sent', () async {
      final p = await pair();
      final sent = checkIn(p, dueOn: today);
      await h.db.saveCheckIn(sent);
      final seen = (await readBy(p.coach, p)).cursor;
      final fixed = checkIn(p, id: sent.id, dueOn: today, fill: 'B', at: later(5));
      expect((await h.db.saveCheckIn(fixed)).arrived, isFalse, reason: 'the coach has it');
      expect((await h.db.saveCheckIn(sent)).checkIn!.content, fixed.content, reason: 'the later change stands');

      final read = (await readBy(p.coach, p, since: seen)).checkIns.single;
      expect((read.content, read.sentAt, read.updatedAt), (fixed.content, sent.sentAt, fixed.updatedAt));
    });

    test('one taken back is emptied, and gone from the coach\'s side', () async {
      final p = await pair();
      final sent = checkIn(p, dueOn: today, at: later(2));
      await h.db.saveCheckIn(sent);
      final seen = (await readBy(p.coach, p)).cursor;
      expect((await takeBack(p, sent.id, later(1)))!.toMap(), sent.toMap(), reason: 'changed since');
      expect(await takeBack(p, sent.id, later(3)), isNull);

      final changes = await readBy(p.coach, p, since: seen);
      expect(changes.checkIns, isEmpty);
      expect(changes.deleted, [(id: sent.id, deletedAt: later(3))]);
      final row = await h.exec('SELECT content, due_on FROM check_ins WHERE id = @id::uuid', {'id': sent.id});
      expect(row.single, [null, null]);
      expect((await h.db.saveCheckIn(sent)).checkIn, isNull);

      final again = await h.db.saveCheckIn(checkIn(p, id: sent.id, at: later(4)));
      expect(again.checkIn!.sentAt, later(4), reason: 'it was sent then');
      expect((again.created, again.arrived), (false, true));
    });

    test('while paused nothing is sent, and what was is still read and can be taken back', () async {
      final p = await pair();
      final (kept, gone) = (checkIn(p), checkIn(p));
      await h.db.saveCheckIn(kept);
      await h.db.saveCheckIn(gone);
      await become(p, .paused);
      await expectLater(h.db.saveCheckIn(checkIn(p)), refused<Forbidden>());
      expect(await takeBack(p, gone.id), isNull);
      expect(await idsReadBy(p.coach, p), [kept.id]);
    });

    test('once coaching ends the coach reads nothing, and the client what they sent', () async {
      for (final status in [ConnectionStatus.severed, ConnectionStatus.blocked]) {
        final p = await pair();
        final sent = checkIn(p);
        await h.db.saveCheckIn(sent);
        await become(p, status);
        await expectLater(readBy(p.coach, p), refused<Forbidden>());
        await expectLater(h.db.saveCheckIn(checkIn(p)), refused<Forbidden>());
        expect(await idsReadBy(p.client, p), [sent.id], reason: status.name);
        expect(await takeBack(p, sent.id), isNull);
        expect(await idsReadBy(p.client, p), isEmpty);
      }
    });

    test('a new coaching doesn\'t open what was sent to the last one, unless it is sent again', () async {
      final p = await pair();
      final (old, resent) = (checkIn(p), checkIn(p));
      await h.db.saveCheckIn(old);
      await h.db.saveCheckIn(resent);
      await become(p, .severed);
      await restart(p);
      expect(await idsReadBy(p.coach, p), isEmpty);
      expect(await idsReadBy(p.client, p), [old.id, resent.id]);
      expect((await h.db.saveCheckIn(resent)).arrived, isTrue, reason: 'unchanged, its first answer lost');
      expect((await h.db.saveCheckIn(resent)).arrived, isFalse);
      expect((await readBy(p.coach, p)).checkIns.single.toMap(), resent.toMap());
    });

    test('one from an earlier coaching, taken back since, is gone from a coach who was offline', () async {
      final p = await pair();
      final sent = checkIn(p);
      await h.db.saveCheckIn(sent);
      final seen = (await readBy(p.coach, p)).cursor;
      await become(p, .severed);
      await restart(p);
      await takeBack(p, sent.id, later(1));
      expect((await h.db.saveCheckIn(sent)).checkIn, isNull);
      final changes = await readBy(p.coach, p, since: seen);
      expect(changes.checkIns, isEmpty);
      expect(changes.deleted.single.id, sent.id);
    });

    test('roles turned around leave each what they sent, and open nothing', () async {
      final p = await pair();
      final sent = checkIn(p);
      await h.db.saveCheckIn(sent);
      await become(p, .severed);
      await restart(p, turned: true);
      expect(await idsReadBy(p.client, p), [sent.id], reason: 'it is theirs, though they coach now');
      expect(await idsReadBy(p.coach, p), isEmpty);

      await h.exec("UPDATE connections SET status = 'severed' WHERE id = @id::uuid", {'id': p.connection});
      expect(await idsReadBy(p.client, p), [sent.id], reason: 'and after that coaching ends');
    });

    test('pages follow one another without a gap or a repeat, and a foreign cursor is stale', () async {
      final p = await pair();
      final sent = [for (var i = 0; i < 5; i++) checkIn(p)];
      for (final each in sent) {
        await h.db.saveCheckIn(each);
      }
      final read = <String>[];
      String? cursor;
      for (var more = true; more;) {
        final page = await readBy(p.coach, p, since: cursor, limit: 2);
        read.addAll([for (final each in page.checkIns) each.id]);
        (cursor, more) = (page.cursor, page.hasMore);
      }
      expect(read, [for (final each in sent) each.id]);
      expect((await readBy(p.coach, p, since: cursor)).cursor, cursor);
      await expectLater(
        readBy(
          p.coach,
          p,
          since: ChangeCursor(xid: '18446744073709551000', id: uuidV7()).toString(),
        ),
        refused<BadRequest>('stale_cursor'),
      );
    });

    test('past the cap nothing is added, and one that stands still changes', () async {
      final p = await pair();
      final (first, gone) = (checkIn(p), checkIn(p));
      await h.db.saveCheckIn(first);
      await h.db.saveCheckIn(gone);
      await takeBack(p, gone.id, later(1));
      await h.exec(
        '''
        INSERT INTO check_ins (id, connection_id, client_id, content, sent_at, updated_at)
        SELECT uuidv7(), @c::uuid, @u, repeat('A', 512), now(), now() FROM generate_series(1, 999)
        ''',
        {'c': p.connection, 'u': p.client},
      );
      await expectLater(h.db.saveCheckIn(checkIn(p)), refused<BadRequest>('check_in_limit'));
      await expectLater(
        h.db.saveCheckIn(checkIn(p, id: gone.id, at: later(2))),
        refused<BadRequest>('check_in_limit'),
      );
      expect((await h.db.saveCheckIn(gone)).checkIn, isNull, reason: 'it lost to the removal, and adds nothing');
      final edited = await h.db.saveCheckIn(checkIn(p, id: first.id, fill: 'B', at: later(1)));
      expect(edited.checkIn!.content, 'B' * 512);
    });

    test('the account summary counts what the account sent', () async {
      final p = await pair();
      final (kept, gone) = (checkIn(p), checkIn(p));
      await h.db.saveCheckIn(kept);
      await h.db.saveCheckIn(gone);
      await takeBack(p, gone.id);
      final summary = (await h.db.getAccountSummary(p.client))[.checkIns];
      expect((summary.count, summary.latestId), (1, kept.id));
      expect((await h.db.getAccountSummary(p.coach))[.checkIns].count, 0);
    });
  });

  group('a reminder', () {
    // it is half past this hour of today for the client, whatever the time is now, so the
    // hour doesn't turn while the tests run
    const hour = 12;
    final utc = DateTime.now().toUtc();
    final offset = switch ((hour * 60 + 30 - utc.hour * 60 - utc.minute) % 1440) {
      final int minutes when minutes > 840 => minutes - 1440,
      final int minutes => minutes,
    };
    final local = utc.add(Duration(minutes: offset));
    DateTime day(int ago) => DateTime(local.year, local.month, local.day - ago);

    Future<void> phone(_Pair p, {int? at}) {
      return h.db.registerDevice(
        profileId: p.client,
        platform: .ios,
        token: 'phone-${p.client}',
        locale: 'en',
        settings: const {},
        utcOffsetMinutes: at,
      );
    }

    /// A pair whose coach asked for a check-in due [ago] days back, and whose client
    /// wants reminding, unless told otherwise.
    Future<_Pair> asked({int ago = 0, bool on = true, bool zone = true}) async {
      final p = await pair(since: '90 days');
      await ask(p, schedule(p, startsOn: day(ago), at: now.subtract(const Duration(days: 60))));
      await phone(p, at: zone ? offset : null);
      if (on) await h.db.setCheckInReminders(clientId: p.client, connectionId: p.connection, on: true);
      return p;
    }

    Future<List<CheckInReminder>> due(_Pair p, {int from = hour, int to = 24}) async {
      return [
        for (final each in await h.db.dueCheckInReminders(fromHour: from, toHour: to))
          if (each.connectionId == p.connection) each,
      ];
    }

    Future<List<DateTime>> claimed(_Pair p, {int from = hour, int to = 24}) async {
      return [
        for (final each in await h.db.claimCheckInReminders(await due(p, from: from, to: to)))
          if ((each.clientId, each.coachId) == (p.client, p.coach)) each.dueOn,
      ];
    }

    test('goes out once on the day, from its hour on', () async {
      final p = await asked();
      expect(await claimed(p, from: hour + 1), isEmpty, reason: 'it is too early');
      expect(await claimed(p, from: 0, to: hour), isEmpty, reason: 'and too late');
      expect(await claimed(p), [day(0)]);
      expect(await claimed(p), isEmpty);
    });

    test('goes out again two days later, and on no other day', () async {
      for (final (ago, times) in [(1, 0), (2, 1), (3, 0), (4, 0)]) {
        final p = await asked(ago: ago);
        await h.exec('UPDATE check_in_schedules SET reminded_on = @day::text::date WHERE connection_id = @c::uuid', {
          'day': PlannedDay.dateOf(day(ago)),
          'c': p.connection,
        });
        expect(await claimed(p), hasLength(times), reason: '$ago days ago');
      }
    });

    test('two runs at once send one', () async {
      final p = await asked();
      final reminders = await due(p);
      final both = await Future.wait([for (var i = 0; i < 2; i++) h.db.claimCheckInReminders(reminders)]);
      expect([...both.first, ...both.last], hasLength(1));
    });

    test('isn\'t claimed once it has stopped being due', () async {
      final (sent, paused, off, stopped) = (await asked(), await asked(), await asked(), await asked());
      final found = [
        for (final p in [sent, paused, off, stopped]) ...await due(p),
      ];
      expect(found, hasLength(4));
      await h.db.saveCheckIn(checkIn(sent, dueOn: day(0)));
      await become(paused, .paused);
      await h.db.setCheckInReminders(clientId: off.client, connectionId: off.connection, on: false);
      await stop(stopped);
      expect(await h.db.claimCheckInReminders(found), isEmpty);
    });

    test('of a schedule this build can\'t read costs nobody else theirs', () async {
      final (newer, p) = (await asked(), await asked());
      await h.exec("UPDATE check_in_schedules SET every = 'full_moon' WHERE connection_id = @c::uuid", {
        'c': newer.connection,
      });
      expect(await due(newer), isEmpty);
      expect(await due(p), hasLength(1));
    });

    test('isn\'t sent for one that was, nor again once it was corrected', () async {
      final p = await asked();
      final sent = checkIn(p, dueOn: day(0));
      await h.db.saveCheckIn(sent);
      expect(await claimed(p), isEmpty);
      await h.db.saveCheckIn(checkIn(p, id: sent.id, dueOn: day(0), fill: 'B', at: later(1)));
      expect(await claimed(p), isEmpty);
    });

    test('goes only to a client who asked for it and whose zone is known', () async {
      expect(await claimed(await asked(on: false)), isEmpty);
      expect(await claimed(await asked(zone: false)), isEmpty);
      final p = await asked();
      await h.db.setCheckInReminders(clientId: p.client, connectionId: p.connection, on: false);
      expect(await claimed(p), isEmpty);
    });

    test('stops with a pause, the schedule, a block and the coaching', () async {
      final (paused, stopped, blocked, ended) = (await asked(), await asked(), await asked(), await asked());
      await become(paused, .paused);
      await stop(stopped);
      await become(blocked, .blocked);
      await become(ended, .severed);
      for (final p in [paused, stopped, blocked, ended]) {
        expect(await claimed(p), isEmpty);
      }

      await restart(ended);
      await ask(ended, schedule(ended, startsOn: day(0)));
      expect((await schedulesOf(ended.client)).single.reminders, isFalse, reason: 'a new coaching asks again');
      expect(await claimed(ended), isEmpty);
    });

    test('is the client\'s to choose, and the coach is told nothing of it', () async {
      final p = await asked(on: false);
      Future<bool?> readBy(String userId) async => (await schedulesOf(userId)).single.reminders;
      Future<void> set(String userId, {_Pair? of}) {
        return h.db.setCheckInReminders(clientId: userId, connectionId: (of ?? p).connection, on: true);
      }

      expect((await readBy(p.client), await readBy(p.coach)), (false, null));
      await set(p.client);
      expect((await readBy(p.client), await readBy(p.coach)), (true, null));
      await ask(p, schedule(p, every: .month));
      expect(await readBy(p.client), isTrue, reason: 'a changed schedule keeps it');

      Future<bool?> say({required bool on, required DateTime at}) async {
        final stands = await h.db.setCheckInReminders(
          clientId: p.client,
          connectionId: p.connection,
          on: on,
          at: at,
        );
        return stands.reminders;
      }

      expect(await say(on: false, at: later(1)), isTrue, reason: 'said before the last word, and late');
      final soon = DateTime.now().toUtc();
      expect(await say(on: false, at: soon), isFalse);
      expect(await say(on: true, at: soon.subtract(const Duration(seconds: 1))), isFalse);
      await become(p, .severed);
      await restart(p);
      await ask(p, schedule(p));
      expect(await say(on: true, at: soon), isFalse, reason: 'it was said of the coaching before');
      expect(await say(on: true, at: DateTime.now().toUtc()), isTrue);

      await expectLater(set(p.coach), refused<Forbidden>());
      await expectLater(set(await h.seedProfile()), refused<NotFound>());
      final none = await pair();
      await expectLater(set(none.client, of: none), refused<NotFound>());
    });
  });
}

class _Harness extends DatabaseTestBase;
