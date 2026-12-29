part of 'inputs.dart';

/// `PUT /connections/:connectionId/check-in-schedule`: `{every, startsOn, content,
/// updatedAt}`, and what else a schedule is read with if the device sends it whole. What
/// it asks for is in `content`, and nowhere else.
class CheckInScheduleIn {
  static const _fields = {'connectionId', 'every', 'startsOn', 'content', 'updatedAt', 'due'};

  final CheckInSchedule schedule;

  const new _(this.schedule);

  static Future<CheckInScheduleIn> fromRequest(Request req) async {
    final json = _besideSealed(await req.json(), _fields);
    _asKnown(json, 'connectionId', req.connectionIdInPath);
    if (json.containsKey('due') && !_isDue(json['due'])) {
      throw const BadRequest(code: 'not_sealed', reason: 'due is not as it was read');
    }
    return CheckInScheduleIn._(
      CheckInSchedule(
        connectionId: req.connectionIdInPath,
        every: _cadence(json['every']),
        startsOn: _calendarDay(json['startsOn'], 'startsOn'),
        content: _sealed(json, lengths: CheckInSchedule.lengths),
        updatedAt: json.timestamp('updatedAt'),
      ),
    );
  }

  /// Whether [value] is a schedule's `due` as the server writes it. Nothing is done with
  /// it: the server counts the dates.
  static bool _isDue(Object? value) {
    const fields = {'dueOn', 'checkInId', 'sentAt'};
    bool isDate(Object? value) => value is String && DateTime.tryParse(value) != null;
    return switch (value) {
      final List dates => dates.every(
        (each) =>
            each is Map &&
            fields.containsAll(each.keys) &&
            isDate(each['dueOn']) &&
            (!each.containsKey('sentAt') || isDate(each['sentAt'])) &&
            switch (each['checkInId']) {
              null => !each.containsKey('checkInId'),
              final String id => isUuidV7(id),
              _ => false,
            },
      ),
      _ => false,
    };
  }

  /// Not `parsed`, which repeats what was sent.
  static CheckInCadence _cadence(Object? value) {
    for (final cadence in CheckInCadence.values) {
      if (cadence.value == value) return cadence;
    }
    throw BadRequest(
      reason: 'every must be one of ${[for (final each in CheckInCadence.values) each.value].join(', ')}',
    );
  }
}

/// `PUT /connections/:connectionId/check-in-schedule/reminders`: `{on, at?}`, and when
/// the device says it was said.
class CheckInRemindersIn {
  final String connectionId;
  final bool on;
  final DateTime? at;

  const new _(this.connectionId, this.on, this.at);

  static Future<CheckInRemindersIn> fromRequest(Request req) async {
    final json = await req.json();
    final on = switch (json) {
      {'on': final bool on} => on,
      _ => throw const BadRequest(reason: 'on must be true or false'),
    };
    return CheckInRemindersIn._(req.connectionIdInPath, on, json.dateOrNull('at'));
  }
}

/// `PUT /check-ins/:checkInId`: `{connectionId, dueOn?, content, updatedAt}`, and what
/// else a check-in is read with if the device sends it whole. `dueOn` is left out when
/// nobody asked.
class CheckInIn {
  static const _fields = {'id', 'connectionId', 'clientId', 'dueOn', 'content', 'sentAt', 'updatedAt'};

  final CheckIn checkIn;

  const new _(this.checkIn);

  static Future<CheckInIn> fromRequest(Request req, {required String id}) async {
    final json = _besideSealed(await req.json(), _fields);
    _asKnown(json, 'id', id);
    _asKnown(json, 'clientId', req.userId);
    json.dateOrNull('sentAt');
    final at = json.timestamp('updatedAt');
    return CheckInIn._(
      CheckIn(
        id: _checkInId(id),
        connectionId: switch (json['connectionId']) {
          final String id when isUuidV7(id) => id,
          _ => throw const BadRequest(reason: 'connectionId must be a UUIDv7'),
        },
        clientId: req.userId,
        dueOn: switch (json['dueOn']) {
          null => null,
          final day => _calendarDay(day, 'dueOn'),
        },
        content: _sealed(json),
        sentAt: at,
        updatedAt: at,
      ),
    );
  }
}

/// `DELETE /check-ins/:checkInId?at=`: when the device took it back, now without one.
class CheckInRemoveIn {
  final String id;
  final DateTime? at;

  const new _(this.id, this.at);

  static CheckInRemoveIn fromRequest(Request req, {required String id}) {
    return CheckInRemoveIn._(_checkInId(id), _removedAt(req));
  }
}

/// `DELETE /connections/:connectionId/check-in-schedule?at=`.
class CheckInScheduleRemoveIn {
  final String connectionId;
  final DateTime? at;

  const new _(this.connectionId, this.at);

  static CheckInScheduleRemoveIn fromRequest(Request req) {
    return CheckInScheduleRemoveIn._(req.connectionIdInPath, _removedAt(req));
  }
}

String _checkInId(String id) => isUuidV7(id) ? id : throw const BadRequest(reason: 'id must be a UUIDv7');
