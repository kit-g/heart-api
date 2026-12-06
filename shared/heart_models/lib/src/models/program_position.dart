import 'misc.dart';
import 'program.dart';
import 'skip.dart';
import 'uuid.dart';
import 'workout.dart';

/// One thing that happened in a program: a workout done, or a session skipped.
/// What a [ProgramPosition] is folded from, beside the program's actions.
final class ProgramMark implements Model {
  /// The session it was for; null when it named none, or its template is gone.
  final String? templateId;

  final DateTime at;

  /// A workout resumes a paused program; a skip doesn't.
  final bool isWorkout;

  const new({
    required this.templateId,
    required this.at,
    required this.isWorkout,
  });

  /// A workout of the program, at its start.
  factory workout(Workout workout) {
    return ProgramMark(
      templateId: workout.templateId,
      at: workout.start,
      isWorkout: true,
    );
  }

  factory skip(TrainingSkip skip) => ProgramMark(templateId: skip.templateId, at: skip.at, isWorkout: false);

  factory fromJson(Map json) {
    return ProgramMark(
      templateId: json['templateId'] as String?,
      at: DateTime.parse(json['at'] as String),
      isWorkout: json['isWorkout'] == true,
    );
  }

  @override
  Map<String, dynamic> toMap() {
    return {
      'templateId': ?templateId,
      'at': at.toUtc().toIso8601String(),
      'isWorkout': isWorkout,
    };
  }
}

/// Where the user stands in a program, worked out from its history and never
/// stored (`docs/2026-10-13.programs.md` in heart-api). The app, the developer
/// API and MCP all call [ProgramPosition.of], so they agree.
///
/// Two clocks, independent of each other. The program [week] moves when a cycle
/// is complete: every session in it done or skipped, in any order, on any day.
/// A program with fewer sessions than [Program.perWeek] repeats them in order
/// to fill the week ([ProgramWeeks.sessionsIn]): one session three times a
/// week is a cycle of three, two are A, B, A.
/// The calendar week only counts: [thisWeek] against [Program.perWeek].
abstract interface class ProgramPosition implements Model {
  /// The program week, from 1.
  int get week;

  /// The open cycle's sessions already done or skipped, as many times as the
  /// cycle holds them.
  Set<String> get done;

  /// The open cycle's sessions still to do, in program order. A session the
  /// cycle holds more than once is here once for each time still to do.
  List<String> get remaining;

  /// The session to suggest: the first one remaining. Null when the program
  /// has no sessions, or is finished.
  String? get next;

  bool get paused;

  /// The phase the open cycle is in, an index into [Program.phases]; null
  /// without phases. [week] stays the whole program's.
  int? get phase;

  /// Whether the open cycle is a lighter one: one the program schedules
  /// ([Program.deload]) or one the user asked for. Nothing moves in it and
  /// nothing counts as a miss (`Progression.next`).
  bool get lighter;

  /// A program with a length is finished once its week passes it.
  bool get finished;

  /// Program workouts in the calendar week that holds `now`.
  int get thisWeek;

  /// What [thisWeek] counts toward: [Program.perWeek], or null while the
  /// program is paused or finished. A paused week is no week at all, so illness
  /// never reads as "0 of 3".
  int? get target;

  /// Folds [marks] (the program's workouts and skips) and [actions] in time
  /// order. [now] sets the calendar week and its zone: a local `now` counts
  /// local weeks. [firstWeekday] is ISO, 1 Monday to 7 Sunday.
  ///
  /// The rules:
  /// - A cycle's sessions are fixed by its first mark: the sessions that had
  ///   joined the program by then ([Program.joined], else the id's time). One
  ///   added later joins the next cycle, so adding a session never undoes a
  ///   past week. Before any mark, or when none had joined (a clock behind),
  ///   all of them.
  /// - A mark completes one of its session's places in the open cycle; one
  ///   more than the cycle holds counts for nothing. A mark naming no current
  ///   session moves nothing.
  /// - `repeat` with nothing in the open cycle goes back a week, to run the one
  ///   just finished again; otherwise it restarts the open cycle at its week.
  /// - `replay` opens a new cycle at its week.
  /// - `pause` holds until a `resume` or a program workout.
  /// - `lighter` makes the open cycle a lighter one, until it closes.
  factory of(
    Program program, {
    required Iterable<ProgramMark> marks,
    required Iterable<ProgramAction> actions,
    required DateTime now,
    int firstWeekday = DateTime.monday,
  }) {
    DateTime? created(String id) => program.joined[id] ?? DateTime.tryParse(id) ?? timestampOfUuidV7(id);

    final events = <(DateTime, Object)>[
      for (final mark in marks) (mark.at, mark),
      for (final action in actions) (action.at, action),
    ]..sort((a, b) => a.$1.compareTo(b.$1));

    var week = 1;
    var paused = false;
    var lighterNow = false;
    // the open cycle, each session as many times as the week holds it
    List<String>? cycle;
    final had = <String, int>{};

    void open(int at) {
      week = at;
      cycle = null;
      lighterNow = false;
      had.clear();
    }

    int need(List<String> cycle, String id) => cycle.where((each) => each == id).length;

    for (final (at, event) in events) {
      switch (event) {
        case ProgramMark mark:
          if (mark.isWorkout) paused = false;
          if (cycle == null) {
            final sessions = program.unfilledIn(week);
            final existing = [
              for (final id in sessions)
                if (created(id) case final c when c == null || !c.isAfter(at)) id,
            ];
            // none older than the mark is a clock that ran behind, not a cycle
            // that needs nothing: it would never complete
            cycle = program.fill(existing.isEmpty ? sessions : existing);
          }
          final current = cycle!;
          if (mark.templateId case final String id when (had[id] ?? 0) < need(current, id)) {
            had[id] = (had[id] ?? 0) + 1;
          }
          if (current.isNotEmpty && current.every((id) => (had[id] ?? 0) >= need(current, id))) open(week + 1);
        case ProgramAction(kind: .repeat):
          open(cycle == null && had.isEmpty && week > 1 ? week - 1 : week);
        case ProgramAction(kind: .replay, week: final int to):
          open(to);
        case ProgramAction(kind: .pause):
          paused = true;
        case ProgramAction(kind: .resume):
          paused = false;
        case ProgramAction(kind: .lighter):
          lighterNow = true;
        default:
          break;
      }
    }

    final current = cycle ?? program.sessionsIn(week);
    final counted = <String, int>{};
    final remaining = <String>[];
    for (final id in current) {
      // the places already done are the first ones of each session
      if ((counted[id] ?? 0) < (had[id] ?? 0)) {
        counted[id] = (counted[id] ?? 0) + 1;
      } else {
        remaining.add(id);
      }
    }
    final done = {
      for (final id in current.toSet())
        if ((had[id] ?? 0) >= need(current, id)) id,
    };
    final finished = switch (program.weeks) {
      final int weeks => week > weeks,
      null => false,
    };

    final start = _weekStart(now, firstWeekday);
    final thisWeek = marks.where((mark) {
      if (!mark.isWorkout) return false;
      final at = now.isUtc ? mark.at.toUtc() : mark.at.toLocal();
      return !at.isBefore(start) && at.isBefore(start.add(const Duration(days: 7)));
    }).length;

    return _ProgramPosition(
      week: week,
      done: done,
      remaining: remaining,
      next: finished ? null : remaining.firstOrNull,
      paused: paused,
      phase: program.phaseOf(week),
      lighter: lighterNow || (program.deload?.lightens(week) ?? false),
      finished: finished,
      thisWeek: thisWeek,
      target: paused || finished ? null : program.perWeek,
    );
  }
}

