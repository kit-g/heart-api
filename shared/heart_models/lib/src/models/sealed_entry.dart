import 'misc.dart';
import 'tolerant.dart';

/// Something a person logs about their body, as ciphertext only their own
/// devices can open (heart-api#564). What kind of entry it is, its date and its
/// value are all inside [content].
class SealedEntry implements Model {
  /// The lengths [content] comes in, in characters, whatever it holds: a length
  /// of its own would give away how much an entry says.
  static const lengths = [512, 1024, 2048, 4096, 8192, 16384];

  final String id;
  final String content;

  /// When it was last changed, by the device that changed it. The later of two
  /// changes stands.
  final DateTime updatedAt;

  const new({required this.id, required this.content, required this.updatedAt});

  factory fromJson(Map json) {
    return SealedEntry(
      id: json['id'] as String,
      content: json['content'] as String,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  factory fromRow(Map row) {
    return SealedEntry(
      id: row['id'].toString(),
      content: row['content'] as String,
      updatedAt: row['updated_at'] as DateTime,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'content': content,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }
}

/// An entry taken away since the cursor a page was asked from.
typedef RemovedEntry = ({String id, DateTime deletedAt});

/// One page of the user's entries that changed since a cursor, each whole as it
/// stands now, and those taken away, oldest change first (heart-api#564). From
/// the beginning it is every entry there is.
class SealedEntryChanges implements Model {
  final List<SealedEntry> entries;

  /// The entries this build could not read, as they arrived.
  final List<Map> unread;

  final List<RemovedEntry> deleted;

  /// Opaque: passed back as the next page's `since`. Null while there has never
  /// been anything to report.
  final String? cursor;

  /// True when this page was cut short: ask again from [cursor] straight away.
  final bool hasMore;

  const new({
    required this.entries,
    this.unread = const [],
    required this.deleted,
    this.cursor,
    required this.hasMore,
  });

  factory fromJson(Map json) {
    final read = readEach(switch (json['entries']) {
      final List list => list,
      _ => const [],
    }, SealedEntry.fromJson);
    return SealedEntryChanges(
      entries: read.items,
      unread: read.unread,
      deleted: [
        if (json['deleted'] case final List deleted)
          for (final gone in deleted)
            // a removal is its id: a time this build can't read is no reason to keep the entry
            if (gone case {'id': final String id})
              (
                id: id,
                deletedAt:
                    switch (gone['deletedAt']) {
                      final String at => DateTime.tryParse(at),
                      _ => null,
                    } ??
                    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
              ),
      ],
      cursor: switch (json['cursor']) {
        final String cursor => cursor,
        _ => null,
      },
      hasMore: json['hasMore'] == true,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'entries': [for (final entry in entries) entry.toMap(), ...unread],
      'deleted': [
        for (final (:id, :deletedAt) in deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?cursor,
      'hasMore': hasMore,
    };
  }
}
