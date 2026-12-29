part of 'db.dart';

mixin _SealedEntries on _DatabaseBase implements SealedEntryService {
  @override
  Future<SealedEntryChanges> getSealedEntries({required String userId, ChangeCursor? since, int limit = 100}) async {
    final rows = await _pool.execute(
      _sealedEntryChanges.toSql(),
      parameters: {
        'userId': userId,
        'sinceXid': since?.xid,
        'sinceId': since?.id,
        'limit': limit,
        'budget': _sealedEntriesBudget,
      },
    );
    final columns = rows.map((row) => row.toColumnMap()).toList();
    if (columns.first['stale'] == true) {
      throw const BadRequest(
        code: 'stale_cursor',
        reason: 'this cursor is from before the database moved; start again without since',
      );
    }
    // the check's row stands alone when there's nothing to report
    final page = [
      for (final row in columns)
        if (row['id'] != null) row,
    ];
    return SealedEntryChanges(
      entries: [
        for (final row in page)
          if (row['removed_at'] == null) SealedEntry.fromRow(row),
      ],
      deleted: [
        for (final row in page)
          if (row['removed_at'] case final DateTime at) (id: row['id'].toString(), deletedAt: at),
      ],
      cursor: switch (page.lastOrNull) {
        final Map<String, dynamic> last => ChangeCursor(xid: last['xid'] as String, id: last['id'].toString()),
        null => since,
      }?.toString(),
      hasMore: (columns.first['candidates'] as int) > page.length,
    );
  }

  @override
  Future<(SealedEntry?, bool created)> saveSealedEntry({required String userId, required SealedEntry entry}) async {
    final rows = await _pool.execute(
      _saveSealedEntry.toSql(),
      parameters: {
        'id': entry.id,
        'userId': userId,
        'content': entry.content,
        'at': entry.updatedAt.toUtc(),
      },
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => throw const BadRequest(code: 'entry_limit', reason: 'you can keep at most $_maxSealedEntries entries'),
      {'taken': true} => throw _idTaken,
      {'removed_at': DateTime _} => (null, false),
      final row => (SealedEntry.fromRow(row), row['created'] as bool),
    };
  }

  @override
  Future<SealedEntry?> removeSealedEntry({required String userId, required String entryId, DateTime? at}) async {
    final rows = await _pool.execute(
      _removeSealedEntry.toSql(),
      parameters: {'id': entryId, 'userId': userId, 'at': at?.toUtc()},
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => null,
      final row => SealedEntry.fromRow(row),
    };
  }
}
