import 'exercise.dart';
import 'misc.dart';
import 'set_target.dart';
import 'uuid.dart';

abstract interface class Completes {
  bool get isCompleted;
}

/// What kind of set this was. Warm-ups are left out of an exercise's records
/// and volume ([WorkoutExercise.best], [WorkoutExercise.total]); drop and
/// failure sets count like any other. Failure and an RPE of 10 are
/// independent: neither implies the other.
enum SetType {
  normal('normal'),
  warmup('warmup'),
  drop('drop'),
  failure('failure');

  /// The wire word, `set_type` on a set.
  final String value;

  new(this.value);

  /// Absent or null is [normal], the type of every set recorded before types
  /// existed; an unknown word is an error.
  factory fromString(String? v) {
    return switch (v) {
      null => normal,
      'normal' => normal,
      'warmup' => warmup,
      'drop' => drop,
      'failure' => failure,
      _ => throw ArgumentError.value(v, 'set_type', 'unknown set type'),
    };
  }

  /// [fromString] for reading stored data: a word this build doesn't know (a
  /// type added after it shipped) reads as [normal] rather than failing the
  /// whole read.
  factory lenient(String? v) {
    return values.firstWhere((type) => type.value == v, orElse: () => normal);
  }
}

/// Which sides of a one-sided exercise a set did. It records what was lifted,
/// never why.
enum SetSides {
  both('both'),
  left('left'),
  right('right');

  /// The wire word, `sides` on a set.
  final String value;

  new(this.value);

  /// How many sides that is.
  int get count => this == both ? 2 : 1;

  /// The sides named [value], or null for a word this build doesn't know.
  static SetSides? tryParse(String? value) {
    return values.where((sides) => sides.value == value).firstOrNull;
  }

  /// For reading stored data: absent, null, or a word this build doesn't know
  /// reads as [both], which every set recorded before sides existed means.
  factory lenient(String? v) => tryParse(v) ?? both;
}

/// A measurement [ExerciseSet.clearMeasurements] can unset, since a null in
/// [ExerciseSet.setMeasurements] keeps the value.
enum ExerciseSetField { weight, reps, duration, distance }

/// A single set of an exercise
abstract interface class ExerciseSet implements Completes, Model, Storable, Comparable<ExerciseSet> {
  /// Client-minted v7 uuid. Firebase-era sets used the [start] timestamp as
  /// their id (and copies staggered starts by a few milliseconds to keep ids
  /// unique); those ids survive in old rows as opaque strings, but identity is
  /// no longer derived from time.
  String get id;

  DateTime get start;

  Exercise get exercise;

  double? get weight;

  int? get reps;

  int? get duration;

  double? get distance;

  @override
  abstract bool isCompleted;

  /// When the set was ticked complete. Together with [start] this bounds the
  /// set's work window, letting clients separate work time from rest time.
  abstract DateTime? completedAt;

  abstract SetType setType;

  /// The `set_type` word a write carries: [setType]'s value, or, when the set
  /// arrived with a word this build doesn't know, that word untouched.
  /// [setType] then reads [SetType.normal], so the set still shows and counts;
  /// assigning [setType] replaces the word. A writer that stores a set's type
  /// keeps this, not [setType]'s value — otherwise an older build rewrites a
  /// newer type as `normal` on its next save.
  String get setTypeValue;

  /// Rate of perceived exertion as the lifter rated it: 1–10 in whole or half
  /// points, null when not rated. Stored as RPE whatever the user reads it as;
  /// reps in reserve is `10 - rpe`, a display choice. Valid on a set of any
  /// category.
  abstract double? rpe;

  /// What a template set aims for, or a logged set aimed for; null when it
  /// aims for nothing in particular. A target is a plan, never part of what
  /// was done: a session started from a template carries its targets to show
  /// beside the values, and a workout's sets keep them on the server as a
  /// template's do. Assigning [SetTarget.none] or null clears it.
  abstract SetTarget? target;

  /// Which sides were done, on a one-sided exercise ([Exercise.oneSided]):
  /// both unless the set says otherwise. A set of any exercise keeps what it
  /// was given; only a one-sided exercise's volume reads it.
  abstract SetSides sides;

  /// The `sides` word a write carries, as [setTypeValue] is for the type:
  /// [sides]' value, or a word this build doesn't know, untouched until
  /// [sides] is assigned.
  String get sidesValue;

