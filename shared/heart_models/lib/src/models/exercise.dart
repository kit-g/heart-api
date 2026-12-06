import 'package:body_atlas/body_atlas.dart' show MuscleCatalog, MuscleInfo;

import 'misc.dart';
import 'search.dart';
import 'uuid.dart';

abstract interface class ExerciseFilter {
  String get value;
}

enum Category implements ExerciseFilter {
  weightedBodyWeight('Weighted Body Weight'),
  assistedBodyWeight('Assisted Body Weight'),
  repsOnly('Reps Only'),
  cardio('Cardio'),
  duration('Duration'),

  /// A load moved over a distance: farmer's carry, sled push.
  weightedDistance('Weighted Distance'),

  /// A load held for a time: weighted plank, static hold.
  weightedDuration('Weighted Duration'),

  machine('Machine'),
  dumbbell('Dumbbell'),
  barbell('Barbell');

  @override
  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'Weighted Body Weight' => weightedBodyWeight,
      'Assisted Body Weight' => assistedBodyWeight,
      'Reps Only' => repsOnly,
      'Cardio' => cardio,
      'Duration' => duration,
      'Weighted Distance' => weightedDistance,
      'Weighted Duration' => weightedDuration,
      'Machine' => machine,
      'Dumbbell' => dumbbell,
      'Barbell' => barbell,
      _ => throw ArgumentError('Invalid value for Category: $v'),
    };
  }

  @override
  String toString() => value;

  bool get _isWeightCategory {
    return [
      weightedBodyWeight,
      machine,
      dumbbell,
      barbell,
    ].any((each) => each == this);
  }

  bool canSwitchTo(Category other) {
    return _isWeightCategory && other._isWeightCategory;
  }

  /// Whether this category's sets hold a time — what a stopwatch can fill.
  bool get isTimed {
    return switch (this) {
      .duration || .cardio || .weightedDuration => true,
      .repsOnly ||
      .barbell ||
      .dumbbell ||
      .machine ||
      .weightedBodyWeight ||
      .assistedBodyWeight ||
      .weightedDistance => false,
    };
  }

  /// The scale this category's distance is read on. Storage is kilometres for
  /// every category; a carry covers a few tens of metres, which nobody types
  /// or reads as `0.04 km`.
  DistanceScale get distanceScale {
    return switch (this) {
      .weightedDistance => .short,
      .cardio ||
      .duration ||
      .repsOnly ||
      .barbell ||
      .dumbbell ||
      .machine ||
      .weightedBodyWeight ||
      .assistedBodyWeight ||
      .weightedDuration => .long,
    };
  }
}

/// The scale a distance is shown and typed on. Every distance is stored in
/// kilometres; this says only how a stored value reads — metres or yards for
/// [short], kilometres or miles for [long] — so a 40 m carry and a 10 km run
/// both read as the number the lifter would say aloud.
enum DistanceScale {
  /// Metres, or yards under imperial units.
  short,

  /// Kilometres, or miles under imperial units.
  long,
}

enum Target implements ExerciseFilter {
  core('Core'),
  arms('Arms'),
  back('Back'),
  chest('Chest'),
  legs('Legs'),
  shoulder('Shoulders'),
  other('Other'),
  olympic('Olympic'),
  fullBody('Full Body'),
  cardio('Cardio');

  @override
  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'Core' => core,
      'Arms' => arms,
      'Back' => back,
      'Chest' => chest,
      'Legs' => legs,
      'Shoulders' => shoulder,
      'Other' => other,
      'Olympic' => olympic,
      'Full Body' => fullBody,
      'Cardio' => cardio,
      _ => throw ArgumentError('Invalid value for Target: $v'),
    };
  }

  String get icon {
    return switch (this) {
      core => '🏋️',
      arms => '💪',
      back => '🦾',
      chest => '🏋️‍♀️',
      legs => '🦵',
      shoulder => '🤷‍♀️',
      other => '❓',
      olympic => '🏅',
      fullBody => '🤸‍♀️',
      cardio => '❤️',
    };
  }

  /// The muscle group an exercise nobody tagged (one the user made) belongs
  /// to by its target, or null for a target no group answers to.
  MuscleGroupKey? get muscleGroup {
    return switch (this) {
      core => .core,
      arms => .arms,
      back => .back,
      chest => .chest,
      legs => .legs,
      shoulder => .shoulders,
      other || olympic || fullBody || cardio => null,
    };
  }

  @override
  String toString() => value;
}

/// Compressive load carried by the spine.
///
/// Declared in ascending order so [index] comparisons are meaningful — that is
/// what makes "nothing heavier than moderate" expressible as [atMost].
enum AxialLoad {
  none('none'),
  low('low'),
  moderate('moderate'),
  high('high');

  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'none' => none,
      'low' => low,
      'moderate' => moderate,
      'high' => high,
      _ => throw ArgumentError('Invalid value for AxialLoad: $v'),
    };
  }

  /// True when this load is no heavier than [limit].
  bool atMost(AxialLoad limit) => index <= limit.index;

  @override
  String toString() => value;
}

