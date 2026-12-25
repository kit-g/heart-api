part of 'db.dart';

mixin _DayPlans on _DatabaseBase implements DayPlanService {
  @override
  Future<PlannedDayChanges> getDayPlans({required String userId, ChangeCursor? since, int limit = 100}) async {
    final rows = await _pool.execute(
      _dayPlanChanges.toSql(),
      parameters: {
        'userId': userId,
        'sinceXid': since?.xid,
        'sinceId': since?.id,
        'limit': limit,
        'budget': _dayPlansBudget,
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
      hasMore: (columns.first['candidates'] as int) > page.length,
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
  Future<PlannedDay?> removeDayPlan({
    required String userId,
    required String planId,
    DateTime? at,
    String? workoutId,
  }) async {
    final rows = await _pool.execute(
      _removeDayPlan.toSql(),
      parameters: {'id': planId, 'userId': userId, 'at': at?.toUtc(), 'workoutId': workoutId},
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => null,
      final row => PlannedDay.fromRow(row),
    };
  }

  @override
  Future<void> hideDayPlan({
    required String userId,
    required String planId,
    required bool hidden,
    DateTime? at,
  }) async {
    final rows = await _pool.execute(
      _hideDayPlan.toSql(),
      parameters: {'id': planId, 'userId': userId, 'hidden': hidden, 'at': at?.toUtc()},
    );
    if (rows.isEmpty) throw NotFound(type: 'Planned day', id: planId);
  }

  @override
  Future<({PlannedDaysSaved saved, Set<String> changed, String? connectionId})> saveCoachDayPlans({
    required String coachId,
    required String userId,
    required List<PlannedDay> plans,
  }) async {
    Future<List<Map<String, dynamic>>> save() async {
      final rows = await _pool.execute(
        _saveCoachDayPlans.toSql(),
        parameters: {
          'coachId': coachId,
          'userId': userId,
          'plans': jsonEncode([for (final plan in plans) plan.toMap()]),
        },
      );
      return [for (final row in rows) row.toColumnMap()];
    }

    var answers = await save();
    final changed = {
      for (final row in answers)
        if (row['changed'] == true) row['id'].toString(),
    };
    // the same plans sent twice at once: the other request has them by now
    if (answers.any((row) => row['refused'] == 'raced')) answers = await save();
    if (answers.firstOrNull?['allowed'] == false) throw _notCoaching;
    return (
      saved: PlannedDaysSaved(
        plans: [
          for (final row in answers)
            if (row['refused'] == null) PlannedDay.fromRow(row),
        ],
        refused: [
          for (final row in answers)
            if (row['refused'] case final String reason) (id: row['id'].toString(), reason: reason),
        ],
      ),
      changed: changed,
      connectionId: answers.firstOrNull?['connection_id']?.toString(),
    );
  }

  @override
  Future<({Map<String, String> refused, Set<String> exercises})> screenCoachDayPlans({
    required String coachId,
    required String userId,
    required List<String> planIds,
    required List<String> exerciseIds,
  }) async {
    final rows = await _pool.execute(
      _screenCoachDayPlans.toSql(),
      parameters: {'coachId': coachId, 'userId': userId, 'planIds': planIds, 'exerciseIds': exerciseIds},
    );
    return (
      refused: {
        for (final row in rows)
          if (row[1] case final String reason) row[0].toString(): reason,
      },
      exercises: {
        for (final row in rows)
          if (row[1] == null) row[0].toString(),
      },
    );
  }

  @override
  Future<Map<String, Map<String, dynamic>>> exercisesInBrief({
    required String userId,
    required List<String> ids,
  }) async {
    final rows = await _pool.execute(_exercisesInBrief.toSql(), parameters: {'userId': userId, 'ids': ids});
    return {
      for (final row in rows.map((row) => row.toColumnMap()))
        row['id'].toString(): {...row, 'id': row['id'].toString()},
    };
  }

  @override
  Future<PlannedDay?> removeCoachDayPlan({
    required String coachId,
    required String userId,
    required String planId,
    DateTime? at,
  }) async {
    final rows = await _pool.execute(
      _removeCoachDayPlan.toSql(),
      parameters: {'id': planId, 'coachId': coachId, 'userId': userId, 'at': at?.toUtc()},
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => null,
      final row => PlannedDay.fromRow(row),
    };
  }

  @override
  Future<ClientPlannedDays> getCoachDayPlans({
    required String coachId,
    required String userId,
    DateTime? from,
    DateTime? to,
    String? cursor,
    int limit = 30,
  }) async {
    String? date(DateTime? day) => day == null ? null : PlannedDay.dateOf(day);
    final rows = await _pool.execute(
      _coachDayPlans.toSql(),
      parameters: {
        'coachId': coachId,
        'userId': userId,
        'from': date(from),
        'to': date(to),
        'cursor': cursor,
        'limit': limit,
      },
    );
    final columns = rows.map((row) => row.toColumnMap()).toList();
    if (columns.first['forbidden'] == true) {
      throw const Forbidden(reason: 'You do not have permission to view these plans.');
    }
    final plans = [
      for (final row in columns)
        if (row['id'] != null)
          PlannedDay.fromRow({...row, 'template': withoutFiling((row['template'] as Map).cast<String, dynamic>())}),
    ];
    return ClientPlannedDays(
      plans: plans,
      cursor: (columns.first['candidates'] as int) > plans.length ? plans.last.id : null,
    );
  }

  Forbidden get _notCoaching => const Forbidden(reason: 'You can only plan for a client you are coaching.');
}
