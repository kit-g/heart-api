import 'dart:math';

import 'exercise_set.dart';
import 'misc.dart';
import 'program.dart';
import 'program_math.dart';
import 'program_position.dart';
import 'set_target.dart';
import 'template.dart';
import 'workout.dart';

/// A program session as the user will meet it: its sets with this week's
/// targets and the weights worked out from the current bases (heart-api#260).
/// It reads what is stored and does what the app does when it opens the
/// session. It is not a forecast: a workout logged since changes it.
///
/// [PlannedSession.of] is the one reading, so the app, the developer API and
/// MCP show the same numbers.
abstract interface class PlannedSession implements Model {
  /// The session's template id.
  String get templateId;

  /// The program week it falls in.
  int get week;

  /// A lighter cycle: weights at [Deload.load], working sets at
  /// [Deload.volume].
  bool get lighter;

  /// The share of a best estimated max a test session sets the base at; null
  /// for a session that isn't a test. A test's sets carry no planned weight:
  /// the test is how the base is found.
  num? get test;

  List<PlannedExercise> get exercises;

  /// [session] as program week [ProgramPosition.week] plans it, from [bases]
  /// as `currentBases` keys them.
  ///
  /// The rules:
  /// - A `shareOfMax` rule's wave for the week sets each working set's share,
  ///   reps, AMRAP and supplemental in order; sets past the wave keep their
  ///   own targets.
  /// - A set with a share weighs the share of its base: the slot's, else the
  ///   exercise's; or, with `of`, the base of the slot `ofSlot` names, else
  ///   of the exercise `of` names. Rounded down to that rule's step, else to
  ///   2.5 kg.
  /// - A slot's own rule comes before its exercise's ([Program.ruleFor]).
  /// - A `stages` rule lays out the stage [stages] has it on
  ///   ([currentStages]): that many sets of its reps, the last as many as
  ///   possible when the stage says so, each like the session's first working
  ///   set.
  /// - A set without a share under `addWeight`, `rangeThenWeight`,
  ///   `effortThenWeight` or `stages` weighs the base; under `longer`, the base
  ///   is its duration or distance, the measure its target names.
  /// - An `effortThenWeight` rule that names the effort by week sets each
  ///   plain working set's `rir` to the week's, or to the easiest it names in
  ///   a lighter cycle. Supplemental, failure and drop sets take none, and
  ///   without the list the sets keep their own.
  /// - Under `moreReps`, a working set aims at its own reps plus the base,
  ///   named as a target even where the template stores only reps.
  /// - Any other set keeps what its template stores, and a set's stored reps
  ///   stand only where its target names none.
  /// - A test session's working sets plan no weight.
  /// - A lighter cycle keeps the first [Deload.volume] of the working sets
  ///   (rounded up, at least one), warm-ups all, and takes [Deload.load] of
  ///   each worked-out weight, rounded down the same way. Assisted work gets as
  ///   much more help instead, rounded up.
  factory of(
    Program program,
    Template session, {
    required ProgramPosition position,
    required Map<String, ProgramBase> bases,
    Map<String, int> stages = const {},
  }) {
    final week = position.week;
    final lighter = position.lighter;
    final deload = program.deload;
    final load = deload?.load ?? Deload.defaultLoad;
    final volume = deload?.volume ?? Deload.defaultVolume;
    final test = program.tests[session.id]?.share;

    num stepOf(String exerciseId, {String? slot}) => switch (program.ruleFor(exerciseId, slot: slot)) {
      AddWeight(:final step) ||
      RangeThenWeight(:final step) ||
      EffortThenWeight(:final step) ||
      ShareOfMax(:final step) ||
      Stages(:final step) => step,
      _ => 2.5,
    };

    num? weigh(num share, String exerciseId, ProgramBase? base, {String? slot, required bool assisted}) {
      // reps added are no weight to take a share of
      if (base == null || program.ruleFor(exerciseId, slot: slot) is MoreReps) return null;
      final step = stepOf(exerciseId, slot: slot);
      final weight = roundDown(share * base.value, step);
      return lighter ? easedTo(load, weight, step, assisted: assisted) : weight;
    }

    final exercises = <PlannedExercise>[];
    for (final exercise in session) {
      final exerciseId = exercise.exercise.id;
      final slot = exercise.id;
      final assisted = exercise.exercise.category == .assistedBodyWeight;
      final rule = program.ruleFor(exerciseId, slot: slot);
      final base = program.atSlot(bases, exerciseId, slot: slot);
      final stage = program.atSlot(stages, exerciseId, slot: slot) ?? 0;
      final wave = switch (rule) {
        ShareOfMax() when test == null => rule.week(week),
        _ => const <WaveSet>[],
      };
      // a test finds a max, so it asks for no effort short of one
      final reserve = switch (rule) {
        EffortThenWeight() when test == null => rule.reserveOf(week, lighter: lighter),
        _ => null,
      };

      final List<(ExerciseSet, SetTarget?)> all = switch ((rule, test)) {
        (final Stages rule, null) => exercise.laidOut(rule.stage(stage)),
        _ => [for (final set in exercise) (set, set.target)],
      };
      final staged = rule is Stages && test == null;
      final working = all.where((each) => each.$1.setType != .warmup).length;
      final keep = lighter ? max(1, (working * volume).ceil()) : working;

      final sets = <PlannedSet>[];
      var index = 0;
      for (final (set, planned) in all) {
        final warmup = set.setType == .warmup;
        if (!warmup && index >= keep) continue;
        var target = planned;
        if (!warmup && index < wave.length) target = wave[index].onto(target);
        if (!warmup) index++;
        // a failure or drop set names its own effort
        if (reserve != null && set.setType == .normal && !(target?.supplemental ?? false)) {
          target = (target ?? SetTarget.none).withRir(reserve);
        }

        // the target is named even where the template stores only reps, so the
        // logged set carries what it aimed at and the rule can judge it
        if (rule is MoreReps && test == null && !warmup && !(target?.supplemental ?? false)) {
          final written = target?[.reps] ?? (set.reps == null ? null : TargetRange.exactly(set.reps!));
          if (written != null) {
            target = (target ?? SetTarget.none).withRange(.reps, rule.grown(written, base?.value ?? 0));
          }
        }

        num? weight = set.weight;
        num? duration = set.duration;
        num? distance = set.distance;
        if (warmup) {
          // a warm-up keeps what it stores
        } else if (test != null) {
          // a test finds the base, so it plans no weight
          weight = null;
        } else if (target?.share case final num share) {
          weight = switch (target?.of) {
            final String of => weigh(
              share,
              of,
              program.atSlot(bases, of, slot: target?.ofSlot),
              slot: target?.ofSlot,
              assisted: assisted,
            ),
            null => weigh(share, exerciseId, base, slot: slot, assisted: assisted),
          };
        } else if (base != null) {
          switch (rule) {
            case AddWeight() || RangeThenWeight() || EffortThenWeight() || Stages():
              final step = stepOf(exerciseId, slot: slot);
              weight = lighter ? easedTo(load, base.value, step, assisted: assisted) : base.value;
            case Longer():
              if (growsDistance(set, target)) {
                distance = base.value;
              } else {
                duration = base.value;
              }
            default:
              break;
          }
        }
        sets.add(
          PlannedSet(
            setType: set.setType,
            // a stage lays every working set out like the first, which says
            // nothing about the side of the ones after it
            sides: staged && !warmup ? .both : set.sides,
            target: target,
            weight: weight,
            // what the template stores, unless the target names the reps
            reps: target?[.reps] == null ? set.reps : null,
            duration: duration,
            distance: distance,
          ),
        );
      }
      exercises.add(
        PlannedExercise(
          slot: slot,
          exerciseId: exerciseId,
          base: base?.value,
          stage: rule is Stages ? stage : null,
          sets: sets,
        ),
      );
    }
    return _PlannedSession(templateId: session.id, week: week, lighter: lighter, test: test, exercises: exercises);
  }
}

