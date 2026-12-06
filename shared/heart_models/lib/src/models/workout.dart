import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:heart_models/heart_models.dart';

import 'tolerant.dart';

/// A collection of sets of the same exercise performed during a single workout
/// E.g., squats 4x10
abstract interface class WorkoutExercise
    with Iterable<ExerciseSet>, HasUuid
    implements Model, Completes, Comparable<WorkoutExercise> {
  String get id;

  Iterable<ExerciseSet> get sets;

  Exercise get exercise;

  /// The volume of the exercise's working sets; warm-ups are left out.
  double? get total;

  int? get order;

  set order(int? v);

  /// Measured MET (kcal/kg/h) over this exercise's time window, computed on
  /// device from wearable data. Body mass divides out, so the value is safe to
  /// sync and comparable across users. Null without wearable data.
  abstract double? met;

  /// A short, user-authored pin describing how this exercise is performed — e.g.
  /// "do one hand at a time". The owner's own inline description, edited as part
  /// of the workout and distinct from a comment (which is social and threaded).
  /// Null when unset; the server caps it at 500 characters.
  abstract String? note;

  /// Rest between sets, in seconds, as a template plans it: 2–3 minutes for a
  /// compound lift, 60–90 seconds for isolation work. Null leaves it to the
  /// user's own timer. A workout started from the template carries it.
  abstract int? rest;

  /// The superset this exercise belongs to in its session: exercises with the
  /// same number are done back to back, a circuit when there are more than
  /// two. Null stands alone. Only meaningful within one template or workout.
  abstract int? superset;

  /// An open slot: any exercise of this movement pattern (a library key such
  /// as `vertical_pull`) will do, [exercise] being the one offered. Null is
  /// this exercise and no other.
  abstract String? pattern;

  /// Reps across all of this exercise's sets, as a plan asks for them ("50 to
  /// 100 reps of a pull, in as many sets as it takes"). Null asks for none.
  abstract TargetRange? totalReps;

  void add(ExerciseSet set);

  bool remove(ExerciseSet set);

  /// The heaviest working set by [ExerciseSet.total]; warm-ups never count as
  /// a record. Null when there is none.
  ExerciseSet? get best;

  /// whether at least one set was marked as done
  bool get isStarted;

  /// Sets this build could not read — a shape it predates — as they arrived.
  /// Not among [sets]; [toMap] writes them back in place, so a save by this
  /// build never drops them. An exercise whose every set is unread is empty
  /// to iterate but still carries content.
  List<Map> get unread;

  factory({required ExerciseSet starter}) {
    return _WorkoutExercise._(
      id: uuidV7(),
      starter: starter,
      exercise: starter.exercise,
    );
  }

  factory fromJson(Map json) {
    final exercise = Exercise.fromJson(json['exercise']);
    final sets = readIndexed(
      json['sets'],
      (e) => ExerciseSet.fromJson(exercise, e),
    );
    final total = switch (json['totalReps']) {
      final Map total => _readTotal(total),
      _ => (null, null),
    };
    return _WorkoutExercise._(
      exercise: exercise,
      sets: sets.items,
      unread: sets.unread,
      id: json['id'],
      order: json['exercise_order'] ?? json['order'],
      met: (json['met'] as num?)?.toDouble(),
      note: json['note'] as String?,
      rest: (json['rest'] as num?)?.toInt(),
      superset: (json['superset'] as num?)?.toInt(),
      pattern: json['pattern'] as String?,
      totalReps: total.$1,
      unreadTotalReps: total.$2,
      spoken: {
        for (final key in _clearable)
          if (json.containsKey(key)) key,
      },
    );
  }
}

/// The keys of a [WorkoutExercise] that a save clears by sending null.
const _clearable = {'rest', 'superset', 'pattern', 'totalReps'};

/// A total this build can read, or the shape it can't, carried as it came, as
/// a set's target carries a range it predates.
(TargetRange?, Map?) _readTotal(Map json) {
  try {
    return (TargetRange.fromJson(json), null);
  } on ArgumentError {
    return (null, json);
  }
}

