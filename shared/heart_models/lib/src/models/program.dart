import 'dart:convert';
import 'dart:math';

import 'misc.dart';
import 'set_target.dart';

/// What counts as a missed session for a rule (heart-api#228).
enum MissWhen {
  /// A working set short of its target.
  anySet('anySet'),

  /// The AMRAP set short of its minimum; any set, when the session has none.
  amrap('amrap'),

  /// Reps across the working sets under [MissRule.floor] (by default, under
  /// the sum of the targets' minimums).
  totalReps('totalReps');

  /// The `when` on the wire.
  final String value;

  new(this.value);

  factory fromString(String value) {
    return values.firstWhere(
      (each) => each.value == value,
      orElse: () => throw ArgumentError.value(value, 'when', 'unknown miss'),
    );
  }
}

/// What a miss does: the base holds, and after [after] misses in a row it
/// drops by [cut], a share of itself. On assisted work it rises by it instead,
/// to more help.
final class MissRule implements Model {
  static const defaultAfter = 3;
  static const defaultCut = 0.1;

  final MissWhen when;
  final int? floor;
  final int after;
  final num cut;

  const new({this.when = .anySet, this.floor, this.after = defaultAfter, this.cut = defaultCut});

  factory fromJson(Map json) {
    return MissRule(
      when: switch (json['when']) {
        null => .anySet,
        final String word => MissWhen.fromString(word),
        final other => throw ArgumentError.value(other, 'when', 'unknown miss'),
      },
      floor: switch (json['floor']) {
        null => null,
        final int floor when floor >= 1 => floor,
        final other => throw ArgumentError.value(other, 'floor', 'a whole number of reps'),
      },
      after: switch (json['after']) {
        null => defaultAfter,
        final int after when after >= 1 => after,
        final other => throw ArgumentError.value(other, 'after', 'a whole number of at least 1'),
      },
      cut: switch (json['cut']) {
        null => defaultCut,
        final num cut when cut >= 0 && cut < 1 => cut,
        final other => throw ArgumentError.value(other, 'cut', 'a share from 0 to below 1'),
      },
    );
  }

  @override
  Map<String, dynamic> toMap() => {'when': when.value, 'floor': ?floor, 'after': after, 'cut': cut};
}

/// One row of an AMRAP table: [reps] or more on the AMRAP set moves the base by
/// [step]. Zero holds; below zero cuts.
final class AmrapStep implements Model {
  final int reps;
  final num step;

  const new({required this.reps, required this.step});

  factory fromJson(Map json) {
    return AmrapStep(
      reps: switch (json['reps']) {
        final int reps when reps >= 0 => reps,
        final other => throw ArgumentError.value(other, 'reps', 'a whole number of reps'),
      },
      step: switch (json['step']) {
        final num step => step,
        final other => throw ArgumentError.value(other, 'step', 'a number'),
      },
    );
  }

  @override
  Map<String, dynamic> toMap() => {'reps': reps, 'step': step};
}

/// What a [GrowthRule]'s base is a number of.
///
/// A stored base doesn't say, so an exercise moved from a rule that grows one
/// measure to a rule that grows another keeps a number that would be misread:
/// 60 kilograms as 60 more reps. Whoever changes the rule that way writes the
/// new one's first base with it: zero for [reps], the weight to start from for
/// [weight].
enum BaseMeasure { weight, length, reps }

/// How one exercise's base grows over a program: what is raised, and when.
///
/// The base is the one number a rule grows: the training max under
/// [ShareOfMax], the working weight under [AddWeight], [RangeThenWeight] and
/// [EffortThenWeight], the duration or distance under [Longer], the reps added
/// to each set's target under [MoreReps]. [NoGrowth] leaves the sets as written. What a session does to it is `Progression.next`.
///
/// [fromJson] is strict about what it knows: an unknown kind, a missing
/// parameter or one out of range is an [ArgumentError], and [Program.fromJson]
/// carries such a rule as it arrived. A field it doesn't know is kept in
/// [extra] and written back, so a newer field survives an older build's save.
sealed class GrowthRule implements Model {
  /// Fields this build doesn't know, as they arrived.
  final Map<String, Object?> extra;

  const new({this.extra = const {}});

  /// The `kind` on the wire.
  String get kind;

  /// What this rule's base is a number of; null for a rule that keeps none.
  BaseMeasure? get grows => switch (this) {
    AddWeight() || RangeThenWeight() || EffortThenWeight() || Stages() || ShareOfMax() => .weight,
    Longer() => .length,
    MoreReps() => .reps,
    NoGrowth() || Ladder() => null,
  };

  /// What a miss does, for a rule that grows a weight; null for the others.
  MissRule? get miss => null;

  /// The step by the AMRAP set's reps, highest [AmrapStep.reps] met first;
  /// empty uses the rule's own step.
  List<AmrapStep> get amrap => const [];

  Map<String, dynamic> get _parameters;

