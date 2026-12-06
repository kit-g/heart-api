import 'misc.dart';
import 'tolerant.dart';

/// A program in a coach's library, which reaches no client until it is sent.
abstract interface class CoachProgram implements Model {
  String get id;

  String get name;

  /// The current version. A change makes a new one and touches no copy.
  int get version;

  /// The program and its sessions, in the shape a program is created from. Only
  /// when one program was asked for.
  Map<String, dynamic>? get body;

  DateTime get updatedAt;

  factory({
    required String id,
    required String name,
    required int version,
    Map<String, dynamic>? body,
    required DateTime updatedAt,
  }) = _CoachProgram.new;

  factory fromRow(Map row) {
    return CoachProgram(
      id: row['id'].toString(),
      name: row['name'] as String,
      version: row['version'] as int,
      body: (row['body'] as Map?)?.cast<String, dynamic>(),
      updatedAt: row['updated_at'] as DateTime,
    );
  }

  factory fromJson(Map json) {
    return CoachProgram(
      id: json['id'] as String,
      name: json['name'] as String,
      version: (json['version'] as num).toInt(),
      body: (json['body'] as Map?)?.cast<String, dynamic>(),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }
}

class _CoachProgram implements CoachProgram {
  @override
  final String id;
  @override
  final String name;
  @override
  final int version;
  @override
  final Map<String, dynamic>? body;
  @override
  final DateTime updatedAt;

  const new({
    required this.id,
    required this.name,
    required this.version,
    this.body,
    required this.updatedAt,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'version': version,
      'body': ?body,
      'updatedAt': updatedAt.toIso8601String(),
    };
  }
}

/// Who holds a library program, and which version.
abstract interface class CoachProgramHolder implements Model {
  String get connectionId;

  String get studentId;

  /// What the coach calls them: a name the coach gave, or else what they go by
  /// in Heart.
  String? get studentName;

  String? get studentAvatar;

  /// Whether [studentName] is one the coach gave them.
  bool get studentNamedByYou;

  String get programId;

  int get version;

  factory({
    required String connectionId,
    required String studentId,
    String? studentName,
    String? studentAvatar,
    bool studentNamedByYou,
    required String programId,
    required int version,
  }) = _CoachProgramHolder.new;

  factory fromRow(Map row) {
    return CoachProgramHolder(
      connectionId: row['connection_id'].toString(),
      studentId: row['student_id'] as String,
      studentName: row['username'] as String?,
      studentAvatar: row['avatar_url'] as String?,
      studentNamedByYou: row['named_by_you'] == true,
      programId: row['program_id'].toString(),
      version: row['library_version'] as int,
    );
  }

  factory fromJson(Map json) {
    return CoachProgramHolder(
      connectionId: json['connectionId'] as String,
      studentId: json['studentId'] as String,
      studentName: json['studentName'] as String?,
      studentAvatar: json['studentAvatar'] as String?,
      studentNamedByYou: json['studentNamedByYou'] == true,
      programId: json['programId'] as String,
      version: (json['version'] as num).toInt(),
    );
  }
}

class _CoachProgramHolder implements CoachProgramHolder {
  @override
  final String connectionId;
  @override
  final String studentId;
  @override
  final String? studentName;
  @override
  final String? studentAvatar;
  @override
  final bool studentNamedByYou;
  @override
  final String programId;
  @override
  final int version;

  const new({
    required this.connectionId,
    required this.studentId,
    this.studentName,
    this.studentAvatar,
    this.studentNamedByYou = false,
    required this.programId,
    required this.version,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'connectionId': connectionId,
      'studentId': studentId,
      'studentName': ?studentName,
      'studentAvatar': ?studentAvatar,
      'studentNamedByYou': studentNamedByYou,
      'programId': programId,
      'version': version,
    };
  }
}

class CoachProgramHolders implements Model {
  final List<CoachProgramHolder> holders;

  const new(this.holders);

  /// A holder this build can't read is left out.
  factory fromJson(Map json) {
    return CoachProgramHolders(
      readIndexed(json['holders'], CoachProgramHolder.fromJson).items,
    );
  }

  @override
  Map<String, dynamic> toMap() => {
    'holders': [for (final holder in holders) holder.toMap()],
  };
}

/// What came of sending to one client. [reason] is a code such as `program_limit`
/// when it didn't arrive.
class ProgramDelivery implements Model {
  final String connectionId;
  final bool delivered;
  final String? programId;
  final String? reason;

  const new({
    required this.connectionId,
    required this.delivered,
    this.programId,
    this.reason,
  });

  factory fromJson(Map json) {
    return ProgramDelivery(
      connectionId: json['connectionId'] as String,
      delivered: json['delivered'] as bool,
      programId: json['programId'] as String?,
      reason: json['reason'] as String?,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'connectionId': connectionId,
      'delivered': delivered,
      'programId': ?programId,
      'reason': ?reason,
    };
  }
}

class ProgramDeliveries implements Model {
  final List<ProgramDelivery> deliveries;

  const new(this.deliveries);

  /// A delivery this build can't read is left out.
  factory fromJson(Map json) {
    return ProgramDeliveries(
      readIndexed(json['deliveries'], ProgramDelivery.fromJson).items,
    );
  }

  @override
  Map<String, dynamic> toMap() => {
    'deliveries': [for (final delivery in deliveries) delivery.toMap()],
  };
}