abstract interface class HasExercises {
  /// starts a new exercise
  WorkoutExercise add(Exercise exercise);

  /// removes the [WorkoutExercise] from the workout
  bool remove(WorkoutExercise exercise);

  /// places [toInsert] before [before]
  /// and moves all other exercises by 1.
  void swap(WorkoutExercise toInsert, WorkoutExercise before);

  /// adds an exercise to the end of the workout
  void append(WorkoutExercise exercise);
}

/// A stretch of a workout spent paused, as true wall-clock instants. A
/// workout's [Workout.start] and [Workout.end] are never moved to hide one;
/// the time is subtracted from [Workout.duration] instead.
abstract interface class WorkoutPause implements Model {
  DateTime get start;

  DateTime get end;

  Duration get duration;

  factory({required DateTime start, required DateTime end}) = _WorkoutPause;

  factory fromJson(Map json) {
    DateTime instant(String key) => switch (json[key]) {
      final String s => DateTime.parse(s),
      final DateTime dt => dt,
      final other => throw ArgumentError.value(other, key, 'invalid timestamp'),
    };
    return _WorkoutPause(start: instant('start'), end: instant('end'));
  }
}

class _WorkoutPause implements WorkoutPause {
  @override
  final DateTime start;
  @override
  final DateTime end;

  const new({required this.start, required this.end});

  @override
  Duration get duration => end.difference(start);

  @override
  Map<String, dynamic> toMap() {
    return {
      'start': start.toUtc().toIso8601String(),
      'end': end.toUtc().toIso8601String(),
    };
  }
}

/// A full workout
abstract interface class Workout with Iterable<WorkoutExercise>, HasUuid implements HasExercises, Model {
  String get id;

  abstract DateTime start;

  abstract String? name;

  abstract DateTime? end;

  /// Estimated energy for the session in kilocalories: MET × body weight ×
  /// time, from the exercises' catalog MET values and a weight the user typed
  /// in. Never a wearable reading and never health-store body mass — those stay
  /// on the device (`CLAUDE.md`, *The device-only health rule*). Recomputed when
  /// the session's timing changes, so it is mutable and often null.
  abstract double? calories;

  /// A free-text note on the whole session, trimmed; null when there is none.
  /// Per-exercise notes are [WorkoutExercise.note].
  abstract String? note;

  static const maxNoteLength = 1000;

  /// The stretches this workout spent paused, closed and in order; empty when
  /// it never paused. An open pause is the active workout's own state and is
  /// not one of these until it is closed.
  abstract List<WorkoutPause> pauses;

  static const maxPauses = 100;

  /// The template this workout was started from, if any: a program's session, a
  /// plain template, or one the server doesn't hold, such as a sample. Null once
  /// that template is deleted.
  String? get templateId;

  /// The program this workout counts toward, if any. Kept apart from
  /// [templateId] so the workout still counts after its session is deleted.
  String? get programId;

  /// The coach who entered this for its owner, if one did, and their name. It's
  /// still the owner's workout, and they can delete it.
  String? get loggedBy;

  String? get loggedByName;

  Iterable<WorkoutExercise> get sets;

  Map<String, WorkoutImage>? get images;

  /// Exercises this build could not read — an exercise of a category it
  /// doesn't know, a set shape it predates — as they arrived. Not among the
  /// workout's exercises; [toMap] writes them back in place with a fresh
  /// `order`, so a save by this build never drops them. A copy with a fresh
  /// id ([copy]) leaves them behind: a repeat starts from what this build can
  /// see.
  List<Map> get unread;

  /// Whether this workout has been confirmed saved on the server. A locally
  /// finished workout starts `false` and flips to `true` once the API save
  /// succeeds; workouts read from the server are `true`. Drives retry of
  /// workouts stranded by a failed network save.
  bool get synced;

  factory({String? name}) {
    return _Workout._(id: uuidV7(), start: DateTime.timestamp(), name: name);
  }

  factory fromExercises(
    Iterable<WorkoutExercise> exercises, {
    String? name,
    String? templateId,
    String? programId,
  }) {
    return _Workout._(
      id: uuidV7(),
      start: DateTime.timestamp(),
      name: name,
      exercises: exercises.toList(),
      templateId: templateId,
      programId: programId,
    );
  }

