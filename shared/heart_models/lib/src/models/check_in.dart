import 'misc.dart';
import 'tolerant.dart';

/// How often a coach asks a client for a check-in (heart-api#564). The enum is what
/// turns a schedule into dates, so an app and the server count the same days.
enum CheckInCadence {
  week('week'),
  twoWeeks('two_weeks'),

  /// The 1st and the 15th.
  halfMonth('half_month'),

  /// The day of the month the schedule starts on, or the last day of a month too
  /// short for it.
  month('month');

  /// The word on the wire.
  final String value;

  new(this.value);

  /// Throws [ArgumentError] on an unknown word.
  factory fromString(String val) {
    return values.firstWhere(
      (each) => each.value == val,
      orElse: () => throw ArgumentError.value(val, 'every', 'unknown cadence'),
    );
  }

  /// The due dates of a schedule that starts on [startsOn], from [from] to [to], both
  /// inclusive, earliest first. Calendar days: of each date only the year, the month
  /// and the day say anything.
  Iterable<DateTime> dueDates({required DateTime startsOn, required DateTime from, required DateTime to}) {
    final start = _day(startsOn);
    final last = _day(to);
    final first = _day(from).isBefore(start) ? start : _day(from);
    if (first.isAfter(last)) return const [];
    return switch (this) {
      week => _everyDays(7, start, first, last),
      twoWeeks => _everyDays(14, start, first, last),
      halfMonth => _inMonths(first, last, (_, _) => const [1, 15]),
      month => _inMonths(first, last, (year, month) {
        // day 0 of the next month is the last of this one
        final length = DateTime.utc(year, month + 1, 0).day;
        return [start.day > length ? length : start.day];
      }),
    };
  }

  static Iterable<DateTime> _everyDays(int days, DateTime start, DateTime first, DateTime last) sync* {
    // rounded up to the first one not before [first]
    final skipped = (first.difference(start).inDays + days - 1) ~/ days;
    for (var day = start.add(Duration(days: skipped * days)); !day.isAfter(last); day = day.add(Duration(days: days))) {
      yield _date(day);
    }
  }

  static Iterable<DateTime> _inMonths(
    DateTime first,
    DateTime last,
    List<int> Function(int year, int month) daysOf,
  ) sync* {
    for (
      var month = DateTime.utc(first.year, first.month);
      !month.isAfter(last);
      month = DateTime.utc(month.year, month.month + 1)
    ) {
      for (final day in daysOf(month.year, month.month)) {
        final due = DateTime.utc(month.year, month.month, day);
        if (!due.isBefore(first) && !due.isAfter(last)) yield _date(due);
      }
    }
  }
}

/// In UTC, where every day is 24 hours long and adding days can't slip.
DateTime _day(DateTime day) => DateTime.utc(day.year, day.month, day.day);

DateTime _date(DateTime day) => DateTime(day.year, day.month, day.day);

String _dateOf(DateTime day) => _day(day).toIso8601String().substring(0, 10);

/// One date a check-in was due, and the one that arrived for it, if any.
typedef DueCheckIn = ({DateTime dueOn, String? checkInId, DateTime? sentAt});

/// What a coach asks of a client, and how often (heart-api#564). One for each
/// connection. Both of them read it.
class CheckInSchedule implements Model {
  /// The lengths [content] comes in, in characters.
  static const lengths = [512, 1024, 2048, 4096];

  final String connectionId;
  final CheckInCadence every;

  /// The first date one is due, a calendar day with no time or zone.
  final DateTime startsOn;

  /// Which fields a check-in asks for, as ciphertext only the two people's devices
  /// can open.
  final String content;

  /// When it was last changed, by the coach's device. The later of two changes
  /// stands.
  final DateTime updatedAt;

  /// The latest due dates that have come, newest first, in the server's answer. A date
  /// answered early is here once it comes. One that fell in a pause, or before the
  /// schedule asked for it, is there only if something arrived for it. Whether one with
  /// nothing yet is late is the device's to say: the server doesn't know the client's
  /// zone.
  final List<DueCheckIn> due;

  /// Whether the client is reminded when one is due. Only they are told: null in the
  /// coach's read.
  final bool? reminders;

  new({
    required this.connectionId,
    required this.every,
    required DateTime startsOn,
    required this.content,
    required this.updatedAt,
    this.due = const [],
    this.reminders,
  }) : startsOn = _date(startsOn);

  factory fromJson(Map json) {
    return CheckInSchedule(
      connectionId: json['connectionId'] as String,
      every: CheckInCadence.fromString(json['every'] as String),
      startsOn: DateTime.parse(json['startsOn'] as String),
      content: json['content'] as String,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      due: [
        if (json['due'] case final List due)
          for (final each in due)
            if (each case {'dueOn': final String dueOn})
              (
                dueOn: _date(DateTime.parse(dueOn)),
                checkInId: each['checkInId'] as String?,
                sentAt: switch (each['sentAt']) {
                  final String at => DateTime.parse(at),
                  _ => null,
                },
              ),
      ],
      reminders: json['reminders'] as bool?,
    );
  }