/// How much the movement path is constrained.
enum Stability {
  free('free'),
  supported('supported'),
  machine('machine');

  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'free' => free,
      'supported' => supported,
      'machine' => machine,
      _ => throw ArgumentError('Invalid value for Stability: $v'),
    };
  }

  @override
  String toString() => value;
}

/// Joint loading from ground contact or ballistic deceleration.
enum Impact {
  none('none'),
  low('low'),
  high('high');

  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'none' => none,
      'low' => low,
      'high' => high,
      _ => throw ArgumentError('Invalid value for Impact: $v'),
    };
  }

  bool atMost(Impact limit) => index <= limit.index;

  @override
  String toString() => value;
}

/// Technical demand before the movement can be loaded safely.
enum SkillLevel {
  low('low'),
  moderate('moderate'),
  high('high');

  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'low' => low,
      'moderate' => moderate,
      'high' => high,
      _ => throw ArgumentError('Invalid value for SkillLevel: $v'),
    };
  }

  bool atMost(SkillLevel limit) => index <= limit.index;

  @override
  String toString() => value;
}

/// Movement pattern and objective load attributes for an exercise.
///
/// Two exercises are mutually replaceable when they share a [groups] entry —
/// see [sharesPatternWith]. Everything else here is a fact about the movement,
/// never a recommendation: a lifter protecting their back filters on
/// [AxialLoad], and the library stays free of per-concern policy flags.
///
/// [groups] is deliberately untyped. The vocabulary is enumerated in
/// `content/exercise_library_schema.json`, so content can add a pattern without
/// waiting on an app release.
///
/// Only [fromJson]/[toMap] exist, with no row pair: the snake_case convention
/// governs column names, not the contents of a jsonb blob, so
/// `exercises.movement` is stored camelCased by scripts/library_locales.py and
/// read paths ship it verbatim. Storage and wire are the same shape.
abstract interface class Movement implements Model {
  Iterable<String> get groups;

  AxialLoad get axialLoad;

  Stability get stability;

  bool get unilateral;

  Impact get impact;

  SkillLevel get skill;

  bool get isEmpty;

  /// True when [other] trains at least one of the same movement patterns, and
  /// so is a candidate substitution.
  bool sharesPatternWith(Movement other);

  /// How far [other] sits from this movement across the load attributes, as a
  /// plain sum — smaller is a closer substitute. This is the ranking behind a
  /// substitute list; it says nothing about whether two movements are
  /// substitutes at all, which is [sharesPatternWith].
  ///
  /// [axialLoad], [impact] and [skill] are ordinal, so they contribute the gap
  /// between them; [stability] and [unilateral] are unordered, so they
  /// contribute a flat mismatch. The dimensions are weighted equally, which is
  /// a starting point rather than a claim: nothing downstream may depend on
  /// the absolute numbers, only on the order they produce.
  int distanceTo(Movement other);

  factory fromJson(Map json) = _Movement.fromJson;

  factory empty() => _Movement.empty;
}

class _Movement implements Movement {
  @override
  final List<String> groups;
  @override
  final AxialLoad axialLoad;
  @override
  final Stability stability;
  @override
  final bool unilateral;
  @override
  final Impact impact;
  @override
  final SkillLevel skill;

  const new({
    required this.groups,
    required this.axialLoad,
    required this.stability,
    required this.unilateral,
    required this.impact,
    required this.skill,
  });

  static const empty = _Movement(
    groups: [],
    axialLoad: .none,
    stability: .free,
    unilateral: false,
    impact: .none,
    skill: .low,
  );

  /// Absent keys fall back to the schema defaults. A present but unrecognised
  /// word is a vocabulary this build predates, and the whole annotation then
  /// reads as [empty]: no substitutes and no movement filter matched, which is
  /// the honest reading of an annotation this build cannot interpret — never
  /// "unloaded", and never a failed exercise. Content validity is the publishing
  /// pipeline's job, not a reader's.
  factory fromJson(Map json) {
    try {
      return _Movement._fromJson(json);
    } on ArgumentError {
      return empty;
    }
  }

  factory _fromJson(Map json) {
    return _Movement(
      groups: switch (json['groups']) {
        List l => l.cast<String>(),
        _ => [],
      },
      axialLoad: switch (json['axialLoad']) {
        String s => AxialLoad.fromString(s),
        _ => .none,
      },
      stability: switch (json['stability']) {
        String s => Stability.fromString(s),
        _ => .free,
      },
      unilateral: switch (json['unilateral']) {
        bool b => b,
        1 => true, // sqlite, if the blob is ever flattened
        _ => false,
      },
      impact: switch (json['impact']) {
        String s => Impact.fromString(s),
        _ => .none,
      },
      skill: switch (json['skill']) {
        String s => SkillLevel.fromString(s),
        _ => .low,
      },
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'groups': groups,
      'axialLoad': axialLoad.value,
      'stability': stability.value,
      'unilateral': unilateral,
      'impact': impact.value,
      'skill': skill.value,
    };
  }