  factory fromRow(Map row, {required String Function(String) imageUrl}) {
    final exercises = _exercises(row['exercises']);
    return _Workout._(
      id: row['id'],
      name: row['name'] as String,
      start: switch (row['started_at']) {
        DateTime dt => dt,
        String s when s.isNotEmpty => DateTime.parse(s),
        _ => throw ArgumentError(row['started_at']),
      },
      end: switch (row['completed_at']) {
        DateTime dt => dt,
        String s when s.isNotEmpty => DateTime.tryParse(s),
        _ => null,
      },
      exercises: exercises.items,
      unread: exercises.unread,
      images: switch (row['images']) {
        List l when l.isNotEmpty => {
          for (final e in l)
            (e as Map)['id'].toString(): WorkoutImage.fromRow(
              imageUrl(e['key'].toString()),
              e,
            ),
        },
        _ => null,
      },
      calories: (row['calories'] as num?)?.toDouble(),
      note: row['note'] as String?,
      pauses: _pauses(row['pauses']),
      templateId: row['template_id']?.toString(),
      programId: row['program_id']?.toString(),
      loggedBy: row['logged_by'] as String?,
      loggedByName: row['logged_by_name'] as String?,
      // a workout read from the server's own store is, by definition, synced
      synced: true,
    );
  }

  factory fromJson(Map json) = _Workout.fromJson;

  /// the total metric (e.g., weight)
  /// in all sets of this exercise
  double? get total;

  /// marks the workout as complete
  void finish(DateTime end);

  /// whether the workout was marked as complete
  bool get isCompleted;

  /// how long it lasted from [start] to [end], less its [pauses]
  Duration? get duration;

  /// whether the workout was actually started,
  /// i.e. at least one set was marked as done
  bool get isStarted;

  /// whether the workout is ready to be finished
  /// i.e. all selected sets are marked as complete
  bool get isValid;

  (WorkoutExercise, ExerciseSet)? nextIncomplete(
    WorkoutExercise exercise,
    ExerciseSet last,
  );

  WorkoutSummary toSummary();

  /// A copy. With a fresh id: a repeat of this session — new exercise and set
  /// ids, the measurements and set types, no ratings, nothing this build
  /// could not read. With [sameId]: this session as it is — every id, every
  /// set's state, and every exercise and set this build could not read, so a
  /// save of the copy carries exactly what a save of the original would.
  Workout copy({bool sameId});

  void completeAllSets();

  void removeEmptySets();

  void resolveName(String defaultValue);

  /// how long it has run since [start], less its closed [pauses]
  Duration elapsed();
}

({List<WorkoutExercise> items, List<(int, Map)> unread}) _exercises(
  Object? value,
) {
  return readIndexed(value, (each) => WorkoutExercise.fromJson(each));
}

/// Whether [exercise] has anything a write should carry: a set this build
/// read, or one it could not.
bool _carriesSets(WorkoutExercise exercise) => exercise.isNotEmpty || exercise.unread.isNotEmpty;

List<WorkoutPause> _pauses(Object? value) {
  return switch (value) {
    final List l => l.map((each) => WorkoutPause.fromJson(each as Map)).toList(),
    _ => [],
  };
}

class _WorkoutExercise with Iterable<ExerciseSet>, HasUuid implements WorkoutExercise {
  @override
  final String id;
  final List<ExerciseSet> _sets;
  final List<(int, Map)> _unread;
  final Exercise _exercise;
  final DateTime start;

  @override
  int? order;

  @override
  double? met;

  @override
  String? note;

  int? _rest;

  @override
  int? get rest => _rest;

  @override
  set rest(int? value) {
    _rest = value;
    _spoken.add('rest');
  }

  /// The clearable keys this exercise speaks about, null or not: ones it
  /// arrived with or had assigned. [toMap] sends a null for them, which clears
  /// the server's value; a key it leaves out keeps it.
  final Set<String> _spoken;

  int? _superset;

  @override
  int? get superset => _superset;

