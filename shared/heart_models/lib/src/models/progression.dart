import 'dart:math';

import 'exercise.dart';
import 'exercise_set.dart';
import 'program.dart';
import 'program_math.dart';

/// What one session did to an exercise's base under its growth rule.
///
/// The device turns a [Grow] or a [Cut] into a stored base caused by the
/// workout, and an [Advance] into a swap; [Hold] and [Missed] store nothing.
/// The streak a [Missed] reports is read back next time from the sessions
/// themselves ([Progression.streak]), so nothing about a miss is stored.
sealed class ProgressionStep {
  const new();
}

/// The session earned a step: the base moves to [value]. That is up, except on
/// assisted work, whose weight is help: there it is down, to no less than none.
final class Grow extends ProgressionStep {
  final num value;

  const new(this.value);

  @override
  bool operator ==(Object other) => other is Grow && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'Grow($value)';
}

/// The base stays: the session neither missed nor earned a step.
final class Hold extends ProgressionStep {
  const new();

  @override
  bool operator ==(Object other) => other is Hold;

  @override
  int get hashCode => 0;

  @override
  String toString() => 'Hold';
}

/// A miss: the base holds, and this is the [streak]th in a row.
final class Missed extends ProgressionStep {
  final int streak;

  const new(this.streak);

  @override
  bool operator ==(Object other) => other is Missed && other.streak == streak;

  @override
  int get hashCode => streak.hashCode;

  @override
  String toString() => 'Missed($streak)';
}

/// The base eases to [value]: enough misses in a row, or an AMRAP table that
/// says so. That is down, except on assisted work, where it is up, to more help.
final class Cut extends ProgressionStep {
  final num value;

  const new(this.value);

  @override
  bool operator ==(Object other) => other is Cut && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'Cut($value)';
}

/// The exercise moves to [to], the next rung of its ladder.
final class Advance extends ProgressionStep {
  final String to;

  const new(this.to);

  @override
  bool operator ==(Object other) => other is Advance && other.to == to;

  @override
  int get hashCode => to.hashCode;

  @override
  String toString() => 'Advance($to)';
}

/// A stages rule moved the exercise to [stage] (heart-api#256). At the same
/// base, unless [base] says otherwise: a miss on the last stage cuts the base
/// and starts over from the first.
final class ToStage extends ProgressionStep {
  final int stage;
  final num? base;

  const new(this.stage, {this.base});

  @override
  bool operator ==(Object other) => other is ToStage && other.stage == stage && other.base == base;

  @override
  int get hashCode => Object.hash(stage, base);

  @override
  String toString() => 'ToStage($stage${base == null ? '' : ', $base'})';
}

