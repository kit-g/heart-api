import 'dart:math';

import 'exercise_set.dart';
import 'set_target.dart';

// Shared by `Progression` and `PlannedSession`, and left out of the package's
// exports.

/// [value] rounded down to a whole number of [step]s: a weight the plates can
/// make.
num roundDown(num value, num step) {
  if (step <= 0) return value;
  final steps = (value / step + 1e-9).floor();
  final rounded = steps * step;
  return rounded == rounded.roundToDouble() ? rounded.round() : double.parse(rounded.toStringAsFixed(3));
}

/// [value] rounded up to a whole number of [step]s.
num roundUp(num value, num step) => step <= 0 ? value : -roundDown(-value, step);

/// [base] made easier: [keep] of it, a share, rounded down to [step]. On
/// [assisted] work the weight is help, so easier is more of it: as much more
/// as [keep] would have taken off, rounded up, and one [step] where there was
/// no help to add to.
num easedTo(num keep, num base, num step, {required bool assisted}) {
  if (!assisted) return roundDown(base * keep, step);
  if (keep >= 1) return base;
  return max(roundUp(base * (2 - keep), step), step);
}

/// Whether a `longer` rule grows [set]'s distance rather than its duration:
/// the measure [target] names, else distance for an exercise logged by weight
/// and distance.
bool growsDistance(ExerciseSet set, SetTarget? target) {
  return switch ((target?[.distance], target?[.duration])) {
    (final TargetRange _, _) => true,
    (null, final TargetRange _) => false,
    _ => set.category == .weightedDistance,
  };
}
