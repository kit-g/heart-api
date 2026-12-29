@Tags(['db'])
library;

import 'package:heart/db/db.dart' show apiExceptionForDbError;
import 'package:heart/models/changes.dart';
import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Integration coverage of the `SealedEntryService` query strings (heart-api#564).
/// Tagged `db`.
void main() {
  final h = _Harness();

  setUpAll(h.setupDatabase);
  tearDownAll(h.teardownDatabase);

  final noon = DateTime.utc(2026, 10, 14, 12);
  DateTime later(int hours) => noon.add(Duration(hours: hours));

  SealedEntry entry({String? id, String fill = 'A', int length = 512, DateTime? at}) {
    return SealedEntry(id: id ?? uuidV7(), content: fill * length, updatedAt: at ?? noon);
  }

  Future<(SealedEntry?, bool)> save(String userId, SealedEntry entry) {
    return h.db.saveSealedEntry(userId: userId, entry: entry);
  }

  Future<SealedEntry?> remove(String userId, String id, [DateTime? at]) {
    return h.db.removeSealedEntry(userId: userId, entryId: id, at: at);
  }

  /// Waits until the feed can show everything written so far: it holds back what
  /// is newer than the oldest open transaction, and the other suites run theirs
  /// in parallel against the same database.
  Future<void> settled(String userId) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final waiting = await h.exec(
        '''
        SELECT 1 FROM sealed_entries
        WHERE user_id = @userId AND changed_xid >= pg_snapshot_xmin(pg_current_snapshot())
        ''',
        {'userId': userId},
      );
      if (waiting.isEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<SealedEntryChanges> since(String userId, [String? cursor, int limit = 100]) async {
    await settled(userId);
    return h.db.getSealedEntries(
      userId: userId,
      since: cursor == null ? null : ChangeCursor.parse(cursor),
      limit: limit,
    );
  }

  test('stored as sent, once, and read back by its owner alone', () async {
    final userId = await h.seedProfile();
    final sent = entry();

    final (stored, isNew) = await save(userId, sent);
    final (again, againNew) = await save(userId, sent);

    expect((isNew, againNew), (true, false));
    expect(stored!.toMap(), sent.toMap());
    expect(again!.toMap(), sent.toMap());
    expect((await since(userId)).entries.single.toMap(), sent.toMap());

    final stranger = await h.seedProfile();
    expect((await since(stranger)).entries, isEmpty);
    expect((await since(stranger)).cursor, isNull);
    await expectLater(
      save(stranger, sent),
      throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
    );
    expect(await remove(stranger, sent.id), isNull);
    expect((await since(userId)).entries, hasLength(1));
  });

  test('the later change stands, and the device that lost is sent it again', () async {
    final userId = await h.seedProfile();
    final first = entry();
    await save(userId, first);
    final edited = entry(id: first.id, fill: 'B', at: later(1));
    expect((await save(userId, edited)).$1!.toMap(), edited.toMap());
    final seen = (await since(userId)).cursor;

    expect((await save(userId, first)).$1!.toMap(), edited.toMap());
    expect((await since(userId, seen)).entries.single.toMap(), edited.toMap());
  });

  test('a removal empties the row and reaches every device, one without a cursor too', () async {
    final userId = await h.seedProfile();
    final kept = entry();
    final gone = entry();
    await save(userId, kept);
    await save(userId, gone);
    final seen = (await since(userId)).cursor;

    expect(await remove(userId, gone.id, later(1)), isNull);

    final changes = await since(userId, seen);
    expect(changes.entries, isEmpty);
    expect(changes.deleted, [(id: gone.id, deletedAt: later(1))]);
    final fresh = await since(userId);
    expect([for (final entry in fresh.entries) entry.id], [kept.id]);
    expect(fresh.deleted, [(id: gone.id, deletedAt: later(1))], reason: 'it may hold the entry and have no cursor');
    final rows = await h.exec('SELECT content FROM sealed_entries WHERE id = @id::uuid', {'id': gone.id});
    expect(rows.single.single, isNull);
  });

  test('a removal and a change are settled by which was later', () async {
    final userId = await h.seedProfile();
    final edited = entry(at: later(1));
    await save(userId, edited);

    expect((await remove(userId, edited.id, noon))!.toMap(), edited.toMap(), reason: 'edited after the removal');

    await remove(userId, edited.id, later(2));
    expect((await save(userId, edited)).$1, isNull, reason: 'removed after the edit');

    final revived = entry(id: edited.id, fill: 'B', at: later(3));
    final (stands, isNew) = await save(userId, revived);
    expect(stands!.toMap(), revived.toMap());
    expect(isNew, isFalse);
    expect((await since(userId)).deleted, isEmpty);
  });

  test('a change between two removals stays lost, whichever arrives first', () async {
    final userId = await h.seedProfile();
    final first = entry();
    await save(userId, first);
    await remove(userId, first.id, later(1));
    await remove(userId, first.id, later(3));
    expect((await save(userId, entry(id: first.id, at: later(2)))).$1, isNull);
  });

  test('a removal that arrives before its entry still removes it', () async {
    final userId = await h.seedProfile();
    final late = entry();
    expect(await remove(userId, late.id, later(1)), isNull);
    expect((await save(userId, late)).$1, isNull);
    expect((await since(userId)).entries, isEmpty);
  });

  test('at the same time a removal stands over a change, and the first change over the next', () async {
    final userId = await h.seedProfile();
    final first = entry();
    await save(userId, first);
    expect((await save(userId, entry(id: first.id, fill: 'B'))).$1!.toMap(), first.toMap());
    expect(await remove(userId, first.id, noon), isNull);
    expect((await save(userId, first)).$1, isNull);
  });

  test('a clock running ahead is held to the server\'s, and its change sent again is no newer', () async {
    final userId = await h.seedProfile();
    final ahead = entry(at: DateTime.now().toUtc().add(const Duration(days: 400)));

    final (stored, _) = await save(userId, ahead);
    expect(stored!.updatedAt.isBefore(DateTime.now().toUtc().add(const Duration(minutes: 5))), isTrue);
    await remove(userId, ahead.id);

    expect((await save(userId, ahead)).$1, isNull);
    final next = entry(id: ahead.id, at: ahead.updatedAt.add(const Duration(seconds: 1)));
    expect((await save(userId, next)).$1, isNotNull, reason: 'a new change is not a replay');
  });

  test('pages follow one another without a gap or a repeat', () async {
    final userId = await h.seedProfile();
    final sent = [for (var i = 0; i < 5; i++) entry()];
    for (final each in sent) {
      await save(userId, each);
    }
    final read = <String>[];
    String? cursor;
    for (var more = true; more;) {
      final page = await since(userId, cursor, 2);
      read.addAll([for (final entry in page.entries) entry.id]);
      (cursor, more) = (page.cursor, page.hasMore);
    }
    expect(read, [for (final each in sent) each.id]);
  });

  test('a page stops short of what a response can carry', () async {
    final userId = await h.seedProfile();
    await h.exec(
      '''
      INSERT INTO sealed_entries (id, user_id, content, updated_at)
      SELECT uuidv7(), @userId, repeat('A', 16384), now() FROM generate_series(1, 200)
      ''',
      {'userId': userId},
    );
    final first = await since(userId, null, 1000);
    expect((first.entries.length, first.hasMore), (192, true));
    final rest = await since(userId, first.cursor, 1000);
    expect((rest.entries.length, rest.hasMore), (8, false));
  });

  test('a cursor from another cluster is stale', () async {
    final userId = await h.seedProfile();
    await expectLater(
      since(userId, ChangeCursor(xid: '18446744073709551000', id: uuidV7()).toString()),
      throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'stale_cursor')),
    );
  });

  test('the account summary counts the entries that stand', () async {
    final userId = await h.seedProfile();
    final kept = entry();
    final gone = entry();
    await save(userId, kept);
    await save(userId, gone);
    await remove(userId, gone.id);
    final summary = await h.db.getAccountSummary(userId);
    expect((summary[.sealedEntries].count, summary[.sealedEntries].latestId), (1, kept.id));
  });

  test('past the cap nothing is added, a removed entry included, and one that stands still changes', () async {
    final userId = await h.seedProfile();
    final first = entry();
    final gone = entry();
    await save(userId, first);
    await save(userId, gone);
    await remove(userId, gone.id, later(1));
    await h.exec(
      '''
      INSERT INTO sealed_entries (id, user_id, content, updated_at)
      SELECT uuidv7(), @userId, repeat('A', 512), now() FROM generate_series(1, 49999)
      ''',
      {'userId': userId},
    );
    final refused = throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'entry_limit'));
    await expectLater(save(userId, entry()), refused);
    await expectLater(save(userId, entry(id: gone.id, at: later(2))), refused);
    expect((await save(userId, gone)).$1, isNull, reason: 'it lost to the removal, and adds nothing');
    final edited = entry(id: first.id, fill: 'B', at: later(1));
    expect((await save(userId, edited)).$1!.toMap(), edited.toMap());
  });

  test('a date no column can hold is the caller\'s mistake', () async {
    final userId = await h.seedProfile();
    Object? error;
    try {
      await save(userId, entry(at: DateTime.utc(-5000)));
    } catch (e) {
      error = e;
    }
    expect(apiExceptionForDbError(error!), isA<BadRequest>().having((e) => e.code, 'code', 'invalid_date'));
  });
}

class _Harness extends DatabaseTestBase;
