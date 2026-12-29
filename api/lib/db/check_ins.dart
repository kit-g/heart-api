part of 'db.dart';

final _checkInLogger = logging.Logger('check_ins');

mixin _CheckIns on _DatabaseBase implements CheckInService {
  @override
  Future<CheckInSchedules> getCheckInSchedules(String userId) async {
    return CheckInSchedules(schedules: await _schedules(userId));
  }

  /// The schedule in [row] with its dates, which a write can't count, as it stands now.
  Future<CheckInSchedule> _withDates(String userId, Map<String, dynamic> row) async {
    final read = await _schedules(userId, connectionId: row['connection_id'].toString());
    return read.firstOrNull ?? .fromRow(row);
  }

  Future<List<CheckInSchedule>> _schedules(String userId, {String? connectionId}) async {
    final rows = await _pool.execute(
      _checkInSchedules.toSql(),
      parameters: {'userId': userId, 'connectionId': connectionId},
    );
    return [
      for (final row in rows.map((row) => row.toColumnMap()))
        CheckInSchedule.fromRow(
          row,
          due: _due(row),
        ),
    ];
  }

  /// The latest dates of the schedule in [row], which has [_checkInDates].
  static List<DueCheckIn> _due(Map<String, dynamic> row) {
    return latestDue(
      every: .fromString(row['every'] as String),
      startsOn: row['starts_on'] as DateTime,
      askedSince: row['asked_since'] as DateTime,
      pauses: [
        for (final pause in (row['pauses'] as List).cast<Map>())
          (
            from: DateTime.parse(pause['from'] as String),
            to: switch (pause['to']) {
              final String at => DateTime.parse(at),
              _ => null,
            },
          ),
      ],
      answered: [
        for (final each in (row['answered'] as List).cast<Map>())
          (
            dueOn: DateTime.parse(each['dueOn'] as String),
            checkInId: each['checkInId'] as String,
            sentAt: DateTime.parse(each['sentAt'] as String),
          ),
      ],
      now: DateTime.now(),
    );
  }

  @override
  Future<(CheckInSchedule?, bool created)> saveCheckInSchedule({
    required String coachId,
    required CheckInSchedule schedule,
  }) async {
    final rows = await _pool.execute(
      _saveCheckInSchedule.toSql(),
      parameters: {
        'userId': coachId,
        'connectionId': schedule.connectionId,
        'every': schedule.every.value,
        'startsOn': PlannedDay.dateOf(schedule.startsOn),
        'content': schedule.content,
        'at': schedule.updatedAt.toUtc(),
      },
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => throw NotFound(type: 'Connection', id: schedule.connectionId),
      {'forbidden': true} => throw const Forbidden(reason: 'You can only ask a client you are coaching for check-ins.'),
      {'removed_at': DateTime _} => (null, false),
      final row => (await _withDates(coachId, row), row['created'] as bool),
    };
  }

  @override
  Future<CheckInSchedule?> removeCheckInSchedule({
    required String coachId,
    required String connectionId,
    DateTime? at,
  }) async {
    final rows = await _pool.execute(
      _removeCheckInSchedule.toSql(),
      parameters: {'userId': coachId, 'connectionId': connectionId, 'at': at?.toUtc()},
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => throw NotFound(type: 'Connection', id: connectionId),
      {'forbidden': true} => throw const Forbidden(reason: 'Only the coach stops a schedule.'),
      {'connection_id': null} => null,
      final row => await _withDates(coachId, row),
    };
  }

  @override
  Future<({CheckIn? checkIn, bool created, bool arrived, String coachId})> saveCheckIn(CheckIn checkIn) async {
    final rows = await _pool.execute(
      _saveCheckIn.toSql(),
      parameters: {
        'id': checkIn.id,
        'userId': checkIn.clientId,
        'connectionId': checkIn.connectionId,
        'dueOn': switch (checkIn.dueOn) {
          final DateTime day => PlannedDay.dateOf(day),
          null => null,
        },
        'content': checkIn.content,
        'at': checkIn.updatedAt.toUtc(),
      },
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => throw NotFound(type: 'Connection', id: checkIn.connectionId),
      {'forbidden': true} => throw const Forbidden(
        reason: 'You can only send a check-in to a coach you train with now.',
      ),
      {'taken': true} => throw _idTaken,
      {'id': null} => throw const BadRequest(
        code: 'check_in_limit',
        reason: 'one coach can be sent at most $_maxCheckIns check-ins',
      ),
      {'removed_at': DateTime _, 'coach_id': final String coachId} => (
        checkIn: null,
        created: false,
        arrived: false,
        coachId: coachId,
      ),
      final row => (
        checkIn: CheckIn.fromRow(row),
        created: row['created'] as bool,
        arrived: row['arrived'] == true,
        coachId: row['coach_id'] as String,
      ),
    };
  }

  @override
  Future<CheckIn?> removeCheckIn({required String clientId, required String checkInId, DateTime? at}) async {
    final rows = await _pool.execute(
      _removeCheckIn.toSql(),
      parameters: {'id': checkInId, 'userId': clientId, 'at': at?.toUtc()},
    );
    return switch (rows.firstOrNull?.toColumnMap()) {
      null => null,
      final row => CheckIn.fromRow(row),
    };
  }

  @override
  Future<CheckInChanges> getCheckIns({
    required String userId,
    required String connectionId,
    ChangeCursor? since,
    int limit = 100,
  }) async {
    final rows = await _pool.execute(
      _checkInChanges.toSql(),
      parameters: {
        'userId': userId,
        'connectionId': connectionId,
        'sinceXid': since?.xid,
        'sinceId': since?.id,
        'limit': limit,
        'budget': _checkInsBudget,
      },
    );
    final columns = rows.map((row) => row.toColumnMap()).toList();
    switch (columns.firstOrNull) {
      case null:
        throw NotFound(type: 'Connection', id: connectionId);
      case {'forbidden': true}:
        throw const Forbidden(reason: 'You do not have permission to view these check-ins.');
      case {'stale': true}:
        throw const BadRequest(
          code: 'stale_cursor',
          reason: 'this cursor is from before the database moved; start again without since',
        );
    }
    // the connection's row stands alone when there's nothing to report
    final page = [
      for (final row in columns)
        if (row['id'] != null) row,
    ];
    return CheckInChanges(
      checkIns: [
        for (final row in page)
          if (row['removed_at'] == null) CheckIn.fromRow(row),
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
  Future<CheckInSchedule> setCheckInReminders({
    required String clientId,
    required String connectionId,
    required bool on,
    DateTime? at,
  }) async {
    final rows = await _pool.execute(
      _setCheckInReminders.toSql(),
      parameters: {'userId': clientId, 'connectionId': connectionId, 'on': on, 'at': at?.toUtc()},
    );
    switch (rows.firstOrNull?.toColumnMap()) {
      case null:
        throw NotFound(type: 'Connection', id: connectionId);
      case {'forbidden': true}:
        throw const Forbidden(reason: 'Only the client says whether they are reminded.');
    }
    final stands = await _schedules(clientId, connectionId: connectionId);
    return stands.firstOrNull ?? (throw NotFound(type: 'Schedule', id: connectionId));
  }

  @override
  Future<List<CheckInReminder>> dueCheckInReminders({required int fromHour, required int toHour}) async {
    final rows = await _pool.execute(
      _remindableCheckIns.toSql(),
      parameters: {'fromHour': fromHour, 'toHour': toHour},
    );
    return [
      for (final row in rows.map((row) => row.toColumnMap())) ?_reminder(row),
    ];
  }

  /// What the client in [row] is to be reminded of today, if anything. A schedule this
  /// build can't read, such as one with a newer cadence, costs its own client the
  /// reminder and nobody else.
  static CheckInReminder? _reminder(Map<String, dynamic> row) {
    final connectionId = row['connection_id'].toString();
    try {
      final today = row['today'] as DateTime;
      final dueOn = toRemindOf(
        _due(row),
        today: today,
        askedSince: row['asked_since'] as DateTime,
        utcOffset: Duration(minutes: row['utc_offset_minutes'] as int),
      );
      return switch (dueOn) {
        null => null,
        final dueOn => (
          clientId: row['client_id'] as String,
          coachId: row['coach_id'] as String,
          connectionId: connectionId,
          dueOn: dueOn,
          today: today,
        ),
      };
    } on ArgumentError catch (error, stack) {
      _checkInLogger.warning('could not count the dates of the schedule on $connectionId', error, stack);
      return null;
    }
  }

  @override
  Future<List<CheckInReminder>> claimCheckInReminders(List<CheckInReminder> due) async {
    if (due.isEmpty) return const [];
    final rows = await _pool.execute(
      _claimCheckInReminders.toSql(),
      parameters: {
        'connectionIds': [for (final each in due) each.connectionId],
        'days': [for (final each in due) PlannedDay.dateOf(each.today)],
        'dueOn': [for (final each in due) PlannedDay.dateOf(each.dueOn)],
      },
    );
    final claimed = {for (final row in rows) row[0].toString()};
    return [
      for (final each in due)
        if (claimed.contains(each.connectionId)) each,
    ];
  }
}