/// Midnight starting the week that holds [now], in [now]'s zone.
DateTime _weekStart(DateTime now, int firstWeekday) {
  final back = (now.weekday - firstWeekday) % 7;
  return now.isUtc ? DateTime.utc(now.year, now.month, now.day - back) : DateTime(now.year, now.month, now.day - back);
}

/// The current base of each exercise, or of each slot that has its own: the
/// latest value, keyed by [ProgramBase.slot] when it has one and by the
/// exercise id otherwise.
Map<String, ProgramBase> currentBases(Iterable<ProgramBase> bases) {
  final current = <String, ProgramBase>{};
  for (final base in bases) {
    final key = base.slot ?? base.exerciseId;
    final held = current[key];
    if (held == null || !base.at.isBefore(held.at)) current[key] = base;
  }
  return current;
}

/// The stage each stages rule is on: the latest [ProgramActionKind.stage]
/// action, keyed by its slot when it has one and by the exercise otherwise.
/// One without an action is on its first stage.
Map<String, int> currentStages(Iterable<ProgramAction> actions) {
  final current = <String, (DateTime, int)>{};
  for (final action in actions) {
    if (action case ProgramAction(
      kind: .stage,
      :final exercise?,
      :final stage?,
    )) {
      final key = action.slot ?? exercise;
      final held = current[key];
      if (held == null || !action.at.isBefore(held.$1)) current[key] = (action.at, stage);
    }
  }
  return {for (final MapEntry(:key, :value) in current.entries) key: value.$2};
}

class _ProgramPosition implements ProgramPosition {
  @override
  final int week;
  @override
  final Set<String> done;
  @override
  final List<String> remaining;
  @override
  final String? next;
  @override
  final bool paused;
  @override
  final int? phase;
  @override
  final bool lighter;
  @override
  final bool finished;
  @override
  final int thisWeek;
  @override
  final int? target;

  const new({
    required this.week,
    required this.done,
    required this.remaining,
    required this.next,
    required this.paused,
    required this.phase,
    required this.lighter,
    required this.finished,
    required this.thisWeek,
    required this.target,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'week': week,
      'done': done.toList(),
      'remaining': remaining,
      'next': ?next,
      'paused': paused,
      'phase': ?phase,
      'lighter': lighter,
      'finished': finished,
      'thisWeek': thisWeek,
      'target': ?target,
    };
  }
}

/// The sessions of a program's week.
extension ProgramWeeks on Program {
  /// The sessions program [week] runs, in order: its phase's, or all of them,
  /// also when none of the phase's are left, so deleting them never stalls a
  /// week. With fewer than [perWeek], repeated in order to fill the week (one
  /// session three times a week; A, B, A), each week again from the first.
  List<String> sessionsIn(int week) => fill(unfilledIn(week));

  /// [week]'s sessions, each once.
  List<String> unfilledIn(int week) {
    final phase = switch (phaseOf(week)) {
      final int phase => [
        for (final id in phases[phase].sessions)
          if (sessions.contains(id)) id,
      ],
      null => const <String>[],
    };
    return phase.isEmpty ? sessions : phase;
  }

  /// [sessions] repeated in order up to [perWeek], when there are fewer.
  List<String> fill(List<String> sessions) {
    final per = perWeek;
    if (per == null || sessions.isEmpty || sessions.length >= per) return sessions;
    return [for (var i = 0; i < per; i++) sessions[i % sessions.length]];
  }
}