  @override
  set superset(int? value) {
    _superset = value;
    _spoken.add('superset');
  }

  String? _pattern;

  @override
  String? get pattern => _pattern;

  @override
  set pattern(String? value) {
    _pattern = value;
    _spoken.add('pattern');
  }

  TargetRange? _totalReps;

  /// A total in a shape this build predates, written back as it came until
  /// [totalReps] is assigned.
  Map? _unreadTotalReps;

  @override
  TargetRange? get totalReps => _totalReps;

  @override
  set totalReps(TargetRange? value) {
    _totalReps = value;
    _unreadTotalReps = null;
    _spoken.add('totalReps');
  }

  new _({
    ExerciseSet? starter,
    DateTime? start,
    required this.id,
    this.order,
    this.met,
    this.note,
    this._rest,
    this._superset,
    this._pattern,
    this._totalReps,
    this._unreadTotalReps,
    Set<String>? spoken,
    required this._exercise,
    List<ExerciseSet>? sets,
    List<(int, Map)>? unread,
  }) : _spoken = {...?spoken},
       start = start ?? DateTime.timestamp(),
       _sets = sets ?? [],
       _unread = unread ?? [] {
    if (starter != null) {
      _sets.add(starter);
    }
  }

  @override
  void add(ExerciseSet set) {
    _sets.add(set);
  }

  @override
  Iterator<ExerciseSet> get iterator => _sets.iterator;

  @override
  bool remove(ExerciseSet set) {
    return _sets.remove(set);
  }

  @override
  Iterable<ExerciseSet> get sets => _sets;

  @override
  List<Map> get unread => [for (final (_, json) in _unread) json];

  @override
  Exercise get exercise => _sets.firstOrNull?.exercise ?? _exercise;

  @override
  double? get total {
    try {
      return _working.map((each) => each.total).reduce((a, b) => (a ?? 0) + (b ?? 0));
    } on StateError {
      return 0;
    }
  }

  Iterable<ExerciseSet> get _working => where((set) => set.setType != .warmup);

  @override
  String toString() {
    return '$runtimeType $_exercise';
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      // an emptied editor row names no exercise, which is how the server tells
      // it from a malformed one
      if (_carriesSets(this)) 'exercise': exercise.toMap(),
      'start': start.toIso8601String(),
      'met': ?met,
      'note': ?note,
      if (rest != null || _spoken.contains('rest')) 'rest': rest,
      if (superset != null || _spoken.contains('superset')) 'superset': superset,
      if (pattern != null || _spoken.contains('pattern')) 'pattern': pattern,
      if (totalReps != null || _unreadTotalReps != null || _spoken.contains('totalReps'))
        'totalReps': totalReps?.toMap() ?? _unreadTotalReps,
      'sets': splice([for (final each in this) each.toMap()], _unread),
    };
  }

  @override
  ExerciseSet? get best {
    try {
      return _working.reduce((one, two) => one >= two ? one : two);
    } on StateError {
      return null;
    }
  }

  @override
  bool get isStarted => any((set) => set.isCompleted);

  @override
  int compareTo(WorkoutExercise other) {
    return switch ((other.order, order)) {
      ((int there, int here)) => here.compareTo(there),
      _ => other.id.compareTo(id),
    };
  }

  @override
  bool get isCompleted => every((set) => set.isCompleted);
}

abstract interface class WorkoutImage implements Comparable<WorkoutImage>, Media, Storable, Model {
  String get workoutId;

  String get key;

  factory fromJson(Map json) = _WorkoutImage.fromJson;

  factory local(String url, String workoutId, Uint8List bytes) {
    final Uri(:String path) = Uri.parse(url);
    return _WorkoutImage(
      workoutId: workoutId,
      // https://<domain>/workouts/<hashed_id>/<image_id>.<ext>
      id: path.split('/').last.split('.').first,
      link: url,
      key: path,
      bytes: bytes,
    );
  }

  factory fromRow(String url, Map row) {
    final Uri(:String path) = Uri.parse(url);
    return _WorkoutImage(
      workoutId: row['workout_id'],
      // https://<domain>/workouts/<hashed_id>/<image_id>.<ext>
      id: row['id'],
      link: url,
      key: path,
    );
  }
}

