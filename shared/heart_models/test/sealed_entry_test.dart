import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

const _entry = {
  'id': '019def00-0000-7000-8000-000000000001',
  'content': 'e1.key.sealed',
  'updatedAt': '2026-12-29T18:00:00.000Z',
};

void main() {
  group('SealedEntry (heart-api#564)', () {
    test('round-trips, content untouched', () {
      expect(SealedEntry.fromJson(_entry).toMap(), _entry);
    });

    test('a page sets aside an entry it can\'t read and keeps every removal', () {
      final broken = {..._entry, 'updatedAt': 'someday'};
      final page = SealedEntryChanges.fromJson({
        'entries': [_entry, broken],
        'deleted': [
          {'id': 'a', 'deletedAt': '2026-12-29T18:00:00.000Z'},
          {'id': 'b', 'deletedAt': 'whenever'},
        ],
        'cursor': 'c',
        'hasMore': true,
      });
      expect(page.entries.single.toMap(), _entry);
      expect(page.unread, [broken]);
      expect([for (final gone in page.deleted) gone.id], ['a', 'b']);
      expect((page.cursor, page.hasMore), ('c', true));
      expect(page.toMap()['entries'], [_entry, broken]);
    });
  });
}