  @override
  bool get isEmpty => groups.isEmpty;

  @override
  bool sharesPatternWith(Movement other) {
    return groups.any(other.groups.contains);
  }

  @override
  int distanceTo(Movement other) {
    int gap(int a, int b) => (a - b).abs();
    int mismatch({required bool same}) => same ? 0 : 1;

    return gap(axialLoad.index, other.axialLoad.index) +
        gap(impact.index, other.impact.index) +
        gap(skill.index, other.skill.index) +
        mismatch(same: stability == other.stability) +
        mismatch(same: unilateral == other.unilateral);
  }
}

/// A filter over an exercise's [Movement], carried in the same set as
/// [Category] and [Target] and applied by [Exercise.fits].
///
/// Filters sharing a [dimension] are OR-ed; different dimensions are AND-ed —
/// the shape category and target already have. Two patterns widen the result,
/// a pattern and a skill ceiling narrow it. Dispatch is keyed on [dimension]
/// rather than on the runtime type, so a new dimension needs no change to
/// [Exercise.matchesMovement].
///
/// [value] is an identifier, not copy: the raw pattern key or enum value. A
/// client renders these itself — the wording differs between a sheet, where a
/// section header names the dimension, and an active-filter row, where the
/// chip stands alone next to "Chest" and "Barbell".
abstract class MovementFilter implements ExerciseFilter {
  const new();

  String get dimension;

  @override
  String get value;

  bool matches(Movement movement);
}

/// A movement pattern the exercise must train, e.g. `horizontal_press`.
///
/// Both sides are multi-valued, so this is set intersection rather than
/// equality: an exercise annotated with two patterns matches a filter on
/// either.
class PatternFilter extends MovementFilter {
  final String pattern;

  const new(this.pattern);

  @override
  String get dimension => 'pattern';

  @override
  bool matches(Movement movement) => movement.groups.contains(pattern);

  @override
  String get value => pattern;

  @override
  bool operator ==(Object other) => other is PatternFilter && other.pattern == pattern;

  @override
  int get hashCode => pattern.hashCode;

  @override
  String toString() => value;
}

/// Ceiling on technical demand: [SkillLevel.moderate] admits `low` and
/// `moderate`, never `high`.
///
/// [SkillLevel] is ordinal, so this is a ceiling and not set membership — a
/// lifter asking for moderate means "nothing harder than", not "exactly
/// moderate". Two ceilings in the same set OR to the looser one, which is the
/// sane reading of picking both.
class SkillCeiling extends MovementFilter {
  final SkillLevel limit;

  const new(this.limit);

  @override
  String get dimension => 'skill';

  @override
  bool matches(Movement movement) => movement.skill.atMost(limit);

  @override
  String get value => limit.value;

  @override
  bool operator ==(Object other) => other is SkillCeiling && other.limit == limit;

  @override
  int get hashCode => limit.hashCode;

  @override
  String toString() => value;
}

/// How much the movement path is constrained.
///
/// Categorical — `machine` is not "more" than `free` — so set membership is
/// correct here, unlike the ordinal dimensions.
class StabilityFilter extends MovementFilter {
  final Stability stability;

  const new(this.stability);

  @override
  String get dimension => 'stability';

  @override
  bool matches(Movement movement) => movement.stability == stability;

  @override
  String get value => stability.value;

  @override
  bool operator ==(Object other) => other is StabilityFilter && other.stability == stability;

  @override
  int get hashCode => stability.hashCode;

  @override
  String toString() => value;
}

/// Canonical activity type a session of an exercise is written to the platform
/// health store as (HealthKit / Health Connect).
///
/// The vocabulary is deliberately platform-neutral: the client maps each value
/// to the per-platform enum spelling (`swimming` is `SWIMMING` on iOS and
/// `SWIMMING_POOL` on Android). Session-level activities — cross-training,
/// mixed cardio — are not here on purpose: they describe a workout mixing
/// several exercises and the client derives them.
enum HealthActivity {
  strength('strength'),
  cycling('cycling'),
  cyclingIndoor('cyclingIndoor'),
  elliptical('elliptical'),
  hiking('hiking'),
  rowing('rowing'),
  running('running'),
  runningTreadmill('runningTreadmill'),
  skating('skating'),
  skiing('skiing'),
  snowboarding('snowboarding'),
  swimming('swimming'),
  walking('walking'),
  climbing('climbing'),
  coreTraining('coreTraining'),
  flexibility('flexibility'),
  yoga('yoga'),
  cardioDance('cardioDance'),
  highIntensity('highIntensity'),
  jumpRope('jumpRope'),
  other('other');

