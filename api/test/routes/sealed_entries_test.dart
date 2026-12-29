import 'dart:convert';
import 'dart:math';

import 'package:heart/models/changes.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../helpers/app_harness.dart';

const _id = '019def00-0000-7000-8000-000000000060';
const _header = 'n1.019def00-0000-7000-8000-000000000061.';

/// What a device would send: a header, then [length] less it of base64 over bytes that
/// look random. Seeded, so the same every time.
String _content([int length = 512]) {
  final random = Random(length);
  final bytes = [for (var i = 0; i < length; i++) random.nextInt(256)];
  return '$_header${base64.encode(bytes)}'.substring(0, length);
}

Map<String, dynamic> _body([Map<String, dynamic> more = const {}]) {
  return {'content': _content(), 'updatedAt': '2026-12-29T18:00:00.000Z', ...more};
}

void main() {
  late AppHarness app;

  setUp(() async => app = await AppHarness.start());
  tearDown(() => app.stop());

  void stands(SealedEntry? Function(SealedEntry sent) entry, {bool created = false}) {
    when(
      app.db.saveSealedEntry(userId: anyNamed('userId'), entry: anyNamed('entry')),
    ).thenAnswer((i) async => (entry(i.namedArguments[#entry] as SealedEntry), created));
  }

  test('a new entry is 201 and comes back as it was sent, a replay of it 200', () async {
    stands((sent) => sent, created: true);
    final created = await app.send('PUT', '/sealed-entries/$_id', body: _body());
    expect(created.status, 201);
    expect(jsonDecode(created.body), {'id': _id, ..._body()});

    stands((sent) => sent);
    expect((await app.send('PUT', '/sealed-entries/$_id', body: _body())).status, 200);
  });

  test('an entry removed since is 409 entry_removed', () async {
    stands((_) => null);
    final res = await app.send('PUT', '/sealed-entries/$_id', body: _body());
    expect(res.status, 409);
    expect(jsonDecode(res.body), containsPair('code', 'entry_removed'));
  });

  test('sealed text of every length a device pads to is taken, in either base64', () async {
    stands((sent) => sent);
    for (final content in [
      for (final length in SealedEntry.lengths) _content(length),
      base64.encode([for (var i = 0; i < 384; i++) i % 256]),
      base64Url.encode([for (var i = 0; i < 384; i++) 255 - i % 256]),
      '$_header${base64.encode([for (var i = 0; i < 352; i++) i % 256])}',
    ]) {
      final res = await app.send('PUT', '/sealed-entries/$_id', body: _body({'content': content}));
      expect(res.status, 200, reason: '${content.length}');
    }
  });

  test('what is plainly not sealed is 400 not_sealed, and is not repeated', () async {
    stands((sent) => sent);
    for (final (content, why) in <(Object?, String)>[
      (null, 'nothing'),
      ('', 'an empty text'),
      ('63.2', 'a bare number'),
      (63.2, 'one that is no text'),
      ({'kind': 'waist', 'value': 71}, 'an object'),
      (jsonEncode({'kind': 'waist', 'value': 71}).padRight(512), 'an object as text'),
      ('waist 71 cm '.padRight(512, 'waist 71 cm '), 'words'),
      ('waist.71.'.padRight(512, '.'), 'dots for padding'),
      ('63.2'.padRight(512, '0'), 'a number padded with zeros'),
      ('waist.71.${_content(503)}'.substring(0, 512), 'words in front of sealed text'),
      (base64.encode(utf8.encode(jsonEncode({'kind': 'waist', 'value': 71}).padRight(384))), 'an object in base64'),
      ('${_content(511)}\n', 'a line end'),
      (_content(511), 'a length nobody pads to'),
      (_content(32768), 'more than an entry may hold'),
    ]) {
      final res = await app.send('PUT', '/sealed-entries/$_id', body: _body({'content': content}));
      expect(res.status, 400, reason: why);
      expect(jsonDecode(res.body), containsPair('code', 'not_sealed'), reason: why);
      expect(res.body, isNot(contains('71')), reason: why);
    }
    verifyNever(app.db.saveSealedEntry(userId: anyNamed('userId'), entry: anyNamed('entry')));
  });

  test('anything beside the sealed text is refused, but for the id again', () async {
    stands((sent) => sent);
    for (final (more, code) in [
      ({'bodyWeight': 63.2}, 'health_data'),
      ({'kind': 'waist', 'value': 71}, 'not_sealed'),
      ({'id': 'waist 71'}, 'not_sealed'),
    ]) {
      final res = await app.send('PUT', '/sealed-entries/$_id', body: _body(more));
      expect(res.status, 400);
      expect(jsonDecode(res.body), containsPair('code', code));
    }
    expect((await app.send('PUT', '/sealed-entries/$_id', body: _body({'id': _id}))).status, 200);
  });

  test('an entry has a v7 id and the time it changed', () async {
    expect((await app.send('PUT', '/sealed-entries/nope', body: _body())).status, 400);
    expect((await app.send('PUT', '/sealed-entries/$_id', body: _body({'updatedAt': null}))).status, 400);
  });

  test('a removal carries when the device made it', () async {
    when(
      app.db.removeSealedEntry(userId: anyNamed('userId'), entryId: anyNamed('entryId'), at: anyNamed('at')),
    ).thenAnswer((_) async => null);

    expect((await app.send('DELETE', '/sealed-entries/$_id?at=2026-12-29T18:00:00Z')).status, 204);
    expect((await app.send('DELETE', '/sealed-entries/$_id')).status, 204);
    expect((await app.send('DELETE', '/sealed-entries/$_id?at=earlier')).status, 400);
    expect((await app.send('DELETE', '/sealed-entries/nope')).status, 400);
    verifyInOrder([
      app.db.removeSealedEntry(userId: anyNamed('userId'), entryId: _id, at: DateTime.utc(2026, 12, 29, 18)),
      app.db.removeSealedEntry(userId: anyNamed('userId'), entryId: _id),
    ]);
  });

  test('a removal made before the last change answers the entry that stands', () async {
    final entry = SealedEntry.fromJson({'id': _id, ..._body()});
    when(
      app.db.removeSealedEntry(userId: anyNamed('userId'), entryId: anyNamed('entryId'), at: anyNamed('at')),
    ).thenAnswer((_) async => entry);
    final res = await app.send('DELETE', '/sealed-entries/$_id?at=2026-12-29T17:00:00Z');
    expect(res.status, 200);
    expect(jsonDecode(res.body), entry.toMap());
  });

  test('a page answers what changed and what went, up to a thousand at once', () async {
    when(
      app.db.getSealedEntries(userId: anyNamed('userId'), since: anyNamed('since'), limit: anyNamed('limit')),
    ).thenAnswer(
      (_) async => SealedEntryChanges(
        entries: [
          SealedEntry.fromJson({'id': _id, ..._body()}),
        ],
        deleted: [(id: _id, deletedAt: DateTime.utc(2026, 12, 29))],
        cursor: 'c',
        hasMore: false,
      ),
    );
    const cursor = ChangeCursor(xid: '7', id: _id);
    final res = await app.send('GET', '/sealed-entries?limit=1000&since=$cursor');
    expect(res.status, 200);
    expect(jsonDecode(res.body), {
      'entries': [
        {'id': _id, ..._body()},
      ],
      'deleted': [
        {'id': _id, 'deletedAt': '2026-12-29T00:00:00.000Z'},
      ],
      'cursor': 'c',
      'hasMore': false,
    });
    verify(app.db.getSealedEntries(userId: anyNamed('userId'), since: anyNamed('since'), limit: 1000)).called(1);
    expect((await app.send('GET', '/sealed-entries?since=nonsense')).status, 400);
  });
}