  factory fromJson(Map json) {
    Map<String, Object?> rest(Set<String> known) => {
      for (final MapEntry(:key, :value) in json.entries)
        if (!known.contains(key) && key != 'kind') '$key': value,
    };
    MissRule? miss() => switch (json['miss']) {
      null => null,
      final Map miss => MissRule.fromJson(miss),
      final other => throw ArgumentError.value(other, 'miss', 'an object'),
    };
    List<AmrapStep> amrap() => switch (json['amrap']) {
      null => const [],
      final List table => [
        for (final row in table)
          switch (row) {
            final Map row => AmrapStep.fromJson(row),
            _ => throw ArgumentError.value(row, 'amrap', 'a list of {reps, step}'),
          },
      ],
      final other => throw ArgumentError.value(other, 'amrap', 'a list of {reps, step}'),
    };
    const weighted = {'step', 'miss', 'amrap'};
    return switch (json['kind']) {
      NoGrowth.key => NoGrowth(extra: rest(const {})),
      AddWeight.key => AddWeight(
        step: _positive(json, 'step'),
        miss: miss(),
        amrap: amrap(),
        extra: rest(weighted),
      ),
      RangeThenWeight.key => RangeThenWeight(
        step: _positive(json, 'step'),
        miss: miss(),
        amrap: amrap(),
        extra: rest(weighted),
      ),
      EffortThenWeight.key => EffortThenWeight(
        step: _positive(json, 'step'),
        rir: switch (json['rir']) {
          null => const [],
          final List weeks when weeks.isNotEmpty && weeks.length <= EffortThenWeight.maxWeeks => [
            for (final week in weeks)
              switch (week) {
                final num rir when rir >= 0 && rir <= EffortThenWeight.mostReserve && rir * 2 == (rir * 2).truncate() =>
                  rir,
                _ => throw ArgumentError.value(week, 'rir', 'reps in reserve from 0 to 9, in halves'),
              },
          ],
          final other => throw ArgumentError.value(other, 'rir', 'one to 52 weeks of reps in reserve'),
        },
        miss: miss(),
        amrap: amrap(),
        extra: rest(const {'rir', ...weighted}),
      ),
      Longer.key => Longer(step: _positive(json, 'step'), extra: rest(const {'step'})),
      MoreReps.key => MoreReps(
        step: switch (json['step']) {
          final int step when step >= 1 => step,
          final other => throw ArgumentError.value(other, 'step', 'a whole number of reps of at least 1'),
        },
        top: switch (json['top']) {
          null => null,
          final int top when top >= 1 => top,
          final other => throw ArgumentError.value(other, 'top', 'a whole number of reps of at least 1'),
        },
        extra: rest(const {'step', 'top'}),
      ),
      Ladder.key => Ladder.fromParameters(json, extra: rest(const {'rungs', 'top', 'bottom'})),
      Stages.key => Stages(
        stages: switch (json['stages']) {
          final List stages when stages.length >= 2 && stages.length <= Stages.maxStages => [
            for (final stage in stages)
              switch (stage) {
                final Map stage => Stage.fromJson(stage),
                _ => throw ArgumentError.value(stage, 'stages', 'a list of {sets, reps, amrap?}'),
              },
          ],
          final other => throw ArgumentError.value(other, 'stages', 'two to twenty {sets, reps, amrap?}'),
        },
        step: _positive(json, 'step'),
        // moving on the first miss is the default, also when the miss rule
        // says only what the cut is
        miss: switch (json['miss']) {
          final Map miss when !miss.containsKey('after') => MissRule.fromJson({...miss, 'after': 1}),
          _ => miss(),
        },
        amrap: amrap(),
        extra: rest(const {'stages', ...weighted}),
      ),
      ShareOfMax.key => ShareOfMax(
        waves: switch (json['waves']) {
          final List waves when waves.isNotEmpty => [for (final wave in waves) _wave(wave)],
          _ => throw ArgumentError.value(json['waves'], 'waves', 'a non-empty list of weeks'),
        },
        step: _positive(json, 'step'),
        missCut: switch (json['missCut']) {
          null => ShareOfMax.defaultMissCut,
          final num cut when cut > 0 && cut < 1 => cut,
          final other => throw ArgumentError.value(other, 'missCut', 'a share between 0 and 1'),
        },
        misses: switch (json['misses']) {
          null => ShareOfMax.defaultMisses,
          final int misses when misses >= 1 => misses,
          final other => throw ArgumentError.value(other, 'misses', 'a whole number of at least 1'),
        },
        explicitMiss: miss(),
        amrap: amrap(),
        extra: rest(const {'waves', 'step', 'missCut', 'misses', 'miss', 'amrap'}),
      ),
      final other => throw ArgumentError.value(other, 'kind', 'unknown growth rule'),
    };
  }

  @override
  Map<String, dynamic> toMap() => {...extra, 'kind': kind, ..._parameters};

  @override
  bool operator ==(Object other) {
    return other is GrowthRule && jsonEncode(other.toMap()) == jsonEncode(toMap());
  }

  @override
  int get hashCode => jsonEncode(toMap()).hashCode;

  @override
  String toString() => 'GrowthRule(${toMap()})';
}

Map<String, dynamic> _weighted(num step, MissRule? miss, List<AmrapStep> amrap) {
  return {
    'step': step,
    'miss': ?miss?.toMap(),
    if (amrap.isNotEmpty) 'amrap': [for (final row in amrap) row.toMap()],
  };
}

/// The sets stay as written, every time.
final class NoGrowth extends GrowthRule {
  static const key = 'none';

  const new({super.extra});

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => const {};
}

/// The working weight goes up by [step] kilograms after every session that
/// makes its targets.
final class AddWeight extends GrowthRule {
  static const key = 'addWeight';

  final num step;
  final MissRule? _miss;
  @override
  final List<AmrapStep> amrap;

  const new({required this.step, this._miss, this.amrap = const [], super.extra});

  /// A miss holds; three in a row cut 10% unless the rule says otherwise.
  @override
  MissRule get miss => _miss ?? const MissRule();

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => _weighted(step, _miss, amrap);
}

/// The working weight goes up by [step] kilograms once every set reaches the
/// top of its rep range. The range is the session's set target, never the rule's.
final class RangeThenWeight extends GrowthRule {
  static const key = 'rangeThenWeight';

  final num step;
  final MissRule? _miss;
  @override
  final List<AmrapStep> amrap;

  const new({required this.step, this._miss, this.amrap = const [], super.extra});

  @override
  MissRule get miss => _miss ?? const MissRule();

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => _weighted(step, _miss, amrap);
}

/// The working weight goes up by [step] kilograms once every set reaches the
/// top of its rep range at or under the effort it asks for (heart-api#495).
///
/// The effort asked is the set target's `rir`, reps in reserve; the effort
/// given is the set's own rating (`10 - rpe`). A set rated harder than asked
/// holds the weight. So does one that asks for an effort and wasn't rated:
/// the rule reads the rating and never guesses it. A set that asks for none
/// is judged on its reps alone, as under [RangeThenWeight].
///
/// [rir], when the rule has it, is the effort asked by program week, repeating
/// the way a wave does: 3, 2, 1, 0, then an easy week. A planned session's
/// plain working sets take the week's ([reserveOf]) in place of their own;
/// a failure or drop set, which names its own effort, takes none.
final class EffortThenWeight extends GrowthRule {
  static const key = 'effortThenWeight';

