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
  }) : day = _date(day),
       _content = template.toMap();

  /// Over [content] nobody has read: the server stores and hands it on.
  new raw({
    required this.id,
    required DateTime day,
    this.templateId,
    required this.updatedAt,
    required this._content,
  }) : day = _date(day);

  /// Reads the template too, so a plan this build can't read fails here and a
  /// page sets it aside ([PlannedDayChanges.unread]).
  factory fromJson(Map json) {
    return PlannedDay.raw(
      id: json['id'] as String,
      day: DateTime.parse(json['day'] as String),
      templateId: json['templateId'] as String?,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      content: (json['template'] as Map).cast<String, dynamic>(),
    )..template;
  }

  factory fromRow(Map row) {
    return PlannedDay.raw(
      id: row['id'].toString(),
      day: row['day'] as DateTime,
      templateId: row['template_id']?.toString(),
      updatedAt: row['updated_at'] as DateTime,
      content: (row['template'] as Map).cast<String, dynamic>(),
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