  final String value;

  new(this.value);

  factory fromString(String v) {
    return switch (v) {
      'strength' => strength,
      'cycling' => cycling,
      'cyclingIndoor' => cyclingIndoor,
      'elliptical' => elliptical,
      'hiking' => hiking,
      'rowing' => rowing,
      'running' => running,
      'runningTreadmill' => runningTreadmill,
      'skating' => skating,
      'skiing' => skiing,
      'snowboarding' => snowboarding,
      'swimming' => swimming,
      'walking' => walking,
      'climbing' => climbing,
      'coreTraining' => coreTraining,
      'flexibility' => flexibility,
      'yoga' => yoga,
      'cardioDance' => cardioDance,
      'highIntensity' => highIntensity,
      'jumpRope' => jumpRope,
      'other' => other,
      _ => throw ArgumentError('Invalid value for HealthActivity: $v'),
    };
  }

  @override
  String toString() => value;
}

/// How the exercise is represented in the platform health store.
///
/// Optional like [Movement], and absent is the common case: most of the
/// library is lifting, and a user-created exercise has no library entry at
/// all. [resolve] carries the fallback, so an absent annotation is a fact
/// about the library, never a hole in the activity path.
///
/// Only [fromJson]/[toMap] exist for the same reason as [Movement]:
/// `exercises.health` is stored camelCased by scripts/library_locales.py and
/// read paths ship the blob verbatim.
abstract interface class Health implements Model {
  HealthActivity? get activity;

  bool get isEmpty;

  /// The activity a session of an exercise in [category] is written as.
  ///
  /// An explicit annotation wins; otherwise `Cardio`/`Duration` resolve to
  /// [HealthActivity.other] and everything else to [HealthActivity.strength].
  /// The category arm is load-bearing: a custom cardio exercise must never
  /// land in the user's health record as strength training.
  HealthActivity resolve(Category category);

  factory fromJson(Map json) = _Health.fromJson;

  factory empty() {
    return const _Health(activity: null);
  }
}

class _Health implements Health {
  @override
  final HealthActivity? activity;

  const new({required this.activity});

  /// An absent key is the annotated-nowhere common case. A present but
  /// unrecognised word is a vocabulary this build predates and reads as no
  /// annotation, so [resolve] falls back by category — a workout is never
  /// mislabeled in the user's own health record by a guess, and never failed
  /// over a word.
  factory fromJson(Map json) {
    return _Health(
      activity: switch (json['activity']) {
        String s => HealthActivity.values.where((activity) => activity.value == s).firstOrNull,
        _ => null,
      },
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {'activity': ?activity?.value};
  }

  @override
  bool get isEmpty => activity == null;

  @override
  HealthActivity resolve(Category category) {
    return activity ??
        switch (category) {
          .cardio || .duration => .other,
          _ => .strength,
        };
  }
}

abstract interface class MuscleTag implements Model {
  Iterable<String>? get ids;

  Iterable<String>? get groups;

  /// The share of a set each of these muscles receives, when the library
  /// says it differs from the role's default ([MuscleTagging.primaryShare],
  /// [MuscleTagging.secondaryShare]); null otherwise.
  double? get share;

  bool get isEmpty;

  factory fromJson(Map json) {
    return _MuscleTag(
      ids: switch (json['ids']) {
        List l => l.cast<String>(),
        _ => [],
      },
      groups: switch (json['groups']) {
        List l => l.cast<String>(),
        _ => [],
      },
      share: switch (json['share']) {
        num share => share.toDouble(),
        _ => null,
      },
    );
  }

  factory empty() {
    return const _MuscleTag(ids: [], groups: []);
  }
}

class _MuscleTag implements MuscleTag {
  @override
  final List<String>? ids;
  @override
  final List<String>? groups;
  @override
  final double? share;

  const new({required this.ids, required this.groups, this.share});

  @override
  Map<String, dynamic> toMap() {
    return {'ids': ids, 'groups': groups, 'share': ?share};
  }

  @override
  bool get isEmpty => (ids?.isEmpty ?? true) && (groups?.isEmpty ?? true);
}

/// The groups the body map draws, and the key a count or a goal by muscle
/// group uses (`chest`). A library tag may name a group directly; every muscle
/// id it names belongs to exactly one, through [ofMuscle].
enum MuscleGroupKey {
  legs('legs'),
  adductors('adductors'),
  hamstrings('hamstrings'),
  glutes('glutes'),
  arms('arms'),
  neck('neck'),
  back('back'),
  core('core'),
  shoulders('shoulders'),
  chest('chest');

  final String value;

  new(this.value);

