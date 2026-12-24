part of 'db.dart';

mixin _DayPlans on _DatabaseBase implements DayPlanService {
  @override
  Future<PlannedDayChanges> getDayPlans({required String userId, ChangeCursor? since, int limit = 100}) async {
    final rows = await _pool.execute(
      _dayPlanChanges.toSql(),
      // one extra row so hasMore is authoritative without a second query
      parameters: {'userId': userId, 'sinceXid': since?.xid, 'sinceId': since?.id, 'limit': limit + 1},
    );
    final columns = rows.map((row) => row.toColumnMap()).toList();
    if (columns.first['stale'] == true) {
      throw const BadRequest(
        code: 'stale_cursor',
        reason: 'this cursor is from before the database moved; start again without since',
      );
    }
    // the check's row stands alone when there's nothing to report
    final changes = [
      for (final row in columns)
        if (row['id'] != null) row,
    ];
    final page = changes.take(limit).toList();
    return PlannedDayChanges(
      plans: [
        for (final row in page)
          if (row['removed_at'] == null) PlannedDay.fromRow(row),
      ],
      deleted: [
        for (final row in page)
          if (row['removed_at'] case final DateTime at) (id: row['id'].toString(), deletedAt: at),
      ],
      cursor: switch (page.lastOrNull) {
        final Map<String, dynamic> last => ChangeCursor(xid: last['xid'] as String, id: last['id'].toString()),
        null => since,
      }?.toString(),
      hasMore: changes.length > limit,
    );
  }

  @override
  Future<(PlannedDay?, bool created)> saveDayPlan({required String userId, required PlannedDay plan}) async {
    final json = plan.toMap();
    final rows = await _pool.execute(
      _saveDayPlan.toSql(),
      parameters: {
        'id': plan.id,
        'userId': userId,
        'day': json['day'],
        'templateId': plan.templateId,
        'template': jsonEncode(json['template']),
        'at': plan.updatedAt.toUtc(),
      },
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => throw const BadRequest(code: 'plan_limit', reason: 'you can keep at most $_maxDayPlans planned days'),
      {'taken': true} => throw _idTaken,
      {'removed_at': DateTime _} => (null, false),
      final row => (PlannedDay.fromRow(row), row['created'] as bool),
    };
  }

  @override
  Future<void> removeDayPlan({required String userId, required String planId, DateTime? at}) async {
    await _pool.execute(
      _removeDayPlan.toSql(),
      parameters: {'id': planId, 'userId': userId, 'at': at?.toUtc()},
    );
  }
}