class _WorkoutImage implements WorkoutImage {
  @override
  final String workoutId;
  @override
  final String id;
  @override
  final String link;
  @override
  final String key;
  @override
  final Uint8List? bytes;

  const new({
    required this.workoutId,
    required this.id,
    required this.link,
    required this.key,
    this.bytes,
  });

  factory fromJson(Map json) {
    return _WorkoutImage(
      workoutId: json['workoutId'],
      id: json['id'],
      link: json['url'],
      key: json['key'],
    );
  }

  @override
  Map<String, dynamic> toRow() {
    return {'workoutId': workoutId, 'id': id, 'url': link, 'key': key};
  }

  @override
  Map<String, dynamic> toMap() => toRow();

  @override
  int compareTo(WorkoutImage other) {
    return other.id.compareTo(id);
  }

  @override
  bool operator ==(Object other) {
    return other is WorkoutImage && key == other.key;
  }

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() {
    return 'Image $id';
  }

  /// Firebase-era workout ids were start timestamps; today's are v7 uuids,
  /// which carry their mint instant. Either era's id yields a createdAt.
  @override
  DateTime? get timestamp => DateTime.tryParse(workoutId) ?? timestampOfUuidV7(workoutId);
}

class _Workout with Iterable<WorkoutExercise>, HasUuid implements Workout {
  final List<WorkoutExercise> _sets;
  final List<(int, Map)> _unread;
  @override
  DateTime start;
  @override
  final String id;
  @override
  String? name;
  @override
  final SplayTreeMap<String, WorkoutImage> images;

  @override
  DateTime? end;

  @override
  double? calories;

  @override
  String? note;

  @override
  List<WorkoutPause> pauses;

  @override
  final String? templateId;

  @override
  final String? programId;

  @override
  final String? loggedBy;

  @override
  final String? loggedByName;

  @override
  final bool synced;

  new _({
    required this.start,
    this.name,
    required this.id,
    List<WorkoutExercise>? exercises,
    List<(int, Map)>? unread,
    this.end,
    this.calories,
    this.note,
    List<WorkoutPause>? pauses,
    this.templateId,
    this.programId,
    this.loggedBy,
    this.loggedByName,
    Map<String, WorkoutImage>? images,
    this.synced = false,
  }) : _sets = exercises ?? <WorkoutExercise>[],
       _unread = unread ?? [],
       pauses = pauses ?? [],
       images = SplayTreeMap.from(images ?? {});

  factory fromJson(Map json) {
    final exercises = _exercises(json['exercises']);
    return _Workout._(
      start: DateTime.parse(json['start']),
      name: json['name'],
      id: json['id'],
      end: DateTime.tryParse(json['end'] ?? ''),
      calories: (json['calories'] as num?)?.toDouble(),
      note: json['note'] as String?,
      pauses: _pauses(json['pauses']),
      templateId: json['templateId'] as String?,
      programId: json['programId'] as String?,
      loggedBy: json['loggedBy'] as String?,
      loggedByName: json['loggedByName'] as String?,
      exercises: exercises.items,
      unread: exercises.unread,
      images: switch (json) {
        {'images': List l} when l.isNotEmpty => SplayTreeMap<String, WorkoutImage>.fromIterables(
          l.map<String>((each) => (each as Map)['id']),
          l.map<WorkoutImage>((each) => WorkoutImage.fromJson(each)),
        ),
        _ => null,
      },
      // Local rows carry synced as an int (0/1). Server responses omit the
      // field entirely — a workout the server returned is synced by definition.
      synced: switch (json['synced']) {
        null => true,
        final value => value == 1 || value == true,
      },
    );
  }

  @override
  void finish(DateTime end) {
    this.end = end;
  }

  @override
  Iterable<WorkoutExercise> get sets => _sets;

  @override
  List<Map> get unread => [for (final (_, json) in _unread) json];

  @override
  bool remove(WorkoutExercise exercise) {
    return _sets.remove(exercise);
  }