  /// The longest [rir] a rule may carry: a year of weeks.
  static const maxWeeks = 52;

  /// The most reps in reserve a rating can say: the easiest is an RPE of 1.
  static const mostReserve = 9;

  final num step;

  /// Reps in reserve by program week, each 0 to [mostReserve] in halves;
  /// empty leaves the sets' own targets as written.
  final List<num> rir;
  final MissRule? _miss;
  @override
  final List<AmrapStep> amrap;

  const new({required this.step, this.rir = const [], this._miss, this.amrap = const [], super.extra});

  @override
  MissRule get miss => _miss ?? const MissRule();

  /// The reps in reserve program [week] asks for, counting from 1; null when
  /// the rule names none. A [lighter] week asks for the easiest the rule
  /// names, whichever week it falls on: one taken on a hard week is still a
  /// lighter one.
  num? reserveOf(int week, {bool lighter = false}) {
    if (rir.isEmpty) return null;
    return lighter ? rir.reduce(max) : rir[(week - 1) % rir.length];
  }

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => {
    ..._weighted(step, _miss, amrap),
    if (rir.isNotEmpty) 'rir': rir,
  };
}

/// The duration (seconds) or distance (kilometres) goes up by [step] after
/// every completed cycle. Which one is the set target's measure; without a
/// target, distance for an exercise logged by weight and distance, duration
/// for everything else (a walk's minutes).
final class Longer extends GrowthRule {
  static const key = 'longer';

  final num step;

  const new({required this.step, super.extra});

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => {'step': step};
}

/// Every set's reps target goes up by [step] once every working set makes its
/// own, the top of its range where it has one (heart-api#562). For work logged
/// by reps alone, though it runs on anything that logs reps.
///
/// The base is the reps added so far, not a target: sets of 10, 8 and 6 at a
/// base of 2 aim at 12, 10 and 8. So it starts at nothing, needs no first
/// value, and an edited template is added to as it now stands. The weight stays
/// as written. A miss holds, and never cuts.
final class MoreReps extends GrowthRule {
  static const key = 'moreReps';

  final int step;

  /// Where a target stops growing, if anywhere. The exercise holds once every
  /// set aims there. A set written above it stays as written.
  final int? top;

  const new({required this.step, this.top, super.extra});

  /// [reps] with [added] on both ends, held to [top].
  TargetRange grown(TargetRange reps, num added) {
    num grow(num value) => switch (top) {
      final int top => max(value, min(value + added, top)),
      null => value + added,
    };
    return TargetRange(
      min: grow(reps.min),
      max: switch (reps.max) {
        final num most => grow(most),
        null => null,
      },
      amrap: reps.amrap,
    );
  }

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => {'step': step, 'top': ?top};
}

/// Progress by moving to a harder exercise, not by adding load (heart-api#231):
/// wall → incline → floor push-up. When every working set reaches [top] reps,
/// the session's exercise advances to the next of [rungs] and its targets
/// restart at [bottom]. The last rung grows by reps alone.
final class Ladder extends GrowthRule {
  static const key = 'ladder';

  /// Exercise ids, easiest first.
  final List<String> rungs;
  final int top;
  final int bottom;

  const new({required this.rungs, required this.top, required this.bottom, super.extra});

  factory fromParameters(Map json, {Map<String, Object?> extra = const {}}) {
    final rungs = switch (json['rungs']) {
      final List rungs when rungs.length >= 2 && rungs.every((rung) => rung is String) => [
        for (final rung in rungs) rung as String,
      ],
      final other => throw ArgumentError.value(other, 'rungs', 'two or more exercise ids'),
    };
    if (rungs.toSet().length != rungs.length) throw ArgumentError.value(rungs, 'rungs', 'each rung once');
    final top = switch (json['top']) {
      final int top when top >= 2 => top,
      final other => throw ArgumentError.value(other, 'top', 'a whole number of reps of at least 2'),
    };
    final bottom = switch (json['bottom']) {
      final int bottom when bottom >= 1 && bottom < top => bottom,
      final other => throw ArgumentError.value(other, 'bottom', 'a whole number of reps below top'),
    };
    return Ladder(rungs: rungs, top: top, bottom: bottom, extra: extra);
  }

  /// The rung after [exercise], or null on the last one or off the ladder.
  String? after(String exercise) {
    final at = rungs.indexOf(exercise);
    return at < 0 || at == rungs.length - 1 ? null : rungs[at + 1];
  }

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => {'rungs': rungs, 'top': top, 'bottom': bottom};
}

/// Progress through set schemes on a miss, not only through weight
/// (heart-api#256): 5×3+ → 6×2+ → 10×1+ at the same weight. A run of misses
/// ([miss], one by default) moves the exercise to the next of [stages]; one on
/// the last stage cuts the base by the miss rule's cut and starts over from the
/// first. A session that makes its targets grows the base by [step], or by the
/// [amrap] table. The stage an exercise is on is the latest
/// [ProgramActionKind.stage] for it ([currentStages]), the first without one.
final class Stages extends GrowthRule {
  static const key = 'stages';

  static const maxStages = 20;

  /// Two to [maxStages], in the order a miss moves through them.
  final List<Stage> stages;
  final num step;
  final MissRule? _miss;
  @override
  final List<AmrapStep> amrap;

  const new({required this.stages, required this.step, this._miss, this.amrap = const [], super.extra});

  /// Any set short moves on, the first time, unless the rule says otherwise.
  @override
  MissRule get miss => _miss ?? const MissRule(after: 1);

