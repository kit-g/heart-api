part of 'inputs.dart';

class ExerciseCreateIn {
  final String? id;
  final String name;
  final String category;
  final String target;
  final String? instructions;

  /// The movement pattern the user gave it, a library key; null for none.
  final String? pattern;

  /// How many of the logged weight a rep moves at once, 1 or 2; null is unsaid,
  /// which is 1.
  final int? implements;

  /// Whether it is done one side at a time; null is unsaid, which is not.
  final bool? oneSided;

  const new _({
    required this.id,
    required this.name,
    required this.category,
    required this.target,
    required this.instructions,
    required this.pattern,
    required this.implements,
    required this.oneSided,
  });

  static Future<ExerciseCreateIn> fromRequest(Request req) async {
    final json = await req.json();
    return ExerciseCreateIn._(
      // the app mints a v7 at construction and keeps it as the exercise's
      // identity through sync; present-but-malformed is the client's mistake
      id: json.uuidV7OrNull(),
      name: switch (json.string('name', maxLength: 200).trim()) {
        String s when s.isNotEmpty => s,
        _ => throw const BadRequest(reason: 'name must be a non-empty string'),
      },
      category: json.string('category', maxLength: 100),
      target: json.string('target', maxLength: 100),
      instructions: json.instructions(),
      pattern: json.pattern(),
      implements: json.implements(),
      oneSided: json.booleanOrNull('oneSided'),
    );
  }
}

/// `POST /exercises/:exerciseId/moves` — move everything the user has under the
/// exercise in the path onto `targetId`, the body's one key. `?dryRun=true`
/// previews the counts without writing. Both ids are uuids; moving an
/// exercise onto itself is refused here (`same_exercise`) before it costs a
/// round trip.
class ExerciseMoveIn {
  final String sourceId;
  final String targetId;
  final bool dryRun;

  const new _({
    required this.sourceId,
    required this.targetId,
    required this.dryRun,
  });

  static Future<ExerciseMoveIn> fromRequest(Request req, {required String sourceId}) async {
    if (!isUuidV7(sourceId)) throw const BadRequest(reason: 'the exercise id must be a UUIDv7');
    final json = await req.json();
    final targetId = switch (json.uuidV7OrNull('targetId')) {
      final String id => id,
      null => throw const BadRequest(reason: 'targetId is required'),
    };
    if (targetId == sourceId) {
      throw const BadRequest(code: 'same_exercise', reason: 'source and target are the same exercise');
    }
    return ExerciseMoveIn._(
      sourceId: sourceId,
      targetId: targetId,
      dryRun: req.url.queryParameters.boolean('dryRun'),
    );
  }
}

class ExerciseUpdateIn {
  /// Null leaves the name alone. The id is the exercise's identity, so a
  /// rename is display text only: everything that names the exercise reads it
  /// from the row.
  final String? name;
  final String? category;
  final String? target;

  /// Null leaves the instructions alone; `(value: null)` clears them, sent as
  /// `null` or blank text.
  final ({String? value})? instructions;
  final bool? archived;

  /// Null leaves the pattern alone; `(value: null)` clears it. A build that
  /// predates patterns sends no key, so its edit never clears one.
  final ({String? value})? pattern;

  /// Null leaves either alone, so an edit from a build that predates them
  /// changes neither.
  final int? implements;
  final bool? oneSided;

  const new _({
    required this.name,
    required this.category,
    required this.target,
    required this.instructions,
    required this.archived,
    required this.pattern,
    required this.implements,
    required this.oneSided,
  });

  static Future<ExerciseUpdateIn> fromRequest(Request req) async {
    final json = await req.json();
    return ExerciseUpdateIn._(
      // the rules a create's name has
      name: switch (json.stringOrNull('name', maxLength: 200)?.trim()) {
        null => null,
        String s when s.isNotEmpty => s,
        _ => throw const BadRequest(reason: 'name must be a non-empty string'),
      },
      category: json.stringOrNull('category', maxLength: 100),
      target: json.stringOrNull('target', maxLength: 100),
      instructions: json.present('instructions', json.instructions),
      archived: json.booleanOrNull('archived'),
      pattern: json.present('pattern', json.pattern),
      implements: json.implements(),
      oneSided: json.booleanOrNull('oneSided'),
    );
  }
}

extension on Map<String, dynamic> {
  /// An exercise's instructions: the text as written, or null for none, which
  /// `null` and blank text both say.
  String? instructions() {
    return switch (this['instructions']) {
      null => null,
      final String text when text.trim().isEmpty => null,
      final String text when text.length <= 10000 => text,
      _ => throw const BadRequest(reason: 'instructions must be text of at most 10000 characters, or null'),
    };
  }

  /// How many of the logged weight a rep moves at once: one implement or two,
  /// or null when the body doesn't say.
  int? implements() {
    return switch (this['implements']) {
      null => null,
      final int count when count == 1 || count == 2 => count,
      _ => throw const BadRequest(code: 'invalid_implements', reason: 'implements must be 1 or 2'),
    };
  }

  /// A custom exercise's movement pattern: a library pattern key, such as
  /// `horizontal_press`, or null for none. The library can add a pattern
  /// without a release, so the spelling is what is checked, as for a goal's.
  String? pattern() {
    return switch (this['pattern']) {
      null => null,
      final String key when _contentKey.hasMatch(key) => key,
      _ => throw const BadRequest(
        code: 'invalid_pattern',
        reason: 'pattern must be a snake_case key of at most 64 characters, or null',
      ),
    };
  }
}