/// The one reading of the growth rules (heart-api#228). The app runs it after
/// a program workout; the server stores what the app wrote and never runs it.
abstract final class Progression {
  /// What a session's [sets] of one exercise do to its [base].
  ///
  /// [sets] are the session's logged sets; warm-ups, sets not ticked and
  /// supplemental sets are left out here. [misses] is the streak before this
  /// session ([streak]). [lighter] is a lighter week: nothing moves and
  /// nothing counts. [week] is the program week the session belongs to and
  /// [closesCycle] whether it completed that week's cycle; a rule that grows
  /// per cycle or per wave reads them. [stage] is the stage a stages rule is
  /// on ([currentStages]); its [misses] count only sessions since it moved
  /// there.
  ///
  /// On assisted work the base is help, so a step takes some away, down to
  /// none, and a cut gives some back (heart-api#563).
  static ProgressionStep next({
    required GrowthRule rule,
    required num? base,
    required Iterable<ExerciseSet> sets,
    int misses = 0,
    bool lighter = false,
    int week = 1,
    bool closesCycle = true,
    int stage = 0,
  }) {
    if (lighter) return const Hold();
    final working = _working(sets).toList();
    if (working.isEmpty) return const Hold();
    final assisted = working.first.category == .assistedBodyWeight;
    // a ladder climbs on reps alone and keeps no base
    if (rule case Ladder(:final top)) {
      final reached = working.every((set) => (set.reps ?? 0) >= top);
      final next = rule.after(working.first.exercise.id);
      return reached && next != null ? Advance(next) : const Hold();
    }
    // the reps added start at none, so this needs no base either
    if (rule case MoreReps(:final step, :final top)) {
      final aims = [for (final set in working) ?_aim(set)];
      if (aims.isEmpty || !working.every(_atTop)) return const Hold();
      final done = top != null && aims.every((aim) => aim >= top);
      return done ? const Hold() : Grow((base ?? 0) + step);
    }
    // a stage move keeps the weight, so it needs no base; only a cut does
    if (rule case Stages(:final stages, miss: final miss) when _missed(miss, working)) {
      final streak = misses + 1;
      if (streak < miss.after) return Missed(streak);
      final at = stage.clamp(0, stages.length - 1);
      if (at < stages.length - 1) return ToStage(at + 1);
      return ToStage(0, base: base == null ? null : easedTo(1 - miss.cut, base, rule.step, assisted: assisted));
    }
    if (base == null) return const Hold();

    switch (rule) {
      case NoGrowth():
        return const Hold();
      case Longer(:final step):
        final held = working.every((set) => (_length(set) ?? 0) >= base);
        return held && closesCycle ? Grow(base + step) : const Hold();
      case AddWeight(:final step):
        if (_missed(rule.miss, working)) return _miss(rule.miss, base, step, misses, assisted: assisted);
        return _step(rule, base, step, working, assisted: assisted);
      case RangeThenWeight(:final step):
        if (_missed(rule.miss, working)) return _miss(rule.miss, base, step, misses, assisted: assisted);
        final top = working.every(_atTop);
        return top ? _step(rule, base, step, working, assisted: assisted) : const Hold();
      case EffortThenWeight(:final step):
        if (_missed(rule.miss, working)) return _miss(rule.miss, base, step, misses, assisted: assisted);
        final byWeek = rule.reserveOf(week);
        final made = working.every((set) => _atTop(set) && _withinEffort(set, byWeek));
        return made ? _step(rule, base, step, working, assisted: assisted) : const Hold();
      case Ladder() || MoreReps():
        // read above
        return const Hold();
      case Stages(:final step):
        // a miss moved it above
        return _step(rule, base, step, working, assisted: assisted);
      case ShareOfMax(:final step):
        final missed = _missed(rule.miss, working);
        if (missed) return _miss(rule.miss, base, step, misses, assisted: assisted);
        if (!closesCycle || !rule.closesWave(week)) return const Hold();
        return _step(rule, base, step, working, assisted: assisted);
    }
  }

  /// [base] eased by [share] of itself and rounded to [step], for a cut made
  /// outside [next], such as a replay's: 0.1 is 10% off a weight. On assisted
  /// work ([category]) it is 10% more help, and never less than one [step],
  /// unless [rule] grows something other than the weight.
  static num eased(
    num base, {
    required GrowthRule rule,
    required num share,
    required num step,
    required Category category,
  }) {
    final assisted = category == .assistedBodyWeight && rule.grows == .weight;
    return easedTo(1 - share, base, step, assisted: assisted);
  }

  /// Misses in a row at the end of [sessions], oldest first: the streak the
  /// next session continues. A session with no working sets breaks nothing,
  /// and neither does one of a lighter week: [lighter] says, in the same
  /// order, which sessions were, a session past its end being a normal one.
  static int streak(
    GrowthRule rule,
    Iterable<Iterable<ExerciseSet>> sessions, {
    Iterable<bool> lighter = const [],
  }) {
    final miss = rule.miss;
    if (miss == null) return 0;
    final light = lighter.toList();
    var count = 0;
    for (final (index, session) in sessions.indexed) {
      if (index < light.length && light[index]) continue;
      final working = _working(session).toList();
      if (working.isEmpty) continue;
      count = _missed(miss, working) ? count + 1 : 0;
    }
    return count;
  }

  /// A base from a test session (heart-api#233): [share] of the best
  /// estimated one-rep max among [sets], rounded down to [step]. Brzycki, as
  /// everywhere else in the app, from sets of at most 10 reps, past which it
  /// stops being an estimate. Null when no set qualifies: assisted work never
  /// does, its weight being help and not load. Null too when the exercise's
  /// [rule] grows something other than a weight, which a max says nothing of.
  static num? test(Iterable<ExerciseSet> sets, {num share = 0.9, num step = 2.5, GrowthRule? rule}) {
    if (rule != null && rule.grows != .weight) return null;
    double? best;
    for (final set in _working(sets)) {
      if (set.category == .assistedBodyWeight) continue;
      final (weight, reps) = (set.weight, set.reps);
      if (weight == null || weight <= 0 || reps == null || reps < 1 || reps > 10) continue;
      final estimate = weight / (1.0278 - .0278 * reps);
      if (best == null || estimate > best) best = estimate;
    }
    return switch (best) {
      final double best => roundDown(best * share, step),
      null => null,
    };
  }
}