  /// Stage [index], held to the list: an index past it, from a rule edited
  /// shorter since, is the last stage.
  Stage stage(int index) => stages[index.clamp(0, stages.length - 1)];

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters => {
    'stages': [for (final stage in stages) stage.toMap()],
    ..._weighted(step, _miss, amrap),
  };
}

/// One set scheme of a [Stages] rule: [sets] sets of [reps], the last one as
/// many as possible when [amrap] ("5×3+").
final class Stage implements Model {
  final int sets;
  final int reps;
  final bool amrap;

  const new({required this.sets, required this.reps, this.amrap = false});

  factory fromJson(Map json) {
    final sets = switch (json['sets']) {
      final int sets when sets >= 1 && sets <= 20 => sets,
      final other => throw ArgumentError.value(other, 'sets', 'a whole number from 1 to 20'),
    };
    final reps = switch (json['reps']) {
      final int reps when reps >= 1 && reps <= 100 => reps,
      final other => throw ArgumentError.value(other, 'reps', 'a whole number from 1 to 100'),
    };
    final amrap = switch (json['amrap']) {
      null => false,
      final bool amrap => amrap,
      final other => throw ArgumentError.value(other, 'amrap', 'true or false'),
    };
    return Stage(sets: sets, reps: reps, amrap: amrap);
  }

  @override
  Map<String, dynamic> toMap() => {'sets': sets, 'reps': reps, if (amrap) 'amrap': true};

  @override
  bool operator ==(Object other) => other is Stage && other.sets == sets && other.reps == reps && other.amrap == amrap;

  @override
  int get hashCode => Object.hash(sets, reps, amrap);
}

/// Sets as a share of a training max that changes by program week, 5/3/1 style.
///
/// [waves] has one entry per program week and repeats: week 5 of a four-week
/// wave is its first week again. Each entry is applied to the session's working
/// sets in order. At the end of each wave the max grows by [step] kilograms
/// (or by the [amrap] table), and after [misses] AMRAP sets short in a row it
/// drops by [missCut] of itself.
final class ShareOfMax extends GrowthRule {
  static const key = 'shareOfMax';
  static const defaultMissCut = 0.1;
  static const defaultMisses = 2;

  final List<List<WaveSet>> waves;
  final num step;
  final num missCut;
  final int misses;
  final MissRule? _explicitMiss;
  @override
  final List<AmrapStep> amrap;

  const new({
    required this.waves,
    required this.step,
    this.missCut = defaultMissCut,
    this.misses = defaultMisses,
    this._explicitMiss,
    this.amrap = const [],
    super.extra,
  });

  /// A `miss` on the wire wins; otherwise [misses] AMRAP sets short in a row
  /// cut [missCut].
  @override
  MissRule get miss => _explicitMiss ?? MissRule(when: .amrap, after: misses, cut: missCut);

  /// The sets of program [week], counting from 1.
  List<WaveSet> week(int week) => waves[(week - 1) % waves.length];

  /// Whether program [week] closes a wave: the max moves only then.
  bool closesWave(int week) => week % waves.length == 0;

  @override
  String get kind => key;

  @override
  Map<String, dynamic> get _parameters {
    return {
      'waves': [
        for (final wave in waves) [for (final set in wave) set.toMap()],
      ],
      'step': step,
      'missCut': missCut,
      'misses': misses,
      'miss': ?_explicitMiss?.toMap(),
      if (amrap.isNotEmpty) 'amrap': [for (final row in amrap) row.toMap()],
    };
  }
}

/// One working set of a [ShareOfMax] week: [share] of the training max for
/// [reps], or at least [reps] when [amrap]. A [supplemental] set (a
/// first-set-last 5×5) takes its share like the others but never counts for
/// the AMRAP, a miss or a bump.
final class WaveSet implements Model {
  final num share;
  final int reps;
  final bool amrap;
  final bool supplemental;

  const new({required this.share, required this.reps, this.amrap = false, this.supplemental = false});

  factory fromJson(Map json) {
    return WaveSet(
      share: switch (json['share']) {
        final num share when share > 0 && share <= 2 => share,
        final other => throw ArgumentError.value(other, 'share', 'a share of the max, above 0 and at most 2'),
      },
      reps: switch (json['reps']) {
        final int reps when reps >= 1 => reps,
        final other => throw ArgumentError.value(other, 'reps', 'a whole number of at least 1'),
      },
      amrap: switch (json['amrap']) {
        null || false => false,
        true => true,
        final other => throw ArgumentError.value(other, 'amrap', 'a boolean'),
      },
      supplemental: switch (json['supplemental']) {
        null || false => false,
        true => true,
        final other => throw ArgumentError.value(other, 'supplemental', 'a boolean'),
      },
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {'share': share, 'reps': reps, if (amrap) 'amrap': true, if (supplemental) 'supplemental': true};
  }
}

List<WaveSet> _wave(Object? wave) {
  return switch (wave) {
    final List sets when sets.isNotEmpty => [
      for (final set in sets)
        switch (set) {
          final Map set => WaveSet.fromJson(set),
          _ => throw ArgumentError.value(set, 'waves', 'a wave set is an object'),
        },
    ],
    _ => throw ArgumentError.value(wave, 'waves', 'each week is a non-empty list of sets'),
  };
}

num _positive(Map json, String key) {
  return switch (json[key]) {
    final num value when value > 0 => value,
    final other => throw ArgumentError.value(other, key, 'a number above 0'),
  };
}

/// A lighter week a program schedules (heart-api#229): every [every]th cycle,
/// the sheet takes [load] of each target's weight and [volume] of its sets.
/// Nothing moves and nothing counts as a miss in it. Deloads reduce, never
/// stop.
final class Deload implements Model {
  static const defaultLoad = 0.9;
  static const defaultVolume = 0.5;

  final int every;
  final num load;
  final num volume;

  const new({required this.every, this.load = defaultLoad, this.volume = defaultVolume});

