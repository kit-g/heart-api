import 'misc.dart';
import 'template.dart';
import 'tolerant.dart';

/// A workout planned for a day to come (heart-api#546). It counts in nothing a
/// workout counts in: only starting it makes one.
class PlannedDay implements Model {
  final String id;

  /// The calendar day the user meant, with no time or zone: only its year,
  /// month and day say anything. `yyyy-MM-dd` on the wire.
  final DateTime day;

  /// The template it was planned from, if any. A link and never a promise: that
  /// template may since have been changed or deleted.
  final String? templateId;

  /// When it was last changed, by the device that changed it. The later of two
  /// changes stands.
  final DateTime updatedAt;

  /// The coach who planned it for its owner, if one did (heart-api#565), and what
  /// the owner calls them. Only the owner and that coach are told.
  final String? coachId;
  final String? coachName;

  /// The day the coach last put it on: another than [day] once the owner moved it.
  /// Set on every plan a coach made, and it stays when the coach's account goes and
  /// takes [coachId] with it.
  final DateTime? coachDay;

  /// When its owner hid it from their coach. Only the owner is told.
  final DateTime? hiddenAt;

  /// In a coach's read, the workout it became, once started and while the coach can
  /// read that workout. A plan started as one they can't reads as not started.
  final String? workoutId;

  /// In a coach's read, when a plan of theirs was taken away without being started.
  final DateTime? removedAt;

  /// Whether a coach planned it.
  bool get isFromCoach => coachDay != null;

  /// The planned workout as a template carries it, as the device wrote it: what
  /// a newer build put there is written back untouched.
  final Map<String, dynamic> _content;

  /// The planned workout, a copy of its own.
  late final Template template = Template.fromJson(_content);

  new({
    required this.id,
    required DateTime day,
    this.templateId,
    required this.updatedAt,
    required Template template,
    this.coachId,
    this.coachName,
    DateTime? coachDay,
    this.hiddenAt,
    this.workoutId,
    this.removedAt,
  }) : day = _date(day),
       coachDay = coachDay == null ? null : _date(coachDay),
       _content = template.toMap();

  /// Over [content] nobody has read: the server stores and hands it on.
  new raw({
    required this.id,
    required DateTime day,
    this.templateId,
    required this.updatedAt,
    required this._content,
    this.coachId,
    this.coachName,
    DateTime? coachDay,
    this.hiddenAt,
    this.workoutId,
    this.removedAt,
  }) : day = _date(day),
       coachDay = coachDay == null ? null : _date(coachDay);

  /// Reads the template too, so a plan this build can't read fails here and a
  /// page sets it aside ([PlannedDayChanges.unread]).
  factory fromJson(Map json) {
    return PlannedDay.raw(
      id: json['id'] as String,
      day: DateTime.parse(json['day'] as String),
      templateId: json['templateId'] as String?,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      content: (json['template'] as Map).cast<String, dynamic>(),
      coachId: json['coachId'] as String?,
      coachName: json['coachName'] as String?,
      coachDay: _moment(json['coachDay']),
      hiddenAt: _moment(json['hiddenAt']),
      workoutId: json['workoutId'] as String?,
      removedAt: _moment(json['removedAt']),
    )..template;
  }

  factory fromRow(Map row) {
    return PlannedDay.raw(
      id: row['id'].toString(),
      day: row['day'] as DateTime,
      templateId: row['template_id']?.toString(),
      updatedAt: row['updated_at'] as DateTime,
      content: (row['template'] as Map).cast<String, dynamic>(),
      coachId: row['coach_id'] as String?,
      coachName: row['coach_name'] as String?,
      coachDay: row['coach_day'] as DateTime?,
      hiddenAt: row['hidden_at'] as DateTime?,
      workoutId: row['workout_id']?.toString(),
      removedAt: row['removed_at'] as DateTime?,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'day': dateOf(day),
      'templateId': ?templateId,
      'template': _content,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
      'coachId': ?coachId,
      'coachName': ?coachName,
      if (coachDay case final DateTime day) 'coachDay': dateOf(day),
      'hiddenAt': ?hiddenAt?.toUtc().toIso8601String(),
      'workoutId': ?workoutId,
      'removedAt': ?removedAt?.toUtc().toIso8601String(),
    };
  }