  /// How many times volume counts the logged weight: the exercise's
  /// implements, times the sides done when it is one-sided. 1 for a barbell.
  int get multiplier;

  /// What the set adds to volume: weight × reps × [multiplier], for the
  /// categories whose weight is lifted. Null for the others, for assisted
  /// work (its weight is help, not load), and when weight or reps is missing.
  /// [weight] itself, and so [total], stay what was logged.
  double? get volume;

  factory(
    Exercise exercise, {
    String? id,
    DateTime? start,
    int? reps,
    double? weight,
    double? distance,
    int? duration,
    SetType setType = .normal,
    double? rpe,
    SetTarget? target,
    SetSides? sides,
  }) {
    final set =
        _ExerciseSet(
            id: id ?? uuidV7(),
            exercise: exercise,
            start: start ?? DateTime.timestamp(),
          )
          ..setType = setType
          ..rpe = rpe;
    if (target != null) set.target = target;
    if (sides != null) set.sides = sides;
    // Only the measurements that exist for the exercise's category are kept,
    // mirroring [setMeasurements]. Legacy serializers wrote zero-valued
    // defaults into every field; dropping the inapplicable ones at
    // construction is what lets that junk heal as sets round-trip through
    // [fromJson]/[toMap].
    switch (exercise.category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .machine:
      case .barbell:
      case .dumbbell:
        set
          ..weight = weight
          ..reps = reps;
      case .repsOnly:
        set.reps = reps;
      case .cardio:
        set
          ..distance = distance
          ..duration = duration;
      case .duration:
        set.duration = duration;
      case .weightedDistance:
        set
          ..weight = weight
          ..distance = distance;
      case .weightedDuration:
        set
          ..weight = weight
          ..duration = duration;
    }
    return set;
  }

  factory fromJson(Exercise exercise, Map json) {
    final word = json['set_type'] as String?;
    final set =
        ExerciseSet(
            exercise,
            reps: json['reps'],
            id: json['id'],
            weight: switch (json['weight']) {
              num weight => weight.toDouble(),
              _ => null,
            },
            duration: (json['duration'] as num?)?.toInt(),
            distance: (json['distance'] as num?)?.toDouble(),
            start: switch (json['started_at']) {
              String s => DateTime.parse(s),
              DateTime dt => dt,
              _ => DateTime.timestamp(),
            },
            setType: SetType.lenient(word),
            rpe: (json['rpe'] as num?)?.toDouble(),
          )
          ..isCompleted = switch (json['completed']) {
            bool completed => completed,
            1 => true,
            _ => false,
          }
          ..completedAt = switch (json['completed_at']) {
            String s => DateTime.tryParse(s),
            DateTime dt => dt,
            _ => null,
          };
    // the factory above is this file's one implementation; a word it read as
    // normal because it doesn't know it is carried for the next write
    if (word != null && SetType.lenient(word).value != word) {
      (set as _ExerciseSet)._unreadSetType = word;
    }
    if (json.containsKey('target')) {
      set.target = switch (json['target']) {
        final Map target => SetTarget.fromJson(target),
        _ => null,
      };
    }
    if (json.containsKey('sides')) {
      final sides = switch (json['sides']) {
        final String sides => sides,
        _ => null,
      };
      set.sides = SetSides.lenient(sides);
      // as the type's: a word read as both is carried for the next write
      if (sides != null && SetSides.tryParse(sides) == null) (set as _ExerciseSet)._unreadSides = sides;
    }
    return set;
  }

  bool get canBeCompleted;

  /// The figure sets are ranked by, so what an exercise's record is: weight ×
  /// reps for the loaded categories, weight × distance (kg·km) for
  /// [Category.weightedDistance], weight × seconds for
  /// [Category.weightedDuration]. Null when a measurement it needs is missing.
  double? get total;

  Category get category;

  bool operator >(covariant ExerciseSet other);

  bool operator >=(covariant ExerciseSet other);

  bool operator <(covariant ExerciseSet other);

  bool operator <=(covariant ExerciseSet other);