  factory fromJson(Map json) {
    num share(String key, num fallback) => switch (json[key]) {
      null => fallback,
      final num value when value > 0 && value <= 1 => value,
      final other => throw ArgumentError.value(other, key, 'a share above 0 and at most 1'),
    };
    return Deload(
      every: switch (json['every']) {
        final int every when every >= 2 && every <= 52 => every,
        final other => throw ArgumentError.value(other, 'every', 'a whole number of cycles from 2 to 52'),
      },
      load: share('load', defaultLoad),
      volume: share('volume', defaultVolume),
    );
  }

  /// Whether program [week] is one of the lighter ones.
  bool lightens(int week) => week % every == 0;

  @override
  Map<String, dynamic> toMap() => {'every': every, 'load': load, 'volume': volume};

  @override
  bool operator ==(Object other) =>
      other is Deload && other.every == every && other.load == load && other.volume == volume;

  @override
  int get hashCode => Object.hash(every, load, volume);
}

/// One block of a program (heart-api#233): its own [sessions] (template ids, in
/// order) for [cycles] program weeks, then the next phase. The last phase may
/// leave [cycles] out and repeat.
final class ProgramPhase implements Model {
  final String? name;
  final List<String> sessions;
  final int? cycles;

  const new({this.name, required this.sessions, this.cycles});

  factory fromJson(Map json) {
    return ProgramPhase(
      name: switch (json['name']) {
        null => null,
        final String name when name.trim().isNotEmpty && name.length <= 100 => name,
        final other => throw ArgumentError.value(other, 'name', 'a name of at most 100 characters'),
      },
      sessions: switch (json['sessions']) {
        final List ids when ids.isNotEmpty && ids.every((id) => id is String) => [for (final id in ids) id as String],
        final other => throw ArgumentError.value(other, 'sessions', 'one session id or more'),
      },
      cycles: switch (json['cycles']) {
        null => null,
        final int cycles when cycles >= 1 && cycles <= 104 => cycles,
        final other => throw ArgumentError.value(other, 'cycles', 'a whole number of weeks from 1 to 104'),
      },
    );
  }

  @override
  Map<String, dynamic> toMap() => {'name': ?name, 'sessions': sessions, 'cycles': ?cycles};
}

/// A test session (heart-api#233): a workout of it sets the bases of the
/// exercises it tested to [share] of an estimated max (`Progression.test`).
final class ProgramTest implements Model {
  static const defaultShare = 0.9;

  final num share;

  const new({this.share = defaultShare});

  factory fromJson(Map json) {
    return ProgramTest(
      share: switch (json['share']) {
        null => defaultShare,
        final num share when share > 0 && share <= 1 => share,
        final other => throw ArgumentError.value(other, 'share', 'a share above 0 and at most 1'),
      },
    );
  }

  @override
  Map<String, dynamic> toMap() => {'share': share};
}

/// A field of a [Program] that can be left unset, for [Program.without].
enum ProgramField { note, perWeek, weeks, constraint, deload, phases, tests }

/// Templates on a plan, with targets that grow (heart-api#86). The design is
/// `docs/2026-10-13.programs.md`.
///
/// A program owns its sessions: they are the user's templates carrying its id,
/// in [sessions] order. Where the user stands (the week, the next session) is
/// computed from workouts, skips and program actions, never stored here.
abstract interface class Program implements Model {
  String? get id;

  String get name;

  String? get note;

  /// The library program this one was copied from, when it was.
  String? get source;

  /// The weekly target, in sessions. Never enforced on the calendar, but a
  /// program with fewer sessions than this goes round them to fill a program
  /// week ([ProgramPosition.of]), so it sets how many workouts such a week
  /// takes, and editing it changes the filled weeks behind.
  int? get perWeek;

  /// Preferred ISO weekdays (1 Monday … 7 Sunday): a hint for reminders and for
  /// which session to suggest, never a gate.
  Set<int> get days;

  /// The length in program weeks; null runs on.
  int? get weeks;

  /// The growth rule of each exercise, by exercise id, or of one occurrence of
  /// it, by its slot (a template exercise id), when a lift has two jobs: the
  /// squat heavy on Monday and for volume on Thursday (heart-api#256). An
  /// exercise without one is done as written. [ruleFor] picks.
  Map<String, GrowthRule> get rules;

  /// The rule for [exerciseId] at [slot]: the slot's own, else the exercise's.
  GrowthRule? ruleFor(String exerciseId, {String? slot});

  /// [byKey]'s entry for [exerciseId] at [slot], keyed as `currentBases` and
  /// `currentStages` key them: the slot's own, else the exercise's. A slot
  /// with a rule of its own keeps its own base and stage, so it never falls
  /// back to the exercise's: a tier-two squat isn't planned at the tier-one
  /// weight.
  V? atSlot<V>(Map<String, V> byKey, String exerciseId, {String? slot});

  /// A content key, such as `avoid_high_axial_load`, that filters suggestions
  /// inside the program.
  String? get constraint;

  /// The lighter week it schedules, if any.
  Deload? get deload;

  /// Its blocks, in order; empty is one repeating phase of every session.
  List<ProgramPhase> get phases;

  /// Its test sessions, by template id.
  Map<String, ProgramTest> get tests;

  /// The phase program [week] falls in: phases take their cycles in turn, and
  /// the last one, or one without cycles, takes the rest. Null without phases.
  int? phaseOf(int week);

  bool get archived;

  /// The ids of the program's session templates, in order. Read-only: a
  /// session joins or leaves through its template.
  List<String> get sessions;

  /// When each session joined the program, by template id. A session that
  /// joined after a cycle opened waits for the next one, so this, not the
  /// template's own age, is what [ProgramPosition.of] reads. A session missing
  /// here is dated by its id.
  Map<String, DateTime> get joined;

  DateTime? get createdAt;

  /// The coach who sent this copy, if one did. Their text is theirs, not the user's.
  String? get coachId;

  String? get coachName;

  /// Sent while the user was on something else, and waiting for them to start it.
  DateTime? get waitingSince;

  /// On a coach's copy, how many times its own fields have changed, and each session
  /// by id: the `baseRevision` a write starts from.
  int get revision;