  @override
  Iterator<WorkoutExercise> get iterator => _sets.iterator;

  @override
  Map<String, dynamic> toMap() {
    // one `order` sequence over what this build read and what it could not:
    // the server refuses a repeated order, and an unread exercise arrived
    // with the order it had among the others
    final exercises = splice([
      for (final each in where(_carriesSets)) each.toMap(),
    ], _unread);

    return {
      'id': id,
      'name': name,
      'start': start.toIso8601String(),
      'end': end?.toIso8601String(),
      'calories': ?calories,
      // always present, so it can be cleared; a body without the key leaves
      // the stored note alone
      'note': note,
      // always present for the same reason: an empty list is no pauses
      'pauses': pauses.map((pause) => pause.toMap()).toList(),
      // left out when null, so a save never detaches a workout from its
      // program; deleting the template or the program does that
      'templateId': ?templateId,
      'programId': ?programId,
      'loggedBy': ?loggedBy,
      'loggedByName': ?loggedByName,
      'exercises': [
        for (final (order, each) in exercises.indexed) {...each, 'order': order},
      ],
      'images': images.values.map((img) => img.toRow()).toList(),
    };
  }

  @override
  String toString() {
    return switch (name) {
      String n => n,
      null => 'Workout on ${_dateFormat(start)}',
    };
  }

  static String _dateFormat(DateTime d) {
    return '${d.year}-${_pad(d.month)}-${_pad(d.day)}';
  }

  static String _pad(int i) {
    return i.toString().padLeft(2, '0');
  }

  @override
  WorkoutExercise add(Exercise exercise) {
    final ex = WorkoutExercise(starter: ExerciseSet(exercise));
    _sets.add(ex);
    return ex;
  }

  @override
  double? get total {
    try {
      return map((each) => each.total).reduce((a, b) => (a ?? 0) + (b ?? 0));
    } on StateError {
      return null;
    }
  }

  @override
  void swap(WorkoutExercise toInsert, WorkoutExercise before) {
    final toInsertIndex = _sets.indexOf(toInsert);
    final beforeIndex = _sets.indexOf(before);
    final descending = beforeIndex > toInsertIndex;
    final newIndex = descending ? max(beforeIndex - 1, 0) : beforeIndex;

    _sets
      ..remove(toInsert)
      ..insert(newIndex, toInsert);
  }

  @override
  void append(WorkoutExercise exercise) {
    _sets
      ..remove(exercise)
      ..add(exercise);
  }

  @override
  bool get isCompleted => end != null;

  @override
  Duration? get duration {
    return switch (end) {
      DateTime end => end.difference(start) - _paused,
      null => null,
    };
  }

  Duration get _paused => pauses.fold(Duration.zero, (sum, pause) => sum + pause.duration);

  @override
  bool get isStarted => any((exercise) => exercise.isStarted);

  @override
  bool get isValid => isStarted && every((exercise) => exercise.isCompleted);

  @override
  (WorkoutExercise, ExerciseSet)? nextIncomplete(
    WorkoutExercise exercise,
    ExerciseSet last,
  ) {
    return switch (exercise._nextIncomplete(last)) {
      ExerciseSet set => (exercise, set),
      _ => switch (_nextIncomplete(exercise)) {
        WorkoutExercise next => (next, next.first),
        _ => null,
      },
    };
  }

  @override
  WorkoutSummary toSummary() {
    return WorkoutSummary(id: id, name: name);
  }