  /// A fresh set with the same measurements, type, [sides] and [target], for repeating
  /// a session or starting one from a template. The [rpe] is a rating of the
  /// original effort, so the copy starts unrated, and it starts incomplete.
  ///
  /// [sameId] instead duplicates the set as it is — id, [start], completion,
  /// [rpe], and a type word this build doesn't know — for a copy of the same
  /// session, where a re-minted id would read to the server as a new set.
  ExerciseSet copy({DateTime? start, bool sameId = false});

  Duration elapsed();

  /// Sets the measurements the set's category has; a null keeps the value.
  void setMeasurements({
    double? weight,
    int? reps,
    int? duration,
    double? distance,
  });

  /// Unsets [fields], leaving the others alone. A cleared set writes as one
  /// that never had the value. A field the category doesn't have is already
  /// unset.
  void clearMeasurements(Set<ExerciseSetField> fields);
}

class _ExerciseSet implements ExerciseSet {
  @override
  final String id;
  @override
  final Exercise exercise;
  @override
  final DateTime start;
  @override
  double? weight;
  @override
  int? reps;
  @override
  int? duration;
  @override
  double? distance;

  new({required this.id, required this.exercise, required this.start});

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'completed': isCompleted,
      'started_at': start.toIso8601String(),
      'completed_at': ?completedAt?.toIso8601String(),
      'reps': ?reps,
      'duration': ?duration,
      'distance': ?distance,
      'weight': ?weight,
      // always present, so a client that knows the fields can clear them; a
      // body without the keys leaves the stored values alone
      'set_type': setTypeValue,
      'rpe': rpe,
      // only on a set that speaks about a target, so a set that never had
      // one writes as it always did; there it is always present, so a target
      // can be cleared, and a body without the key leaves the stored one alone
      if (_speaksTarget) 'target': target?.toMap(),
      // only on a set that speaks about its sides, as with the target: a set
      // read from a store that predates them writes no key, and a body
      // without the key leaves the stored sides alone
      if (_speaksSides) 'sides': sidesValue,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is ExerciseSet && other.id == id;
  }

  @override
  int get hashCode => id.hashCode;

  @override
  int compareTo(covariant ExerciseSet other) {
    return start.compareTo(other.start);
  }

  @override
  Duration elapsed() => DateTime.now().difference(start);

  @override
  bool operator >(covariant ExerciseSet other) {
    return (total ?? 0) > (other.total ?? 0);
  }

  @override
  bool operator >=(covariant ExerciseSet other) {
    return (total ?? 0) >= (other.total ?? 0);
  }

  @override
  bool operator <(covariant ExerciseSet other) {
    return (total ?? 0) < (other.total ?? 0);
  }

  @override
  bool operator <=(covariant ExerciseSet other) {
    return (total ?? 0) <= (other.total ?? 0);
  }

  @override
  bool isCompleted = false;

  @override
  DateTime? completedAt;

  SetType _setType = .normal;

  /// A `set_type` word this build doesn't know, carried as it arrived.
  String? _unreadSetType;

  @override
  SetType get setType => _setType;

  @override
  set setType(SetType type) {
    _setType = type;
    _unreadSetType = null;
  }

  @override
  String get setTypeValue => _unreadSetType ?? _setType.value;

  @override
  double? rpe;

  SetTarget? _target;

  /// Whether this set says anything about a target: it arrived with the key,
  /// or one was assigned.
  bool _speaksTarget = false;

  @override
  SetTarget? get target => _target;

  @override
  set target(SetTarget? target) {
    _target = switch (target) {
      final SetTarget t when !t.isEmpty => t,
      _ => null,
    };
    _speaksTarget = true;
  }

  SetSides _sides = .both;

  /// A `sides` word this build doesn't know, carried as it arrived.
  String? _unreadSides;

  /// Whether this set says anything about its sides: it arrived with the
  /// key, or they were assigned.
  bool _speaksSides = false;

  @override
  SetSides get sides => _sides;

  @override
  set sides(SetSides sides) {
    _sides = sides;
    _unreadSides = null;
    _speaksSides = true;
  }

  @override
  String get sidesValue => _unreadSides ?? _sides.value;

  @override
  int get multiplier => exercise.implementCount * (exercise.oneSided ? sides.count : 1);

  @override
  double? get volume {
    return switch (category) {
      .weightedBodyWeight || .barbell || .dumbbell || .machine => switch ((
        weight,
        reps,
      )) {
        (final double weight, final int reps) => weight * reps * multiplier,
        _ => null,
      },
      .assistedBodyWeight || .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => null,
    };
  }

  @override
  bool get canBeCompleted {
    switch (category) {
      case .assistedBodyWeight:
      case .barbell:
      case .dumbbell:
      case .machine:
        return reps != null && weight != null;
      case .weightedBodyWeight:
      case .repsOnly:
        return reps != null;
      case .cardio:
        return duration != null && distance != null;
      case .duration:
        return duration != null;
      case .weightedDistance:
        return weight != null && distance != null;
      case .weightedDuration:
        return weight != null && duration != null;
    }
  }

  @override
  Category get category => exercise.category;

  @override
  ExerciseSet copy({DateTime? start, bool sameId = false}) {
    return _ExerciseSet(
        id: sameId ? id : uuidV7(),
        exercise: exercise,
        start: start ?? (sameId ? this.start : DateTime.timestamp()),
      )
      ..weight = weight
      ..duration = duration
      ..distance = distance
      ..reps = reps
      ..setType = setType
      .._unreadSetType = _unreadSetType
      ..isCompleted = sameId && isCompleted
      ..completedAt = sameId ? completedAt : null
      ..rpe = sameId ? rpe : null
      .._target = _target
      .._speaksTarget = _speaksTarget
      .._sides = _sides
      .._unreadSides = _unreadSides
      .._speaksSides = _speaksSides;
  }

  @override
  void setMeasurements({
    double? weight,
    int? reps,
    int? duration,
    double? distance,
  }) {
    switch (category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .machine:
      case .barbell:
      case .dumbbell:
        this
          ..weight = weight ?? this.weight
          ..reps = reps ?? this.reps;
      case .repsOnly:
        this.reps = reps ?? this.reps;
      case .cardio:
        this
          ..distance = distance ?? this.distance
          ..duration = duration ?? this.duration;
      case .duration:
        this.duration = duration ?? this.duration;
      case .weightedDistance:
        this
          ..weight = weight ?? this.weight
          ..distance = distance ?? this.distance;
      case .weightedDuration:
        this
          ..weight = weight ?? this.weight
          ..duration = duration ?? this.duration;
    }
  }

  @override
  void clearMeasurements(Set<ExerciseSetField> fields) {
    for (final field in fields) {
      switch (field) {
        case .weight:
          weight = null;
        case .reps:
          reps = null;
        case .duration:
          duration = null;
        case .distance:
          distance = null;
      }
    }
  }

  @override
  Map<String, dynamic> toRow() {
    final measured = category.measurements;
    return {
      'id': id,
      // the category's measurements always, so an update from this row writes
      // a cleared one; none of the others, which a set never holds
      if (measured.contains(ExerciseSetField.reps)) 'reps': reps,
      if (measured.contains(ExerciseSetField.weight)) 'weight': weight,
      if (measured.contains(ExerciseSetField.duration)) 'duration': duration,
      if (measured.contains(ExerciseSetField.distance)) 'distance': distance,
      'completed': isCompleted ? 1 : 0,
    };
  }

  @override
  double? get total {
    switch (category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .barbell:
      case .dumbbell:
      case .machine:
        return switch ((weight, reps)) {
          (double w, int r) => w * r,
          _ => null,
        };
      case .repsOnly:
        return reps?.toDouble();
      case .cardio:
        return switch ((duration, distance)) {
          (int duration, int distance) => duration * distance.toDouble(),
          _ => null,
        };
      case .duration:
        return duration?.toDouble();
      case .weightedDistance:
        return switch ((weight, distance)) {
          (double w, double d) => w * d,
          _ => null,
        };
      case .weightedDuration:
        return switch ((weight, duration)) {
          (double w, int d) => w * d,
          _ => null,
        };
    }
  }

  @override
  String toString() {
    return '$exercise $id';
  }
}

extension on Category {
  /// The measurements a set of this category has; the factory drops the rest.
  Set<ExerciseSetField> get measurements {
    return switch (this) {
      .weightedBodyWeight || .assistedBodyWeight || .machine || .barbell || .dumbbell => const {.weight, .reps},
      .repsOnly => const {.reps},
      .cardio => const {.distance, .duration},
      .duration => const {.duration},
      .weightedDistance => const {.weight, .distance},
      .weightedDuration => const {.weight, .duration},
    };
  }
}