  Map<String, int> get sessionRevisions;

  /// Rules this build could not read, by exercise id, as they arrived.
  /// [toMap] writes them back, so a save by this build never drops them.
  Map<String, Map> get unreadRules;

  factory({
    String? id,
    required String name,
    String? note,
    String? source,
    int? perWeek,
    Set<int> days,
    int? weeks,
    Map<String, GrowthRule> rules,
    String? constraint,
    Deload? deload,
    List<ProgramPhase> phases,
    Map<String, ProgramTest> tests,
    bool archived,
    List<String> sessions,
    Map<String, DateTime> joined,
    DateTime? createdAt,
    String? coachId,
    String? coachName,
    DateTime? waitingSince,
    int revision,
    Map<String, int> sessionRevisions,
    Map<String, Map> unreadRules,
  }) = _Program;

  /// The wire shape (camelCase).
  factory fromJson(Map json) => _Program._read(json, created: json['createdAt']);

  /// A row of `_programs`: snake_case columns, `rules` as JSONB.
  factory fromRow(Map row) {
    return _Program._read(
      {
        ...row,
        'perWeek': row['per_week'],
        'constraint': row['constraint_key'],
        'createdAt': row['created_at'],
        'coachId': row['coach_id'],
        'coachName': row['coach_name'],
        'waitingSince': row['waiting_since'],
        'sessionRevisions': row['session_revisions'],
      },
      created: row['created_at'],
    );
  }

  Program copyWith({
    String? name,
    String? note,
    int? perWeek,
    Set<int>? days,
    int? weeks,
    Map<String, GrowthRule>? rules,
    String? constraint,
    Deload? deload,
    List<ProgramPhase>? phases,
    Map<String, ProgramTest>? tests,
    bool? archived,
  });

  /// The same program with [fields] unset: no weekly target, an ongoing length,
  /// no note or constraint. [copyWith] can't, since a null there keeps a value.
  Program without(Set<ProgramField> fields);
}

class _Program implements Program {
  @override
  final String? id;
  @override
  final String name;
  @override
  final String? note;
  @override
  final String? source;
  @override
  final int? perWeek;
  @override
  final Set<int> days;
  @override
  final int? weeks;
  @override
  final Map<String, GrowthRule> rules;
  @override
  final String? constraint;
  @override
  final Deload? deload;
  @override
  final List<ProgramPhase> phases;
  @override
  final Map<String, ProgramTest> tests;
  @override
  final bool archived;
  @override
  final List<String> sessions;
  @override
  final Map<String, DateTime> joined;
  @override
  final DateTime? createdAt;
  @override
  final Map<String, Map> unreadRules;
  @override
  final String? coachId;
  @override
  final String? coachName;
  @override
  final DateTime? waitingSince;
  @override
  final int revision;
  @override
  final Map<String, int> sessionRevisions;

  new({
    this.id,
    required this.name,
    this.note,
    this.source,
    this.perWeek,
    this.days = const {},
    this.weeks,
    this.rules = const {},
    this.constraint,
    this.deload,
    this.phases = const [],
    this.tests = const {},
    this.archived = false,
    this.sessions = const [],
    this.joined = const {},
    this.createdAt,
    this.unreadRules = const {},
    this.coachId,
    this.coachName,
    this.waitingSince,
    this.revision = 0,
    this.sessionRevisions = const {},
  });

  factory _read(Map json, {required Object? created}) {
    final rules = <String, GrowthRule>{};
    final unread = <String, Map>{};
    final raw = switch (json['rules']) {
      final String s => jsonDecode(s),
      final other => other,
    };
    if (raw case final Map raw) {
      for (final MapEntry(:key, :value) in raw.entries) {
        if (value is! Map) continue;
        try {
          rules['$key'] = GrowthRule.fromJson(value);
        } on ArgumentError {
          unread['$key'] = value;
        } on TypeError {
          unread['$key'] = value;
        }
      }
    }
    return _Program(
      id: json['id']?.toString(),
      name: json['name'] as String,
      note: json['note'] as String?,
      source: json['source'] as String?,
      perWeek: (json['perWeek'] as num?)?.toInt(),
      days: {
        for (final day in (json['days'] as List?) ?? const []) (day as num).toInt(),
      },
      weeks: (json['weeks'] as num?)?.toInt(),
      rules: rules,
      constraint: json['constraint'] as String?,
      deload: switch (_decoded(json['deload'])) {
        final Map deload => Deload.fromJson(deload),
        _ => null,
      },
      phases: switch (_decoded(json['phases'])) {
        final List phases => [for (final phase in phases) ProgramPhase.fromJson(phase as Map)],
        _ => const [],
      },
      tests: switch (_decoded(json['tests'])) {
        final Map tests => {
          for (final MapEntry(:key, :value) in tests.entries) '$key': ProgramTest.fromJson(value as Map),
        },
        _ => const {},
      },
      archived: json['archived'] == true,
      sessions: [
        for (final id in (json['sessions'] as List?) ?? const []) id.toString(),
      ],
      joined: {
        if (_decoded(json['joined']) case final Map joined)
          for (final MapEntry(:key, :value) in joined.entries)
            if (_moment(value) case final DateTime at) '$key': at,
      },
      coachId: json['coachId'] as String?,
      coachName: json['coachName'] as String?,
      waitingSince: switch (json['waitingSince']) {
        final DateTime at => at,
        final String at => DateTime.tryParse(at),
        _ => null,
      },
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      sessionRevisions: switch (json['sessionRevisions']) {
        final Map revisions => {
          for (final MapEntry(:key, :value) in revisions.entries)
            if (value case final num revision) '$key': revision.toInt(),
        },
        _ => const {},
      },
      createdAt: switch (created) {
        final DateTime c => c,
        final String c => DateTime.parse(c),
        _ => null,
      },
      unreadRules: unread,
    );
  }