/// What a [Longer] rule grows in [set]: the measure its target names, else
/// distance for an exercise logged by weight and distance, else duration.
num? _length(ExerciseSet set) => growsDistance(set, set.target) ? set.distance : set.duration;

Iterable<ExerciseSet> _working(Iterable<ExerciseSet> sets) {
  return sets.where(
    (set) => set.isCompleted && set.setType != .warmup && !(set.target?.supplemental ?? false),
  );
}

/// The top of [set]'s rep range, an exact target's number, or the floor of an
/// open one; null when it names no reps.
num? _aim(ExerciseSet set) {
  final reps = set.target?[.reps];
  return reps?.max ?? reps?.min;
}

/// Whether [set] reached the top of its rep range: a range's max, an exact
/// target's number, and always when it names no reps.
bool _atTop(ExerciseSet set) {
  final aim = _aim(set);
  return aim == null || (set.reps ?? 0) >= aim;
}

/// Whether [set] was done at or under the effort asked of it, with at least
/// that many reps in reserve. The effort asked is its target's; a plain set
/// whose target names none is asked the rule's for the week, [byWeek], as the
/// plan lays it, so a session logged without its plan is read the same way.
/// One asked for none is within; one asked and not rated is not, since a
/// rating is never guessed. No rating says more than
/// [EffortThenWeight.mostReserve] in reserve, so more than that asks for it.
bool _withinEffort(ExerciseSet set, num? byWeek) {
  final asked = set.target?.rir ?? (set.setType == .normal ? byWeek : null);
  if (asked == null) return true;
  return switch (set.rpe) {
    final double rpe => 10 - rpe >= min(asked, EffortThenWeight.mostReserve),
    null => false,
  };
}

/// The set a session's AMRAP is: the last working set whose reps target is as
/// many as possible.
ExerciseSet? _amrapSet(List<ExerciseSet> working) {
  for (final set in working.reversed) {
    if (set.target?[.reps]?.isAmrap ?? false) return set;
  }
  return null;
}

bool _short(ExerciseSet set) {
  final target = set.target;
  if (target == null) return false;
  final reps = target[.reps];
  final duration = target[.duration];
  return (reps != null && (set.reps ?? 0) < reps.min) || (duration != null && (set.duration ?? 0) < duration.min);
}

bool _missed(MissRule? miss, List<ExerciseSet> working) {
  if (miss == null) return false;
  switch (miss.when) {
    case .anySet:
      return working.any(_short);
    case .amrap:
      final amrap = _amrapSet(working);
      return amrap == null ? working.any(_short) : _short(amrap);
    case .totalReps:
      final done = working.fold<int>(0, (sum, set) => sum + (set.reps ?? 0));
      final floor = miss.floor ?? working.fold<num>(0, (sum, set) => sum + (set.target?[.reps]?.min ?? 0)).toInt();
      return done < floor;
  }
}

ProgressionStep _miss(MissRule miss, num base, num step, int misses, {required bool assisted}) {
  final streak = misses + 1;
  if (streak >= miss.after) return Cut(easedTo(1 - miss.cut, base, step, assisted: assisted));
  return Missed(streak);
}

/// The rule's step, or the AMRAP table's when the session has an AMRAP set.
/// On [assisted] work it comes off the base, and with no help left there is
/// nothing to take.
ProgressionStep _step(GrowthRule rule, num base, num step, List<ExerciseSet> working, {required bool assisted}) {
  var chosen = step;
  final amrap = _amrapSet(working);
  if (rule.amrap.isNotEmpty && amrap != null) {
    final reps = amrap.reps ?? 0;
    final rows = [...rule.amrap]..sort((a, b) => b.reps.compareTo(a.reps));
    for (final row in rows) {
      if (reps >= row.reps) {
        chosen = row.step;
        break;
      }
    }
  }
  if (chosen == 0) return const Hold();
  // help converted from pounds comes down to a sliver, not to zero
  final sliver = step / 100;
  if (assisted && chosen > 0 && base < sliver) return const Hold();
  final moved = assisted ? base - chosen : base + chosen;
  final value = moved < sliver ? 0 : moved;
  return chosen > 0 ? Grow(value) : Cut(value);
}
