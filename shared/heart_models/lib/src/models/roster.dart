import 'misc.dart';

/// Why a client needs a word. `lighter`, `note`, `gap`, `ending`, `changed`, and a later server
/// may add one, so these travel as text.
abstract interface class ClientSummary implements Model {
  String get connectionId;

  String get studentId;

  /// What the coach calls them: a name the coach gave, or else what they go by
  /// in Heart.
  String? get name;

  String? get avatar;

  /// Whether [name] is one the reader gave this person (their own, or the one on
  /// the invitation the person accepted) rather than what the person goes by in
  /// Heart. Only the one who gave a name ever reads it.
  bool get namedByYou;

  /// Whether [name] is one the reader set of their own, which wins over any
  /// invitation's, and taking it back would change it: false when it reads the same
  /// as what it would go back to.
  bool get nameSetByYou;

  /// What [name] goes back to once the reader takes theirs back: the invitation's,
  /// else what the person goes by in Heart. Only with [nameSetByYou], and absent
  /// even then when that has no name: offering to take a name back keys on
  /// [nameSetByYou] alone.
  String? get fallbackName;

  /// `active`, `paused`, or `severed` for a former client.
  String get status;

  DateTime? get acceptedAt;

  String? get programId;

  String? get programName;

  int? get programWeek;

  int? get programWeeks;

  /// When they trained lately. The coach's device turns these into days.
  List<DateTime> get recent;

  DateTime? get lastTrainedAt;

  List<String> get reasons;

  /// With the `changed` reason, the copies of the coach's programs they changed
  /// since the coach last looked, each with its latest change, newest first; by the
  /// rule the reason keeps. Empty without the reason.
  List<ChangedProgram> get changedPrograms;

  /// Whether they give the coach [ConnectionShare.assistant].
  bool get assistant;

  factory({
    required String connectionId,
    required String studentId,
    String? name,
    String? avatar,
    bool namedByYou,
    bool nameSetByYou,
    String? fallbackName,
    required String status,
    DateTime? acceptedAt,
    String? programId,
    String? programName,
    int? programWeek,
    int? programWeeks,
    List<DateTime> recent,
    DateTime? lastTrainedAt,
    List<String> reasons,
    List<ChangedProgram> changedPrograms,
    bool assistant,
  }) = _ClientSummary.new;

  factory fromRow(Map row) {
    return ClientSummary(
      connectionId: row['connection_id'].toString(),
      studentId: row['student_id'] as String,
      name: row['username'] as String?,
      avatar: row['avatar_url'] as String?,
      namedByYou: row['named_by_you'] == true,
      nameSetByYou: row['name_set_by_you'] == true,
      fallbackName: row['fallback_name'] as String?,
      status: row['status'] as String,
      acceptedAt: row['accepted_at'] as DateTime?,
      programId: row['program_id']?.toString(),
      programName: row['program_name'] as String?,
      programWeek: row['program_week'] as int?,
      programWeeks: row['program_weeks'] as int?,
      recent: [
        for (final at in (row['recent'] as List?) ?? const []) at as DateTime,
      ],
      lastTrainedAt: row['last_trained_at'] as DateTime?,
      reasons: [
        for (final reason in (row['reasons'] as List?) ?? const []) '$reason',
      ],
      changedPrograms: [
        for (final change in (row['changed_programs'] as List?) ?? const [])
          if (change case {
            'program_id': final String id,
            'at': final String at,
          })
            ChangedProgram(id, DateTime.parse(at)),
      ],
      assistant: row['assistant'] == true,
    );
  }

  factory fromJson(Map json) {
    return ClientSummary(
      connectionId: json['connectionId'] as String,
      studentId: json['studentId'] as String,
      name: json['name'] as String?,
      avatar: json['avatar'] as String?,
      namedByYou: json['namedByYou'] == true,
      nameSetByYou: json['nameSetByYou'] == true,
      fallbackName: json['fallbackName'] as String?,
      status: json['status'] as String,
      acceptedAt: switch (json['acceptedAt']) {
        final String at => DateTime.parse(at),
        _ => null,
      },
      programId: json['programId'] as String?,
      programName: json['programName'] as String?,
      programWeek: (json['programWeek'] as num?)?.toInt(),
      programWeeks: (json['programWeeks'] as num?)?.toInt(),
      recent: [
        for (final at in (json['recent'] as List?) ?? const []) DateTime.parse(at as String),
      ],
      lastTrainedAt: switch (json['lastTrainedAt']) {
        final String at => DateTime.parse(at),
        _ => null,
      },
      reasons: [
        for (final reason in (json['reasons'] as List?) ?? const []) '$reason',
      ],
      changedPrograms: [
        for (final change in (json['changedPrograms'] as List?) ?? const [])
          if (ChangedProgram.tryJson(change) case final ChangedProgram read) read,
      ],
      assistant: json['assistant'] == true,
    );
  }
}