  @override
  Program copyWith({
    String? name,
    String? note,
    int? perWeek,
    Set<int>? days,
    int? weeks,
    Map<String, GrowthRule>? rules,
    String? constraint,
    Deload? deload,
    List<ProgramPhase>? phases,
    Map<String, ProgramTest>? tests,
    bool? archived,
  }) {
    return _Program(
      id: id,
      name: name ?? this.name,
      note: note ?? this.note,
      source: source,
      perWeek: perWeek ?? this.perWeek,
      days: days ?? this.days,
      weeks: weeks ?? this.weeks,
      rules: rules ?? this.rules,
      constraint: constraint ?? this.constraint,
      deload: deload ?? this.deload,
      phases: phases ?? this.phases,
      tests: tests ?? this.tests,
      archived: archived ?? this.archived,
      sessions: sessions,
      joined: joined,
      createdAt: createdAt,
      // a rule the user set for an exercise replaces one this build couldn't read
      unreadRules: {
        for (final MapEntry(:key, :value) in unreadRules.entries)
          if (rules == null || !rules.containsKey(key)) key: value,
      },
      coachId: coachId,
      coachName: coachName,
      waitingSince: waitingSince,
      revision: revision,
      sessionRevisions: sessionRevisions,
    );
  }

  @override
  Program without(Set<ProgramField> fields) {
    return _Program(
      id: id,
      name: name,
      note: fields.contains(ProgramField.note) ? null : note,
      source: source,
      perWeek: fields.contains(ProgramField.perWeek) ? null : perWeek,
      days: days,
      weeks: fields.contains(ProgramField.weeks) ? null : weeks,
      rules: rules,
      constraint: fields.contains(ProgramField.constraint) ? null : constraint,
      deload: fields.contains(ProgramField.deload) ? null : deload,
      phases: fields.contains(ProgramField.phases) ? const [] : phases,
      tests: fields.contains(ProgramField.tests) ? const {} : tests,
      archived: archived,
      sessions: sessions,
      joined: joined,
      createdAt: createdAt,
      unreadRules: unreadRules,
      coachId: coachId,
      coachName: coachName,
      waitingSince: waitingSince,
      revision: revision,
      sessionRevisions: sessionRevisions,
    );
  }

  @override
  GrowthRule? ruleFor(String exerciseId, {String? slot}) => rules[slot] ?? rules[exerciseId];

  @override
  V? atSlot<V>(Map<String, V> byKey, String exerciseId, {String? slot}) {
    if (byKey[slot] case final V own) return own;
    if (slot != null && rules.containsKey(slot)) return null;
    return byKey[exerciseId];
  }

  @override
  int? phaseOf(int week) {
    if (phases.isEmpty) return null;
    var through = 0;
    for (final (index, phase) in phases.indexed) {
      final cycles = phase.cycles;
      if (cycles == null || index == phases.length - 1) return index;
      through += cycles;
      if (week <= through) return index;
    }
    return phases.length - 1;
  }

  @override
  Map<String, dynamic> toMap() {
    final days = this.days.toList()..sort();
    return {
      'id': ?id,
      'name': name,
      'note': ?note,
      'source': ?source,
      'perWeek': ?perWeek,
      if (days.isNotEmpty) 'days': days,
      'weeks': ?weeks,
      'rules': {
        ...unreadRules,
        for (final MapEntry(:key, :value) in rules.entries) key: value.toMap(),
      },
      'constraint': ?constraint,
      'deload': ?deload?.toMap(),
      if (phases.isNotEmpty) 'phases': [for (final phase in phases) phase.toMap()],
      if (tests.isNotEmpty) 'tests': {for (final MapEntry(:key, :value) in tests.entries) key: value.toMap()},
      'archived': archived,
      'sessions': sessions,
      if (joined.isNotEmpty)
        'joined': {for (final MapEntry(:key, :value) in joined.entries) key: value.toUtc().toIso8601String()},
      'createdAt': ?createdAt?.toUtc().toIso8601String(),
      'coachId': ?coachId,
      'coachName': ?coachName,
      'waitingSince': ?waitingSince?.toUtc().toIso8601String(),
      if (coachId != null) 'revision': revision,
      if (coachId != null)
        'sessionRevisions': {for (final MapEntry(:key, :value) in sessionRevisions.entries) key: value},
    };
  }

  @override
  bool operator ==(Object other) => other is Program && other.id != null && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Program(${toMap()})';
}

/// How the user steers a program: the steps a fold over its history takes
/// besides workouts and skips.
enum ProgramActionKind {
  /// Runs the cycle again at the same week: the one just finished when nothing
  /// is done in the open cycle yet, the open one otherwise.
  repeat('repeat'),

  /// Steps the program aside: out of "up next" and the weekly count.
  pause('pause'),

  /// Brings a paused program back. A program workout resumes one as well.
  resume('resume'),

  /// Goes back to [ProgramAction.week].
  replay('replay'),

  /// Makes the open cycle a lighter one, on demand (heart-api#229).
  lighter('lighter'),

  /// A ladder moved an exercise to its next rung ([ProgramAction.from] →
  /// [ProgramAction.to]), caused by [ProgramAction.workoutId] (heart-api#231).
  advance('advance'),

  /// A stages rule moved [ProgramAction.exercise] (at [ProgramAction.slot],
  /// when its rule is the slot's) to [ProgramAction.stage], caused by
  /// [ProgramAction.workoutId] (heart-api#256).
  stage('stage');

  /// The `kind` on the wire.
  final String value;

  new(this.value);

  factory fromString(String value) {
    return values.firstWhere(
      (each) => each.value == value,
      orElse: () => throw ArgumentError.value(value, 'kind', 'unknown program action'),
    );
  }
}

/// One step the user took in a program, at a moment. Undoing it is deleting it.
abstract interface class ProgramAction implements Model {
  String? get id;

  String? get programId;

  ProgramActionKind get kind;

  /// The week a [ProgramActionKind.replay] goes back to, from 1; null otherwise.
  int? get week;

  /// The exercise an [ProgramActionKind.advance] moved from, and to.
  String? get from;

  String? get to;