  /// The group named [value], or null for a word this build doesn't know.
  static MuscleGroupKey? tryParse(String value) => _byValue[value];

  /// The group muscle [id] belongs to, either side (`pectoralis_major_l`) or
  /// none (`pectoralis_major`), as the body map groups it (`body_atlas`); null
  /// for an id the atlas doesn't know.
  static MuscleGroupKey? ofMuscle(String id) {
    return switch (MuscleCatalog.tryById(id) ?? MuscleCatalog.tryById('${id}_l')) {
      final MuscleInfo info => _byValue[info.group.id],
      null => null,
    };
  }

  static final _byValue = {for (final group in values) group.value: group};
}

abstract interface class MuscleTagging implements Model {
  /// What a set counts for a primary muscle unless the library says otherwise:
  /// all of it.
  static const defaultPrimaryShare = 1.0;

  /// What a set counts for a secondary muscle unless the library says
  /// otherwise: about half, as the volume research counts indirect work.
  static const defaultSecondaryShare = 0.5;

  MuscleTag get primary;

  MuscleTag? get secondary;

  bool get isEmpty;

  /// The share of a set each primary muscle receives.
  double get primaryShare;

  /// The share of a set each secondary muscle receives.
  double get secondaryShare;

  /// The share of one set of this exercise that [muscle] receives: a muscle
  /// id prefix (`triceps_brachii`) or a muscle group (`chest`), which a tag
  /// reaches by naming it or naming a muscle in it. Primary involvement wins
  /// over secondary; a muscle the exercise doesn't tag gets 0.
  double shareOf(String muscle);

  /// The share of one set each [MuscleGroupKey] the tags reach receives: the
  /// groups named, and those of the muscles named. A group reached by both
  /// roles counts once, as primary. Empty when nothing is tagged.
  Map<MuscleGroupKey, double> get groupShares;

  /// The groups the primary tags reach: what [groupShares] counts as primary,
  /// however the shares are set.
  Set<MuscleGroupKey> get primaryGroups;

  factory fromJson(Map json) {
    return _MuscleTagging(
      primary: MuscleTag.fromJson(json['primary'] ?? {}),
      secondary: switch (json) {
        {'secondary': Map m} => MuscleTag.fromJson(m),
        _ => null,
      },
    );
  }

  factory empty() {
    return _MuscleTagging(primary: MuscleTag.empty(), secondary: null);
  }
}

class _MuscleTagging implements MuscleTagging {
  @override
  final MuscleTag primary;
  @override
  final MuscleTag? secondary;

  const new({required this.primary, required this.secondary});

  @override
  Map<String, dynamic> toMap() {
    return {
      'primary': primary.toMap(),
      if (secondary != null) 'secondary': secondary!.toMap(),
    };
  }

  @override
  bool get isEmpty => primary.isEmpty && (secondary?.isEmpty ?? true);

  @override
  double get primaryShare => primary.share ?? MuscleTagging.defaultPrimaryShare;

  @override
  double get secondaryShare => secondary?.share ?? MuscleTagging.defaultSecondaryShare;

  @override
  double shareOf(String muscle) {
    final group = MuscleGroupKey.tryParse(muscle);
    bool tags(MuscleTag? tag) {
      return [...?tag?.ids].any((id) => id.startsWith(muscle)) || (group != null && _groupsOf(tag).contains(group));
    }

    if (tags(primary)) return primaryShare;
    if (tags(secondary)) return secondaryShare;
    return 0;
  }

  @override
  Set<MuscleGroupKey> get primaryGroups => _groupsOf(primary);

  @override
  Map<MuscleGroupKey, double> get groupShares {
    final first = _groupsOf(primary);
    return {
      for (final group in first) group: primaryShare,
      for (final group in _groupsOf(secondary).difference(first)) group: secondaryShare,
    };
  }

  static Set<MuscleGroupKey> _groupsOf(MuscleTag? tag) {
    return {
      ...?tag?.groups?.map(MuscleGroupKey.tryParse).nonNulls,
      ...?tag?.ids?.map(MuscleGroupKey.ofMuscle).nonNulls,
    };
  }
}

abstract interface class Exercise implements Searchable, Model, Comparable<Exercise> {
  /// The identity: the server row's uuid, or the client-minted UUIDv7 for a
  /// custom exercise created offline (the server persists that id on sync).
  String get id;

  /// The env-stable content slug (`bench-press-barbell`) for library
  /// exercises; null for user-created ones. A content/fixture handle, not a
  /// wire reference — saves go by [id].
  String? get key;

  /// Localized display copy for the locale the library was fetched under —
  /// never an identifier.
  String get name;

  Category get category;

  Target get target;

  Asset? get asset;

  Asset? get thumbnail;

  String? get instructions;