class _ClientSummary implements ClientSummary {
  @override
  final String connectionId;
  @override
  final String studentId;
  @override
  final String? name;
  @override
  final String? avatar;
  @override
  final bool namedByYou;
  @override
  final bool nameSetByYou;
  @override
  final String? fallbackName;
  @override
  final String status;
  @override
  final DateTime? acceptedAt;
  @override
  final String? programId;
  @override
  final String? programName;
  @override
  final int? programWeek;
  @override
  final int? programWeeks;
  @override
  final List<DateTime> recent;
  @override
  final DateTime? lastTrainedAt;
  @override
  final List<String> reasons;
  @override
  final List<ChangedProgram> changedPrograms;
  @override
  final bool assistant;

  const new({
    required this.connectionId,
    required this.studentId,
    this.name,
    this.avatar,
    this.namedByYou = false,
    this.nameSetByYou = false,
    this.fallbackName,
    required this.status,
    this.acceptedAt,
    this.programId,
    this.programName,
    this.programWeek,
    this.programWeeks,
    this.recent = const [],
    this.lastTrainedAt,
    this.reasons = const [],
    this.changedPrograms = const [],
    this.assistant = false,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'connectionId': connectionId,
      'studentId': studentId,
      'name': ?name,
      'avatar': ?avatar,
      'namedByYou': namedByYou,
      'nameSetByYou': nameSetByYou,
      'fallbackName': ?fallbackName,
      'status': status,
      'acceptedAt': ?acceptedAt?.toIso8601String(),
      'programId': ?programId,
      'programName': ?programName,
      'programWeek': ?programWeek,
      'programWeeks': ?programWeeks,
      'recent': [for (final at in recent) at.toIso8601String()],
      'lastTrainedAt': ?lastTrainedAt?.toIso8601String(),
      'reasons': reasons,
      'changedPrograms': [for (final change in changedPrograms) change.toMap()],
      'assistant': assistant,
    };
  }
}

/// One copy of a coach's program a client changed, and when they last did.
class ChangedProgram implements Model {
  final String programId;
  final DateTime changedAt;

  const new(this.programId, this.changedAt);

  /// Null for one this build can't read, which a list leaves out.
  static ChangedProgram? tryJson(Object? json) {
    return switch (json) {
      {'programId': final String id, 'changedAt': final String at} => switch (DateTime.tryParse(at)) {
        final DateTime at => ChangedProgram(id, at),
        null => null,
      },
      _ => null,
    };
  }

  @override
  Map<String, dynamic> toMap() => {
    'programId': programId,
    'changedAt': changedAt.toIso8601String(),
  };

  /// The same moment is the same change, whatever zone it's held in.
  @override
  bool operator ==(Object other) =>
      other is ChangedProgram && other.programId == programId && other.changedAt.isAtSameMomentAs(changedAt);

  @override
  int get hashCode => Object.hash(programId, changedAt.microsecondsSinceEpoch);
}

/// One thing in a coach's feed: a workout finished, a session skipped, a program ending.
abstract interface class CoachFeedItem implements Model {
  /// `workout`, `skip` or `ending`, and a later server may add a word.
  String get kind;

  String get id;

  String get studentId;

  /// What the coach calls them: a name the coach gave, or else what they go by
  /// in Heart.
  String? get name;

  String? get avatar;

  /// Whether [name] is one the reader gave this person (their own, or the one on
  /// the invitation the person accepted) rather than what the person goes by in
  /// Heart. Only the one who gave a name ever reads it.
  bool get namedByYou;

  DateTime get at;

  /// The workout's name, or the program's.
  String? get title;

  String? get cursor;

  factory({
    required String kind,
    required String id,
    required String studentId,
    String? name,
    String? avatar,
    bool namedByYou,
    required DateTime at,
    String? title,
    String? cursor,
  }) = _CoachFeedItem.new;

  factory fromRow(Map row, {String? cursor}) {
    return CoachFeedItem(
      kind: row['kind'] as String,
      id: row['id'].toString(),
      studentId: row['student_id'] as String,
      name: row['username'] as String?,
      avatar: row['avatar_url'] as String?,
      namedByYou: row['named_by_you'] == true,
      at: row['at'] as DateTime,
      title: row['title'] as String?,
      cursor: cursor,
    );
  }

  /// The wire carries no cursor per item: the page's own `cursor` is the one to
  /// pass back.
  factory fromJson(Map json) {
    return CoachFeedItem(
      kind: json['kind'] as String,
      id: json['id'] as String,
      studentId: json['studentId'] as String,
      name: json['name'] as String?,
      avatar: json['avatar'] as String?,
      namedByYou: json['namedByYou'] == true,
      at: DateTime.parse(json['at'] as String),
      title: json['title'] as String?,
    );
  }
}

class _CoachFeedItem implements CoachFeedItem {
  @override
  final String kind;
  @override
  final String id;
  @override
  final String studentId;
  @override
  final String? name;
  @override
  final String? avatar;
  @override
  final bool namedByYou;
  @override
  final DateTime at;
  @override
  final String? title;
  @override
  final String? cursor;

  const new({
    required this.kind,
    required this.id,
    required this.studentId,
    this.name,
    this.avatar,
    this.namedByYou = false,
    required this.at,
    this.title,
    this.cursor,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'kind': kind,
      'id': id,
      'studentId': studentId,
      'name': ?name,
      'avatar': ?avatar,
      'namedByYou': namedByYou,
      'at': at.toIso8601String(),
      'title': ?title,
    };
  }
}