  factory fromRow(Map row, {List<DueCheckIn> due = const []}) {
    return CheckInSchedule(
      connectionId: row['connection_id'].toString(),
      every: CheckInCadence.fromString(row['every'] as String),
      startsOn: row['starts_on'] as DateTime,
      content: row['content'] as String,
      updatedAt: row['updated_at'] as DateTime,
      due: due,
      reminders: row['reminders'] as bool?,
    );
  }

  /// The dates one is due between two days, both inclusive, ahead or past.
  Iterable<DateTime> dueDates({required DateTime from, required DateTime to}) {
    return every.dueDates(startsOn: startsOn, from: from, to: to);
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'connectionId': connectionId,
      'every': every.value,
      'startsOn': _dateOf(startsOn),
      'content': content,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
      'due': [
        for (final (:dueOn, :checkInId, :sentAt) in due)
          {
            'dueOn': _dateOf(dueOn),
            'checkInId': ?checkInId,
            'sentAt': ?sentAt?.toUtc().toIso8601String(),
          },
      ],
      'reminders': ?reminders,
    };
  }
}

/// Every schedule the caller set or was given.
class CheckInSchedules implements Model {
  final List<CheckInSchedule> schedules;

  /// The schedules this build could not read, as they arrived: one with a cadence it
  /// doesn't know, for example.
  final List<Map> unread;

  const new({required this.schedules, this.unread = const []});

  factory fromJson(Map json) {
    final read = readEach(switch (json['schedules']) {
      final List list => list,
      _ => const [],
    }, CheckInSchedule.fromJson);
    return CheckInSchedules(schedules: read.items, unread: read.unread);
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'schedules': [for (final schedule in schedules) schedule.toMap(), ...unread],
    };
  }
}

/// What a client sent their coach (heart-api#564): a copy of its own, not a link to
/// the client's entries.
class CheckIn implements Model {
  final String id;
  final String connectionId;

  /// Who sent it.
  final String clientId;

  /// The due date it answers, a calendar day; null for one nobody asked for.
  final DateTime? dueOn;

  /// The values and the note, as ciphertext only the two people's devices can open.
  /// Its lengths are those of an entry.
  final String content;

  /// When it was first sent.
  final DateTime sentAt;

  /// When it was last changed, by the client's device. The later of two changes
  /// stands. After [sentAt] once it was corrected.
  final DateTime updatedAt;

  new({
    required this.id,
    required this.connectionId,
    required this.clientId,
    DateTime? dueOn,
    required this.content,
    required this.sentAt,
    required this.updatedAt,
  }) : dueOn = switch (dueOn) {
         null => null,
         final day => _date(day),
       };

  factory fromJson(Map json) {
    return CheckIn(
      id: json['id'] as String,
      connectionId: json['connectionId'] as String,
      clientId: json['clientId'] as String,
      dueOn: switch (json['dueOn']) {
        final String day => DateTime.parse(day),
        _ => null,
      },
      content: json['content'] as String,
      sentAt: DateTime.parse(json['sentAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  factory fromRow(Map row) {
    return CheckIn(
      id: row['id'].toString(),
      connectionId: row['connection_id'].toString(),
      clientId: row['client_id'] as String,
      dueOn: row['due_on'] as DateTime?,
      content: row['content'] as String,
      sentAt: row['sent_at'] as DateTime,
      updatedAt: row['updated_at'] as DateTime,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'connectionId': connectionId,
      'clientId': clientId,
      if (dueOn case final DateTime day) 'dueOn': _dateOf(day),
      'content': content,
      'sentAt': sentAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }
}

/// A check-in taken back since the cursor a page was asked from.
typedef RemovedCheckIn = ({String id, DateTime deletedAt});

/// One page of a connection's check-ins that changed since a cursor, each whole as it
/// stands now, and those taken back, oldest change first (heart-api#564).
class CheckInChanges implements Model {
  final List<CheckIn> checkIns;

  /// The check-ins this build could not read, as they arrived.
  final List<Map> unread;

  final List<RemovedCheckIn> deleted;

  /// Opaque: passed back as the next page's `since`. Null while there has never
  /// been anything to report.
  final String? cursor;

  /// True when this page was cut short: ask again from [cursor] straight away.
  final bool hasMore;

  const new({
    required this.checkIns,
    this.unread = const [],
    required this.deleted,
    this.cursor,
    required this.hasMore,
  });

  factory fromJson(Map json) {
    final read = readEach(switch (json['checkIns']) {
      final List list => list,
      _ => const [],
    }, CheckIn.fromJson);
    return CheckInChanges(
      checkIns: read.items,
      unread: read.unread,
      deleted: [
        if (json['deleted'] case final List deleted)
          for (final gone in deleted)
            // a removal is its id: a time this build can't read is no reason to keep the check-in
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
      'checkIns': [for (final checkIn in checkIns) checkIn.toMap(), ...unread],
      'deleted': [
        for (final (:id, :deletedAt) in deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?cursor,
      'hasMore': hasMore,
    };
  }
}
