import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';

import 'format.dart';
import 'kit.dart';
import 'units.dart';

/// `get_workout`'s card: the design system's workout card, which the app's
/// done screen ends on (title, date, hero stats, hairline, then every set
/// under its exercise).
///
/// No browser imports, so the same component draws the MCP Apps view in the
/// browser and can render a share page on a server. The [result] is the
/// tool's `structuredContent`, read tolerantly: a missing or unexpected field
/// leaves its line out rather than failing the card.
///
/// `log_workout` draws into it too: there the workout is under `workout`,
/// beside a `status`, and the status line comes first, so a preview never
/// reads as logged.
///
/// Volume counts done working sets, as the app's does: warm-ups and sets not
/// done are left out, and so is assisted work, whose weight is help, not load.
/// A set's weight is the one logged; volume counts it once per implement, and
/// once per side done where the exercise is one-sided.
/// Calories are the MET estimate and say so wherever they show. Weights and
/// distances show in the user's units (`unitSystem` on the result).
///
/// A workout a coach logged carries its name and notes under `quoted`, with who
/// wrote them, and the card says so, as the template card does.
///
/// Sets in a row that read the same collapse into one line ("1–3  59 kg ×
/// 14"), and exercises flow into columns when the frame is wide enough, so a
/// long session stays short.
class WorkoutCard extends StatelessComponent {
  const new(this.result, this.format, {super.key});

  final Map<String, Object?> result;
  final Format format;

  static const _statuses = {
    'preview': 'Preview · not logged yet',
    'logged': 'Logged to Heart',
  };

  @override
  Component build(BuildContext context) {
    final units = Units.of(result['unitSystem']);
    final workout = result.object('workout') ?? result;
    final status = result.text('status');
    final quoted = workout.object('quoted');
    final text = quoted ?? workout;
    final exercises = [
      if (workout['exercises'] case final List exercises)
        for (final exercise in exercises)
          if (exercise case final Map<String, Object?> exercise) exercise,
    ];
    var volume = 0.0, distance = 0.0;
    for (final exercise in exercises) {
      for (final set in exercise.sets) {
        if (set['type'] == 'warmup' || set['completed'] == false) continue;
        if ((set['weightKg'], set['reps']) case (final num weight, final num reps)
            when exercise['category'] != 'Assisted Body Weight') {
          volume += weight * reps * exercise.timesCounted(set);
        }
        if (set['distanceKm'] case final num km) distance += km;
      }
    }

    final stats = [
      if ((workout['start'], workout['end']) case (final String start, final String end))
        if ((DateTime.tryParse(start), DateTime.tryParse(end)) case (final start?, final end?)
            when !end.isBefore(start))
          _stat(end.difference(start).inSeconds.toSpan(), 'Duration'),
      if (volume > 0) _stat(format.weight(volume, units, 0), 'Total volume'),
      if (distance > 0) _stat(format.distance(distance, units), 'Distance'),
      if (workout['caloriesEstimate'] case final num kcal)
        _stat(
          '${format.number(kcal, 0)} kcal',
          'Calories, estimated',
          hint: 'An estimate from the exercises, not a measurement.',
        ),
    ];

    return section(classes: 'card', [
      if (_statuses[status] case final label?)
        div(classes: status == 'preview' ? 'status preview' : 'status', [.text(label)]),
      if (quoted != null) div(classes: 'muted', [.text('Logged by ${quoted.text('by') ?? 'another account'}')]),
      h1(classes: 'title', [.text(text.text('name') ?? 'Workout')]),
      if (workout['start'] case final String start) div(classes: 'muted', [.text(format.dateTime(start))]),
      if (stats.isNotEmpty) div(classes: 'stats', stats),
      if (text.text('note') case final note?) p(classes: 'note', [.text(note)]),
      if (exercises.isNotEmpty) const div(classes: 'rule', []),
      if (exercises.isNotEmpty)
        div(classes: 'exercises', [for (final exercise in exercises) _exercise(exercise, units)]),
    ]);
  }

  Component _stat(String value, String label, {String? hint}) {
    return div(
      classes: 'stat',
      attributes: {'title': ?hint},
      [
        div(classes: 'value', [.text(value)]),
        div(classes: 'label', [.text(label)]),
      ],
    );
  }

  Component _exercise(Map<String, Object?> exercise, Units units) {
    final sets = exercise.sets;
    return div(classes: 'exercise', [
      div(classes: 'row', [
        span(classes: 'name', [.text(exercise.text('name') ?? 'Exercise')]),
        span(classes: 'muted', [.text(sets.length == 1 ? '1 set' : '${sets.length} sets')]),
      ]),
      if ((exercise.object('quoted') ?? exercise).text('note') case final note?)
        div(classes: 'exercise-note', [.text(note)]),
      div(classes: 'sets', [
        for (final run in sets.toRuns(format, units))
          div(classes: run.done ? 'row' : 'row undone', [
            span([
              span(classes: 'tag', [.text(run.label)]),
              if (!run.done) const .text('not done'),
            ]),
            span([.text(run.text)]),
          ]),
      ]),
    ]);
  }
}

extension on Map<String, Object?> {
  /// How many times volume counts the weight of [set], a set of this
  /// exercise: its `implements`, times the sides done when it is `oneSided`.
  num timesCounted(Map<String, Object?> set) {
    final implements = switch (this['implements']) {
      final num count when count > 0 => count,
      _ => 1,
    };
    final sides = this['oneSided'] == true && set['sides'] == null ? 2 : 1;
    return implements * sides;
  }
}

/// Sets in a row that read the same, drawn as one line: numbered `1–3` when
/// they are working sets, tagged `W ×2` when they share a type.
typedef _Run = ({String label, String text, bool done});

extension on List<Map<String, Object?>> {
  List<_Run> toRuns(Format format, Units units) {
    const tags = {'warmup': 'W', 'drop': 'D', 'failure': 'F'};
    final runs = <({String? tag, int first, int count, String text, bool done})>[];
    var n = 0;
    for (final set in this) {
      final tag = tags[set['type']];
      final text = set.toSetText(format, units);
      final done = set['completed'] != false;
      if (tag == null) n++;
      if (runs.lastOrNull case final last? when last.tag == tag && last.text == text && last.done == done) {
        runs.last = (tag: tag, first: last.first, count: last.count + 1, text: text, done: done);
      } else {
        runs.add((tag: tag, first: n, count: 1, text: text, done: done));
      }
    }
    return [
      for (final run in runs)
        (
          label: switch ((run.tag, run.count)) {
            (final String tag, 1) => tag,
            (final String tag, final count) => '$tag ×$count',
            (null, 1) => '${run.first}',
            (null, final count) => '${run.first}–${run.first + count - 1}',
          },
          text: run.text,
          done: run.done,
        ),
    ];
  }
}
