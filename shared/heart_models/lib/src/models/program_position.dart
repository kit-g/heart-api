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

  const new({required this.templateId, required this.at, required this.isWorkout});

  /// A workout of the program, at its start.
  factory workout(Workout workout) {
    return ProgramMark(templateId: workout.templateId, at: workout.start, isWorkout: true);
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
    return {'templateId': ?templateId, 'at': at.toUtc().toIso8601String(), 'isWorkout': isWorkout};
  }
}

/// Where the user stands in a program, worked out from its history and never
/// stored (`docs/2026-10-13.programs.md` in heart-api). The app, the developer
/// API and MCP all call [ProgramPosition.of], so they agree.
///
/// Two clocks, independent of each other. The program [week] moves when a cycle
/// is complete: every session in it done or skipped, in any order, on any day.
/// A program with fewer sessions than [Program.perWeek] fills the week by
/// going round them in turn, and the turn carries over: two sessions three
/// times a week are A, B, A, then B, A, B; one is A, A, A. A week of tests is
/// never filled, nor one opened before the rule came (2026-12-15).
/// The calendar week only counts: [thisWeek] against [Program.perWeek].
abstract interface class ProgramPosition implements Model {
  /// The program week, from 1.
  int get week;

  /// The open cycle's sessions already done or skipped, as many times as the
  /// cycle holds them.
  Set<String> get done;

  /// The open cycle's sessions still to do, in the order the cycle holds them.
  /// A session a filled cycle holds more than once is here once for each time
  /// still to do.
  List<String> get remaining;

  /// The sessions program [week] holds, in order: the open cycle's for this
  /// [week], and for a later one, what it will hold if every week between is
  /// done as it stands. Empty for a week already behind.
  List<String> sessionsIn(int week);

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
  /// - A cycle with fewer sessions than [Program.perWeek] is filled by going
  ///   round them, from where the last filled cycle stopped, and from the
  ///   first again in a new phase. Only the sessions joined by then count, so
  ///   one added later changes no week behind it. Not a cycle of test
  ///   sessions, and not one opened before the rule came (2026-12-15), which
  ///   counts as it always did.
  /// - `repeat` back a week runs it again from where its turn stood.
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
    // the sessions program week [at] runs, each once: its phase's, or all of
    // them, also when none of the phase's are left, so deleting them never
    // stalls a week
    List<String> sessionsOf(int at) {
      final phase = switch (program.phaseOf(at)) {
        final int phase => [
          for (final id in program.phases[phase].sessions)
            if (program.sessions.contains(id)) id,
        ],
        null => const <String>[],
      };
      return {...(phase.isEmpty ? program.sessions : phase)}.toList();
    }

    DateTime? created(String id) => program.joined[id] ?? DateTime.tryParse(id) ?? timestampOfUuidV7(id);

    // whether week [at], opened at [opened], is filled as it stands at
    // [moment]: it opened after the rule came, fewer of its sessions had
    // joined by [moment] than perWeek, and none is a test. Counting only what
    // had joined keeps a session added later from changing a week behind it,
    // and lets one swapped in mid-week stop the padding from then on
    bool fills(int at, {required DateTime opened, required DateTime moment}) {
      final per = program.perWeek;
      if (per == null || opened.isBefore(_fillsFrom)) return false;
      final sessions = sessionsOf(at);
      if (sessions.any(program.tests.containsKey)) return false;
      final joined = [
        for (final id in sessions)
          if (created(id) case final c when c == null || !c.isAfter(moment)) id,
      ];
      return joined.length < per;
    }

    // [sessions] gone round from [turn] up to perWeek
    List<String> fill(List<String> sessions, int turn) {
      final per = program.perWeek;
      if (per == null || sessions.isEmpty) return sessions;
      return [for (var i = 0; i < per; i++) sessions[(turn + i) % sessions.length]];
    }

    final events = <(DateTime, Object)>[
      for (final mark in marks) (mark.at, mark),
      for (final action in actions) (action.at, action),
    ]..sort((a, b) => a.$1.compareTo(b.$1));

    var week = 1;
    var paused = false;
    var lighterNow = false;
    // where the turn round a filled week's sessions stands, and where it stood
    // when the open cycle opened and the one before it, for a repeat
    var turn = 0;
    var turnAtOpen = 0;
    var turnBefore = 0;
    // the open cycle's sessions, each once, fixed by its first mark, and when
    List<String>? base;
    DateTime? openedAt;
    final had = <String, int>{};