  /// Whether a human has reviewed this exercise's copy ([name] and
  /// [instructions]) for the served locale.
  ///
  /// `false` marks machine-authored library copy — the client labels it as
  /// such, in the spirit of being explicit about provenance. `null` is "no
  /// stance": the exercise carries no library-managed copy (user-created
  /// exercises), so there is nothing to label.
  bool? get validated;

  /// Other names lifters search this exercise by in the served locale
  /// (`ohp`, `skull crusher`). Library-managed: empty for user-created
  /// exercises.
  Iterable<String> get aliases;

  bool get hasInfo;

  bool get isMine;

  bool get isArchived;

  MuscleTagging get muscles;

  /// Movement pattern and load attributes. Empty when the library offers no
  /// substitute for this exercise (and for user-created exercises).
  Movement get movement;

  /// Health store representation. Empty for most exercises (and all
  /// user-created ones); read the activity through [activity], never through
  /// the exercise name — [name] is localized copy.
  Health get health;

  /// The activity a session of this exercise is written to the health store
  /// as, annotation or [Health.resolve] fallback.
  HealthActivity get activity;

  /// The requesting user's preferred display unit for this exercise.
  /// `null` falls back to the user's global setting.
  MeasurementUnit? get unitSystem;

  /// The requesting user's preferred rest timer (seconds) for this exercise.
  int? get restTimer;

  /// How many of the logged weight a rep moves at once, `implements` on the
  /// wire: 1, or 2 when the weight is one of a pair, a dumbbell in each hand.
  /// The weight on a set stays the one logged; only volume counts it this many
  /// times ([ExerciseSet.multiplier]).
  int get implementCount;

  /// Whether it is done one side at a time, so a set is its reps on each side
  /// and volume counts it once per side done ([ExerciseSet.sides]).
  bool get oneSided;

  factory fromJson(Map json) = _Exercise.fromJson;

  factory({
    required String name,
    required Category category,
    required Target target,
    String? instructions,
    bool? isMine,
    MuscleTagging? tags,
    Movement? movement,
    Health? health,
    int implementCount = 1,
    bool oneSided = false,
  }) {
    assert(name.isNotEmpty, 'Cannot have an empty name');
    return _Exercise(
      id: uuidV7(),
      name: name,
      category: category,
      target: target,
      instructions: instructions,
      isMine: isMine ?? false,
      muscles: tags ?? MuscleTagging.empty(),
      movement: movement ?? Movement.empty(),
      health: health ?? Health.empty(),
      implementCount: implementCount,
      oneSided: oneSided,
    );
  }

  /// Whether this exercise passes every dimension present in [filters]:
  /// category, target and the movement dimensions ([matchesMovement]).
  /// Filters of one kind are OR-ed, kinds are AND-ed, and a kind with no
  /// filter present passes.
  bool fits(Iterable<ExerciseFilter> filters);

  /// The movement half of [fits]: whether this exercise satisfies every
  /// [MovementFilter.dimension] present in [filters]. Filters that are not
  /// movement filters are ignored.
  ///
  /// An exercise with no annotation never matches an active movement filter.
  /// [Movement.empty] is not neutral — it reads as `skill: low`,
  /// `stability: free`, `axialLoad: none` — so a user-created exercise would
  /// otherwise surface under "low skill" while claiming nothing of the sort.
  bool matchesMovement(Iterable<ExerciseFilter> filters);

  /// How [query] matches this exercise, or null when it doesn't.
  ///
  /// Accent- and case-insensitive, word order free; the English slug matches
  /// in every locale. [glossary] is the served locale's search vocabulary:
  /// with it, a query word may also match through what it stands for.
  SearchMatch? match(String query, {SearchGlossary? glossary});

  /// Whether every word of [query] is part of a word of the name or slug, the
  /// matcher search used before [match]. A hit here is a hit there.
  @override
  @Deprecated(
    'Use match: a non-null result is a hit, and SearchMatch.words is this test.',
  )
  bool contains(String query);

  Exercise copyWith({
    Category? category,
    Target? target,
    Asset? asset,
    Asset? thumbnail,
    bool? isMine,
    String? instructions,
    bool? isArchived,
    MuscleTagging? tags,
    Movement? movement,
    Health? health,
    MeasurementUnit? unitSystem,
    int? implementCount,
    bool? oneSided,
  });
}

class _Exercise implements Exercise {
  @override
  final String id;
  @override
  final String? key;
  @override
  final String name;
  @override
  final Category category;
  @override
  final Target target;
  @override
  final Asset? asset;
  @override
  final Asset? thumbnail;
  @override
  final String? instructions;
  @override
  final bool? validated;
  @override
  final List<String> aliases;
  @override
  final bool isMine;
  @override
  final bool isArchived;
  @override
  final MuscleTagging muscles;
  @override
  final Movement movement;
  @override
  final Health health;
  @override
  final MeasurementUnit? unitSystem;
  @override
  final int? restTimer;
  @override
  final int implementCount;
  @override
  final bool oneSided;