  @override
  Workout copy({bool sameId = false}) {
    // calories/met describe the original session, and the note
    // and pauses are about that session too, so a copy with a fresh id
    // (repeating a past workout) must not inherit them.
    final workout = _Workout._(
      id: sameId ? id : uuidV7(),
      name: name,
      start: sameId ? start : DateTime.timestamp(),
      calories: sameId ? calories : null,
      note: sameId ? note : null,
      pauses: sameId ? [...pauses] : null,
      // a repeat of a program session is a workout of its own, not the session
      templateId: sameId ? templateId : null,
      programId: sameId ? programId : null,
      // who entered it is about that session; a repeat is the owner's own
      loggedBy: sameId ? loggedBy : null,
      loggedByName: sameId ? loggedByName : null,
      unread: sameId ? [..._unread] : null,
      images: images,
    );

    for (final each in this) {
      if (sameId) {
        workout.append(_same(each));
      } else if (each.isNotEmpty) {
        final exercise = WorkoutExercise(starter: each.first.copy());
        // met describes the original session (dropped, like calories above);
        // a note is an instruction on how to do the exercise, so a repeat carries it.
        exercise
          ..note = each.note
          ..rest = each.rest
          ..superset = each.superset
          ..pattern = each.pattern
          ..totalReps = each.totalReps;

        for (final set in each.skip(1)) {
          exercise.add(set.copy());
        }

        workout.append(exercise);
      }
    }

    if (end case DateTime dt) {
      workout.finish(dt);
    }

    return workout;
  }

  /// [exercise] as it is — id, order, met, note, every set with its id and
  /// state, and the sets this build could not read — for the same session's
  /// copy. The sets are copied, so the two workouts never share one.
  static WorkoutExercise _same(WorkoutExercise exercise) {
    final sets = [for (final set in exercise) set.copy(sameId: true)];
    return switch (exercise) {
      _WorkoutExercise e => _WorkoutExercise._(
        id: e.id,
        start: e.start,
        order: e.order,
        met: e.met,
        note: e.note,
        rest: e.rest,
        superset: e.superset,
        pattern: e.pattern,
        totalReps: e.totalReps,
        unreadTotalReps: e._unreadTotalReps,
        spoken: e._spoken,
        exercise: e._exercise,
        sets: sets,
        unread: [...e._unread],
      ),
      // another implementation: everything the interface carries; its unread
      // sets follow the readable ones, their places unknown
      _ => _WorkoutExercise._(
        id: exercise.id,
        order: exercise.order,
        met: exercise.met,
        note: exercise.note,
        rest: exercise.rest,
        superset: exercise.superset,
        pattern: exercise.pattern,
        totalReps: exercise.totalReps,
        exercise: exercise.exercise,
        sets: sets,
        unread: [
          for (final (index, json) in exercise.unread.indexed) (sets.length + index, json),
        ],
      ),
    };
  }

  @override
  void completeAllSets() {
    for (final each in this) {
      for (final set in each) {
        set.isCompleted = true;
      }
    }
  }

  @override
  void removeEmptySets() {
    forEach(
      (exercise) => exercise.where((set) => !set.isCompleted).toList().forEach(exercise.remove),
    );
    where((exercise) => !_carriesSets(exercise)).toList().forEach(remove);
  }

  @override
  void resolveName(String defaultValue) {
    if (name?.isEmpty ?? true) {
      name = defaultValue;
    }
  }

  @override
  Duration elapsed() => DateTime.now().difference(start) - _paused;
}

extension on Iterable<Completes> {
  Completes? _nextIncomplete(Completes element) {
    try {
      final l = toList();
      return l.sublist(l.indexOf(element)).firstWhere((each) => !each.isCompleted);
    } on StateError {
      return null;
    }
  }
}

abstract interface class ProgressGalleryResponse implements Iterable<WorkoutImage> {
  List<WorkoutImage> get images;

  String? get cursor;

  factory({required List<WorkoutImage> images, String? cursor}) {
    return _ProgressGalleryResponse._(images: images, cursor: cursor);
  }

  factory fromJson(Map json) = _ProgressGalleryResponse.fromJson;
}

class _ProgressGalleryResponse with Iterable<WorkoutImage> implements ProgressGalleryResponse {
  @override
  final List<WorkoutImage> images;
  @override
  final String? cursor;

  const new _({required this.images, this.cursor});

  const new({required this.images, required this.cursor});

  factory fromJson(Map json) {
    return _ProgressGalleryResponse(
      images: switch (json) {
        {'images': List images} => images.map((each) => WorkoutImage.fromJson(each)).toList(),
        _ => [],
      },
      cursor: json['cursor'],
    );
  }

  @override
  Iterator<WorkoutImage> get iterator => images.iterator;
}