    void open(int at, {int? from}) {
      // a new phase starts its own turn
      final next = program.phaseOf(at) == program.phaseOf(week) ? (from ?? turn) : 0;
      turnBefore = turnAtOpen;
      week = at;
      turn = turnAtOpen = next;
      base = null;
      openedAt = null;
      lighterNow = false;
      had.clear();
    }

    int need(List<String> cycle, String id) => cycle.where((each) => each == id).length;

    for (final (at, event) in events) {
      switch (event) {
        case ProgramMark mark:
          if (mark.isWorkout) paused = false;
          if (base == null) {
            final sessions = sessionsOf(week);
            final existing = [
              for (final id in sessions)
                if (created(id) case final c when c == null || !c.isAfter(at)) id,
            ];
            // none older than the mark is a clock that ran behind, not a cycle
            // that needs nothing: it would never complete
            base = existing.isEmpty ? sessions : existing;
            openedAt = at;
          }
          final filled = fills(week, opened: openedAt!, moment: at);
          final cycle = filled ? fill(base!, turn) : base!;
          if (mark.templateId case final String id when (had[id] ?? 0) < need(cycle, id)) {
            had[id] = (had[id] ?? 0) + 1;
          }
          if (cycle.isNotEmpty && cycle.every((id) => (had[id] ?? 0) >= need(cycle, id))) {
            if (filled) turn += cycle.length;
            open(week + 1);
          }
        case ProgramAction(kind: .repeat):
          // back a week runs the one just finished again, from where its turn stood
          final back = base == null && had.isEmpty && week > 1;
          final again = back ? week - 1 : week;
          final from = back ? turnBefore : turnAtOpen;
          week = again;
          open(again, from: from);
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

    final finished = switch (program.weeks) {
      final int weeks => week > weeks,
      null => false,
    };
    final openSessions = base ?? sessionsOf(week);
    final filledNow = fills(week, opened: openedAt ?? now, moment: now);
    final current = switch (finished) {
      true => const <String>[],
      false when filledNow => fill(openSessions, turn),
      false => openSessions,
    };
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

    // the weeks ahead, as the turn will stand once each before is done
    final opened = week;
    List<String> sessionsIn(int at) {
      final beyond = switch (program.weeks) {
        final int weeks => at > weeks,
        null => false,
      };
      if (at < opened || beyond) return const [];
      if (at == opened) return List.unmodifiable(current);
      var next = turn + (filledNow ? current.length : 0);
      var phase = program.phaseOf(opened);
      for (var between = opened + 1; between <= at; between++) {
        if (program.phaseOf(between) != phase) {
          phase = program.phaseOf(between);
          next = 0;
        }
        if (between == at) break;
        if (fills(between, opened: now, moment: now)) next += program.perWeek!;
      }
      final ahead = sessionsOf(at);
      return List.unmodifiable(fills(at, opened: now, moment: now) ? fill(ahead, next) : ahead);
    }

    final start = _weekStart(now, firstWeekday);
    final thisWeek = marks.where((mark) {
      if (!mark.isWorkout) return false;
      final at = now.isUtc ? mark.at.toUtc() : mark.at.toLocal();
      return !at.isBefore(start) && at.isBefore(start.add(const Duration(days: 7)));
    }).length;

    return _ProgramPosition(
      week: week,
      done: done,
      sessionsOf: sessionsIn,
      remaining: remaining,
      next: remaining.firstOrNull,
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
    if (action case ProgramAction(kind: .stage, :final exercise?, :final stage?)) {
      final key = action.slot ?? exercise;
      final held = current[key];
      if (held == null || !action.at.isBefore(held.$1)) current[key] = (action.at, stage);
    }
  }
  return {for (final MapEntry(:key, :value) in current.entries) key: value.$2};
}

/// From when a program week with fewer sessions than [Program.perWeek] is
/// filled (heart-api#521): a cycle opened before it counts as it always did,
/// one session done once each, so nobody's week moved back when the rule came.
/// The day the release that carries it goes out, or after.
final _fillsFrom = DateTime.utc(2026, 12, 15);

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

  final List<String> Function(int week) _sessionsOf;

  const new({
    required this.week,
    required List<String> Function(int week) sessionsOf,
    required this.done,
    required this.remaining,
    required this.next,
    required this.paused,
    required this.phase,
    required this.lighter,
    required this.finished,
    required this.thisWeek,
    required this.target,
  }) : _sessionsOf = sessionsOf;

  @override
  List<String> sessionsIn(int week) => _sessionsOf(week);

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