/// One exercise of a [PlannedSession].
final class PlannedExercise implements Model {
  /// The template exercise id: the slot a base may be kept for.
  final String slot;

  final String exerciseId;

  /// The base its sets were worked out from, when it has one.
  final num? base;

  /// The stage a stages rule is on, from 0; null under any other rule.
  final int? stage;

  final List<PlannedSet> sets;

  const new({required this.slot, required this.exerciseId, required this.base, this.stage, required this.sets});

  @override
  Map<String, dynamic> toMap() {
    return {
      'slot': slot,
      'exerciseId': exerciseId,
      'base': ?base,
      'stage': ?stage,
      'sets': [for (final set in sets) set.toMap()],
    };
  }
}

/// One set of a [PlannedExercise]: its target and the values worked out for
/// it, in kilograms, seconds and kilometres.
final class PlannedSet implements Model {
  final SetType setType;
  final SetTarget? target;
  final num? weight;

  /// The reps the template stores, where the target names none; with a reps
  /// target, the target is the plan.
  final num? reps;
  final num? duration;
  final num? distance;

  /// The sides the template plans the set for; both unless it names one.
  final SetSides sides;

  const new({
    this.setType = .normal,
    this.target,
    this.weight,
    this.reps,
    this.duration,
    this.distance,
    this.sides = .both,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      if (setType != .normal) 'setType': setType.value,
      if (sides != .both) 'sides': sides.value,
      if (target case final SetTarget target when !target.isEmpty) 'target': target.toMap(),
      'weight': ?weight,
      'reps': ?reps,
      'duration': ?duration,
      'distance': ?distance,
    };
  }
}

class _PlannedSession implements PlannedSession {
  @override
  final String templateId;
  @override
  final int week;
  @override
  final bool lighter;
  @override
  final num? test;
  @override
  final List<PlannedExercise> exercises;

  const new({
    required this.templateId,
    required this.week,
    required this.lighter,
    required this.test,
    required this.exercises,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'templateId': templateId,
      'week': week,
      'lighter': lighter,
      'test': ?test,
      'exercises': [for (final exercise in exercises) exercise.toMap()],
    };
  }
}

extension on WorkoutExercise {
  /// The sets [stage] lays out: the warm-ups as they are, then that many sets
  /// of its reps, each like the first working set, the last as many as
  /// possible when the stage says so.
  List<(ExerciseSet, SetTarget?)> laidOut(Stage stage) {
    final pattern = where((set) => set.setType != .warmup).firstOrNull;
    return [
      for (final set in where((set) => set.setType == .warmup)) (set, set.target),
      if (pattern != null)
        for (var at = 0; at < stage.sets; at++)
          (
            pattern,
            (pattern.target ?? SetTarget.none).withRange(
              .reps,
              stage.amrap && at == stage.sets - 1 ? TargetRange(min: stage.reps) : .exactly(stage.reps),
            ),
          ),
    ];
  }
}

extension on WaveSet {
  /// [target] with this wave set's share, reps, AMRAP and supplemental; what
  /// else it says (rir, `of`, measures this build can't read) stays.
  SetTarget onto(SetTarget? target) {
    return SetTarget.fromJson({
      ...?target?.toMap(),
      'share': share,
      'reps': (amrap ? TargetRange(min: reps) : TargetRange.exactly(reps)).toMap(),
      'supplemental': supplemental,
    });
  }
}