  static DateTime? _moment(Object? value) {
    return switch (value) {
      final String at => DateTime.parse(at),
      _ => null,
    };
  }

  /// [day] as `yyyy-MM-dd`.
  static String dateOf(DateTime day) {
    return [
      '${day.year}'.padLeft(4, '0'),
      '${day.month}'.padLeft(2, '0'),
      '${day.day}'.padLeft(2, '0'),
    ].join('-');
  }

  static DateTime _date(DateTime day) => DateTime(day.year, day.month, day.day);
}

/// A plan taken away since the cursor a page was asked from: started, or
/// removed by hand.
typedef RemovedPlan = ({String id, DateTime deletedAt});

/// One page of the user's plans that changed since a cursor, each whole as it
/// stands now, and those taken away, oldest change first (heart-api#546). From
/// the beginning it is every plan there is.
class PlannedDayChanges implements Model {
  final List<PlannedDay> plans;

  /// The plans this build could not read, as they arrived.
  final List<Map> unread;

  final List<RemovedPlan> deleted;

  /// Opaque: passed back as the next page's `since`. Null while there has never
  /// been anything to report.
  final String? cursor;

  /// True when this page was cut short: ask again from [cursor] straight away.
  final bool hasMore;

  const new({
    required this.plans,
    this.unread = const [],
    required this.deleted,
    this.cursor,
    required this.hasMore,
  });

  factory fromJson(Map json) {
    final read = readEach(switch (json['plans']) {
      final List list => list,
      _ => const [],
    }, PlannedDay.fromJson);
    return PlannedDayChanges(
      plans: read.items,
      unread: read.unread,
      deleted: [
        if (json['deleted'] case final List deleted)
          for (final gone in deleted)
            // a removal is its id: a time this build can't read is no reason to keep the plan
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
      'plans': [for (final plan in plans) plan.toMap(), ...unread],
      'deleted': [
        for (final (:id, :deletedAt) in deleted) {'id': id, 'deletedAt': deletedAt.toUtc().toIso8601String()},
      ],
      'cursor': ?cursor,
      'hasMore': hasMore,
    };
  }
}

/// What became of the plans a coach sent for a client (heart-api#565): those that
/// stand, as they stand, and those that weren't taken.
class PlannedDaysSaved implements Model {
  final List<PlannedDay> plans;

  /// The plans this build could not read, as they arrived.
  final List<Map> unread;

  /// Why each of the others wasn't: `plan_removed`, `id_taken`, `plan_limit`,
  /// `invalid_day`, `unknown_exercise`, `exercise_limit`, or a word a later server adds.
  final List<RefusedPlan> refused;

  const new({required this.plans, this.unread = const [], this.refused = const []});

  factory fromJson(Map json) {
    final read = readEach(switch (json['plans']) {
      final List list => list,
      _ => const [],
    }, PlannedDay.fromJson);
    return PlannedDaysSaved(
      plans: read.items,
      unread: read.unread,
      refused: [
        if (json['refused'] case final List refused)
          for (final each in refused)
            if (each case {'id': final String id, 'reason': final String reason}) (id: id, reason: reason),
      ],
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'plans': [for (final plan in plans) plan.toMap(), ...unread],
      'refused': [
        for (final (:id, :reason) in refused) {'id': id, 'reason': reason},
      ],
    };
  }
}

typedef RefusedPlan = ({String id, String reason});

/// A page of the plans a coach reads of a client (heart-api#565).
class ClientPlannedDays implements Model {
  final List<PlannedDay> plans;

  /// The plans this build could not read, as they arrived.
  final List<Map> unread;

  /// Passed back for the next page; null on the last.
  final String? cursor;

  const new({required this.plans, this.unread = const [], this.cursor});

  factory fromJson(Map json) {
    final read = readEach(switch (json['plans']) {
      final List list => list,
      _ => const [],
    }, PlannedDay.fromJson);
    return ClientPlannedDays(
      plans: read.items,
      unread: read.unread,
      cursor: json['cursor'] as String?,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'plans': [for (final plan in plans) plan.toMap(), ...unread],
      'cursor': ?cursor,
    };
  }
}