  const new({
    required this.id,
    this.key,
    required this.name,
    required this.category,
    required this.target,
    this.asset,
    this.thumbnail,
    this.instructions,
    this.validated,
    this.aliases = const [],
    this.isMine = false,
    this.isArchived = false,
    required this.muscles,
    required this.movement,
    required this.health,
    this.unitSystem,
    this.restTimer,
    this.implementCount = 1,
    this.oneSided = false,
  });

  factory fromJson(Map json) {
    return _Exercise(
      id: switch (json['id']) {
        final String id => id,
        _ => throw ArgumentError.value(
          json,
          'json',
          'an exercise payload must carry its id',
        ),
      },
      key: json['key'],
      name: json['name'] ?? json['exercise'],
      category: Category.fromString(json['category']),
      target: Target.fromString(json['target']),
      asset: switch (json['asset']) {
        // comes from remote
        Map asset && {'link': String link} => (
          link: link,
          width: asset['width'],
          height: asset['height'],
        ),
        // comes from local SQLite
        String link => (
          link: link,
          width: json['assetWidth'],
          height: json['assetHeight'],
        ) as Asset,
        _ => null,
      },
      thumbnail: switch (json['thumbnail']) {
        // comes from remote
        Map thumb && {'link': String link} => (
          link: link,
          width: thumb['width'],
          height: thumb['height'],
        ),
        // comes from local SQLite
        String link => (
          link: link,
          width: json['thumbnailWidth'],
          height: json['thumbnailHeight'],
        ) as Asset,
        _ => null,
      },
      instructions: json['instructions'],
      validated: switch (json['validated']) {
        bool validated => validated, // API
        1 => true, // local
        0 => false, // local
        _ => null, // no library-managed copy
      },
      aliases: switch (json['aliases']) {
        List l => [...l.whereType<String>()],
        _ => const [],
      },
      isMine: switch (json['own']) {
        bool mine => mine, // API
        1 => true, // local
        _ => false, // local
      },
      isArchived: switch (json['archived']) {
        bool archived => archived, // API
        1 => true, // local
        _ => false, // local
      },
      muscles: MuscleTagging.fromJson(json['muscles'] ?? {}),
      movement: Movement.fromJson(json['movement'] ?? {}),
      health: Health.fromJson(json['health'] ?? {}),
      unitSystem: switch (json['unit_system'] ?? json['unitSystem']) {
        String s => MeasurementUnit.fromString(s),
        _ => null,
      },
      restTimer: switch (json['rest_timer'] ?? json['restTimer']) {
        int s => s,
        _ => null,
      },
      // absent on everything written before the fields existed, which is one
      // implement, both sides at once
      implementCount: switch (json['implements']) {
        final int count when count > 0 => count,
        _ => 1,
      },
      oneSided: switch (json['oneSided'] ?? json['one_sided']) {
        bool oneSided => oneSided, // API
        1 => true, // local
        _ => false,
      },
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'key': ?key,
      'category': category.value,
      'name': name,
      'target': target.value,
      if (instructions != null) 'instructions': instructions,
      if (validated case bool validated) 'validated': validated ? 1 : 0,
      if (aliases.isNotEmpty) 'aliases': aliases,
      if (asset case Asset asset) ...{
        'asset': asset.link,
        'assetHeight': asset.height,
        'assetWidth': asset.width,
      },
      if (thumbnail case Asset thumbnail) ...{
        'thumbnail': thumbnail.link,
        'thumbnailHeight': thumbnail.height,
        'thumbnailWidth': thumbnail.width,
      },
      'own': isMine ? 1 : 0,
      'archived': isArchived ? 1 : 0,
      if (!muscles.isEmpty) 'muscles': muscles.toMap(),
      if (!movement.isEmpty) 'movement': movement.toMap(),
      if (!health.isEmpty) 'health': health.toMap(),
      'unitSystem': ?unitSystem?.name,
      'restTimer': ?restTimer,
      'implements': implementCount,
      'oneSided': oneSided ? 1 : 0,
    };
  }

  @override
  String toString() => name;

  @override
  bool contains(String query) {
    if (query.isEmpty) return true;

    final queryWords = query.normalized().split(RegExp(r'\s+')).map((w) => w.trim());
    final words = [
      ...name.normalized().split(RegExp(r'[\s()]+')),
      // the slug still matches the canonical English wording when the display
      // name is localized
      ...?key?.split('-'),
    ].map((w) => w.trim());

    return queryWords.every(
      (queryWord) => words.any((word) => word.contains(queryWord)),
    );
  }

