part of 'inputs.dart';

/// `PUT /connections/:connectionId/check-in-schedule`: `{every, startsOn, content,
/// updatedAt}`. What it asks for is in `content`, and nowhere else.
class CheckInScheduleIn {
  static const _fields = {'connectionId', 'every', 'startsOn', 'content', 'updatedAt'};

  final CheckInSchedule schedule;

  const new _(this.schedule);

  static Future<CheckInScheduleIn> fromRequest(Request req) async {
    final json = _besideSealed(await req.json(), _fields);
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

/// `PUT /check-ins/:checkInId`: `{connectionId, dueOn?, content, updatedAt}`, and what
/// else a check-in is read with if the device sends it whole. `dueOn` is left out when
/// nobody asked.
class CheckInIn {
  static const _fields = {'id', 'connectionId', 'clientId', 'dueOn', 'content', 'sentAt', 'updatedAt'};

  final CheckIn checkIn;

  const new _(this.checkIn);

  static Future<CheckInIn> fromRequest(Request req, {required String id}) async {
    final json = _besideSealed(await req.json(), _fields);
    final at = json.timestamp('updatedAt');
    return CheckInIn._(
      CheckIn(
        id: _checkInId(id),
        connectionId: switch (json['connectionId']) {
          final String id when isUuidV7(id) => id,
          _ => throw const BadRequest(reason: 'connectionId must be a UUIDv7'),
        },
        clientId: req.userId,
        dueOn: json['dueOn'] == null ? null : _calendarDay(json['dueOn'], 'dueOn'),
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