  /// The exercise a [ProgramActionKind.stage] moved, the slot whose rule it
  /// was when the rule is a slot's, and the stage it moved to, from 0.
  String? get exercise;

  String? get slot;

  int? get stage;

  /// The workout that caused an advance or a stage; deleting it deletes the
  /// action.
  String? get workoutId;

  /// When the user took it, by the device's clock.
  DateTime get at;

  factory({
    String? id,
    String? programId,
    required ProgramActionKind kind,
    int? week,
    String? from,
    String? to,
    String? exercise,
    String? slot,
    int? stage,
    String? workoutId,
    required DateTime at,
  }) = _ProgramAction;

  factory fromJson(Map json) {
    return _ProgramAction(
      id: json['id']?.toString(),
      programId: json['programId']?.toString(),
      kind: ProgramActionKind.fromString(json['kind'] as String),
      week: (json['week'] as num?)?.toInt(),
      from: json['from'] as String?,
      to: json['to'] as String?,
      exercise: json['exercise'] as String?,
      slot: json['slot'] as String?,
      stage: (json['stage'] as num?)?.toInt(),
      workoutId: json['workoutId'] as String?,
      at: DateTime.parse(json['at'] as String),
    );
  }

  factory fromRow(Map row) {
    return _ProgramAction(
      id: row['id']?.toString(),
      programId: row['program_id']?.toString(),
      kind: ProgramActionKind.fromString(row['kind'] as String),
      week: (row['week'] as num?)?.toInt(),
      from: row['from_exercise']?.toString(),
      to: row['to_exercise']?.toString(),
      exercise: row['exercise_id']?.toString(),
      slot: row['slot']?.toString(),
      stage: (row['stage'] as num?)?.toInt(),
      workoutId: row['workout_id']?.toString(),
      at: switch (row['at']) {
        final DateTime at => at,
        final String at => DateTime.parse(at),
        final other => throw ArgumentError.value(other, 'at'),
      },
    );
  }
}

class _ProgramAction implements ProgramAction {
  @override
  final String? id;
  @override
  final String? programId;
  @override
  final ProgramActionKind kind;
  @override
  final int? week;
  @override
  final String? from;
  @override
  final String? to;
  @override
  final String? exercise;
  @override
  final String? slot;
  @override
  final int? stage;
  @override
  final String? workoutId;
  @override
  final DateTime at;

  new({
    this.id,
    this.programId,
    required this.kind,
    this.week,
    this.from,
    this.to,
    this.exercise,
    this.slot,
    this.stage,
    this.workoutId,
    required this.at,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': ?id,
      'programId': ?programId,
      'kind': kind.value,
      'week': ?week,
      'from': ?from,
      'to': ?to,
      'exercise': ?exercise,
      'slot': ?slot,
      'stage': ?stage,
      'workoutId': ?workoutId,
      'at': at.toUtc().toIso8601String(),
    };
  }
}

/// One value of an exercise's base in a program: the number its growth rule
/// grows (a training max, a working weight, a duration, a distance or reps), in
/// kilograms, seconds, kilometres or reps added. The current base is the latest.
/// Zero is an assisted exercise with no help left, or no reps added.
///
/// It says what caused it: a workout (a bump the rule made), an action (a
/// replay's cut), or neither (the user set it). Deleting the cause deletes it.
abstract interface class ProgramBase implements Model {
  String? get id;

  String? get programId;

  String get exerciseId;

  /// The occurrence this base belongs to, a template exercise id, when one
  /// lift has two (heavy on Monday, light on Thursday). Null is the exercise's
  /// own base.
  String? get slot;

  num get value;

  String? get workoutId;

  String? get actionId;

  DateTime get at;

  /// Set by the user, not by a workout or an action.
  bool get isManual;

  factory({
    String? id,
    String? programId,
    required String exerciseId,
    String? slot,
    required num value,
    String? workoutId,
    String? actionId,
    required DateTime at,
  }) = _ProgramBase;

  factory fromJson(Map json) {
    return _ProgramBase(
      id: json['id']?.toString(),
      programId: json['programId']?.toString(),
      exerciseId: json['exerciseId'] as String,
      slot: json['slot'] as String?,
      value: json['value'] as num,
      workoutId: json['workoutId'] as String?,
      actionId: json['actionId'] as String?,
      at: DateTime.parse(json['at'] as String),
    );
  }

  factory fromRow(Map row) {
    return _ProgramBase(
      id: row['id']?.toString(),
      programId: row['program_id']?.toString(),
      exerciseId: row['exercise_id'].toString(),
      slot: row['slot']?.toString(),
      value: row['value'] as num,
      workoutId: row['workout_id']?.toString(),
      actionId: row['action_id']?.toString(),
      at: switch (row['at']) {
        final DateTime at => at,
        final String at => DateTime.parse(at),
        final other => throw ArgumentError.value(other, 'at'),
      },
    );
  }
}

class _ProgramBase implements ProgramBase {
  @override
  final String? id;
  @override
  final String? programId;
  @override
  final String exerciseId;
  @override
  final String? slot;
  @override
  final num value;
  @override
  final String? workoutId;
  @override
  final String? actionId;
  @override
  final DateTime at;

  new({
    this.id,
    this.programId,
    required this.exerciseId,
    this.slot,
    required this.value,
    this.workoutId,
    this.actionId,
    required this.at,
  });

  @override
  bool get isManual => workoutId == null && actionId == null;

  @override
  Map<String, dynamic> toMap() {
    return {
      'id': ?id,
      'programId': ?programId,
      'exerciseId': exerciseId,
      'slot': ?slot,
      'value': value,
      'workoutId': ?workoutId,
      'actionId': ?actionId,
      'at': at.toUtc().toIso8601String(),
    };
  }
}

Object? _decoded(Object? value) => value is String ? jsonDecode(value) : value;

DateTime? _moment(Object? value) {
  return switch (value) {
    final DateTime at => at,
    final String at => DateTime.tryParse(at),
    _ => null,
  };
}