  @override
  SearchMatch? match(String query, {SearchGlossary? glossary}) {
    final phrase = _words(query).join(' ');
    final nameWords = _words(name);
    if (phrase.isEmpty || nameWords.join(' ').startsWith(phrase)) return .prefix;

    final names = [...nameWords, ...?key?.split('-')];
    final aliasWords = [for (final alias in aliases) ..._words(alias)];

    bool inNames(String word) => names.any((each) => each.contains(word));

    bool standsFor(String word) {
      return switch (glossary?[word]) {
        SearchTerm term => term.words.any((phrase) => _words(phrase).every(inNames)) || term.muscles.any(_trains),
        null => false,
      };
    }

    var worst = SearchMatch.words;
    for (final word in _words(query)) {
      final tier = switch (word) {
        _ when inNames(word) => SearchMatch.words,
        _ when aliasWords.any((each) => each.contains(word)) || standsFor(word) => SearchMatch.vocabulary,
        _
            when word.length >= 4 &&
                [
                  ...names,
                  ...aliasWords,
                ].any((each) => withinOneEdit(word, each)) =>
          SearchMatch.typo,
        _ => null,
      };
      if (tier == null) return null;
      if (tier.compareTo(worst) > 0) worst = tier;
    }
    return worst;
  }

  /// Whether [muscle] — a muscle id prefix or a muscle group — is among this
  /// exercise's primary muscles. Secondary involvement is too broad for
  /// search: every row would answer "bis".
  bool _trains(String muscle) {
    return [...?muscles.primary.ids].any((id) => id.startsWith(muscle)) ||
        [...?muscles.primary.groups].contains(muscle);
  }

  /// The uuid is the identity; [name] is localized display copy and two
  /// locales' views of the same exercise must compare equal.
  @override
  bool operator ==(Object other) {
    return other is Exercise && other.id == id;
  }

  @override
  int get hashCode => id.hashCode;

  @override
  bool fits(Iterable<ExerciseFilter> filters) {
    final categories = filters.whereType<Category>();
    final targets = filters.whereType<Target>();

    final categoryMatches = categories.isEmpty || categories.contains(category);
    final targetMatches = targets.isEmpty || targets.contains(target);

    return categoryMatches && targetMatches && matchesMovement(filters);
  }

  @override
  bool matchesMovement(Iterable<ExerciseFilter> filters) {
    final movementFilters = filters.whereType<MovementFilter>();
    if (movementFilters.isEmpty) return true;
    if (movement.isEmpty) return false;

    final byDimension = <String, List<MovementFilter>>{};
    for (final filter in movementFilters) {
      byDimension.putIfAbsent(filter.dimension, () => []).add(filter);
    }

    return byDimension.values.every(
      (dimension) => dimension.any((filter) => filter.matches(movement)),
    );
  }

  @override
  bool get hasInfo => [asset, instructions, thumbnail].any((attr) => attr != null);

  @override
  HealthActivity get activity => health.resolve(category);

  @override
  int compareTo(Exercise other) {
    return name.toLowerCase().compareTo(other.name.toLowerCase());
  }

  @override
  Exercise copyWith({
    Category? category,
    Target? target,
    Asset? asset,
    Asset? thumbnail,
    bool? isMine,
    String? instructions,
    bool? isArchived,
    MuscleTagging? tags,
    Movement? movement,
    Health? health,
    MeasurementUnit? unitSystem,
    int? restTimer,
    int? implementCount,
    bool? oneSided,
  }) {
    return _Exercise(
      id: id,
      key: key,
      name: name,
      category: category ?? this.category,
      target: target ?? this.target,
      asset: asset ?? this.asset,
      thumbnail: thumbnail ?? this.thumbnail,
      isMine: isMine ?? this.isMine,
      instructions: instructions ?? this.instructions,
      // library-owned provenance flag: carried, never client-mutated
      validated: validated,
      aliases: aliases,
      isArchived: isArchived ?? this.isArchived,
      muscles: tags ?? muscles,
      movement: movement ?? this.movement,
      health: health ?? this.health,
      unitSystem: unitSystem ?? this.unitSystem,
      restTimer: restTimer ?? this.restTimer,
      implementCount: implementCount ?? this.implementCount,
      oneSided: oneSided ?? this.oneSided,
    );
  }
}

typedef ExerciseId = String;

extension ExercisesById on Iterable<Exercise> {
  /// Keyed by the uuid id — the identity that survives localization; `name`
  /// is display copy.
  Map<ExerciseId, Exercise> get byId {
    return {for (final each in this) each.id: each};
  }
}

List<String> _words(String s) => searchNormalized(s).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
typedef Asset = ({String link, int? width, int? height});

extension on String {
  /// Strip dashes and other common symbols to make search more forgiving.
  /// Keeps letters (any script — display names are localized), numbers, and
  /// spaces.
  String normalized() {
    return toLowerCase().replaceAll(
      RegExp(r'[^\p{L}\p{N}\s]', unicode: true),
      '',
    );
  }
}
