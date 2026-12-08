import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

/// A v7 id minted at [at], with a fixed tail: the fold reads the creation time
/// off the id.
var _seq = 0;
String _v7(DateTime at) {
  final ms = at.millisecondsSinceEpoch.toRadixString(16).padLeft(12, '0');
  final tail = (_seq++).toRadixString(16).padLeft(12, '0');
  return '${ms.substring(0, 8)}-${ms.substring(8)}-7000-8000-$tail';
}

void main() {
  // v7 ids carry their creation time; sessions A, B, C were made on Oct 1
  final a = _v7(DateTime.utc(2026, 10, 1));
  final b = _v7(DateTime.utc(2026, 10, 1, 0, 0, 1));
  final c = _v7(DateTime.utc(2026, 10, 1, 0, 0, 2));
  final program = Program(name: 'Getting stronger', sessions: [a, b, c], perWeek: 3, weeks: 4);
  final now = DateTime.utc(2026, 10, 30, 12); // a Friday

  ProgramMark done(String id, int day) => ProgramMark(templateId: id, at: DateTime.utc(2026, 10, day), isWorkout: true);
  ProgramMark skipped(String id, int day) =>
      ProgramMark(templateId: id, at: DateTime.utc(2026, 10, day), isWorkout: false);
  ProgramAction act(ProgramActionKind kind, int day, {int? week}) =>
      ProgramAction(kind: kind, week: week, at: DateTime.utc(2026, 10, day, 12));

  ProgramPosition fold(List<ProgramMark> marks, [List<ProgramAction> actions = const []]) {
    return ProgramPosition.of(program, marks: marks, actions: actions, now: now);
  }

  test('a new program is week 1, everything remaining, the first session next', () {
    final position = fold([]);
    expect(position.week, 1);
    expect(position.remaining, [a, b, c]);
    expect(position.next, a);
    expect(position.paused, isFalse);
  });

  test('any order, any day: a cycle is complete when every session is done or skipped', () {
    final position = fold([done(c, 2), skipped(a, 5), done(b, 9)]);
    expect(position.week, 2);
    expect(position.done, isEmpty);
    expect(position.next, a);
  });

  test('doing a session twice counts once', () {
    final position = fold([done(a, 2), done(a, 3), done(b, 4)]);
    expect(position.week, 1);
    expect(position.remaining, [c]);
    expect(position.next, c);
  });

  group('fewer sessions than times a week (heart-api#521)', () {
    final e = _v7(DateTime.utc(2026, 10, 1, 0, 0, 3));
    // after the rule came: the cutoff is in the past for these
    final later = DateTime.utc(2027, 1, 4); // a Monday
    ProgramMark did(String id, int day) => ProgramMark(
      templateId: id,
      at: later.add(Duration(days: day)),
      isWorkout: true,
    );
    ProgramPosition foldOf(Program program, List<ProgramMark> marks, {DateTime? at}) {
      return ProgramPosition.of(
        program,
        marks: marks,
        actions: const [],
        now: at ?? later.add(const Duration(days: 40)),
      );
    }

    test('one session three times a week is a week of three', () {
      final one = Program(name: 'p', sessions: [a], perWeek: 3, weeks: 8);
      expect(foldOf(one, []).remaining, [a, a, a]);

      final once = foldOf(one, [did(a, 0)]);
      expect(once.week, 1, reason: 'the week holds three');
      expect(once.remaining, [a, a]);
      expect(once.next, a);
      expect(once.done, isEmpty, reason: 'not done as many times as the week holds it');

      final three = foldOf(one, [did(a, 0), did(a, 2), did(a, 4)]);
      expect(three.week, 2);
      expect(three.remaining, [a, a, a]);
    });

    test('two sessions three times a week go A, B, A, then B, A, B', () {
      final two = Program(name: 'p', sessions: [a, b], perWeek: 3);
      expect(foldOf(two, []).remaining, [a, b, a]);
      expect(foldOf(two, []).sessionsIn(2), [b, a, b]);
      expect(foldOf(two, []).sessionsIn(3), [a, b, a]);

      final ab = foldOf(two, [did(a, 0), did(b, 2)]);
      expect(ab.week, 1);
      expect(ab.remaining, [a]);
      expect(ab.done, {b});

      // B twice is one more B than the week holds: it counts for nothing
      expect(foldOf(two, [did(b, 0), did(b, 2)]).remaining, [a, a]);

      final week2 = foldOf(two, [did(a, 0), did(b, 2), did(a, 4)]);
      expect(week2.week, 2);
      expect(week2.remaining, [b, a, b]);
      expect(week2.next, b);
      expect(week2.sessionsIn(1), isEmpty, reason: 'behind');
      expect(week2.sessionsIn(3), [a, b, a]);

      final week3 = foldOf(two, [did(a, 0), did(b, 2), did(a, 4), did(b, 7), did(a, 9), did(b, 11)]);
      expect(week3.week, 3);
      expect(week3.next, a);
    });

    test('a week opened before the rule came counts as it always did', () {
      final one = Program(name: 'p', sessions: [a], perWeek: 3, weeks: 8);
      final before = ProgramPosition.of(
        one,
        marks: [done(a, 2), done(a, 9)],
        actions: const [],
        now: DateTime.utc(2026, 10, 30),
      );
      expect(before.week, 3, reason: 'one workout closed each week, then');

      // the week the last old one opened stays old; the first opened after the rule fills
      final across = foldOf(one, [done(a, 2), did(a, 0)]);
      expect(across.week, 2, reason: 'week 1 closed the old way, before the rule');
      expect(across.remaining, [a, a], reason: 'week 2 opened after it: a week of three');
    });

    test('a week of tests is never filled', () {
      final tested = Program(
        name: 'p',
        sessions: [a, b, c],
        perWeek: 4,
        tests: {a: const ProgramTest(), b: const ProgramTest()},
        phases: [
          ProgramPhase(name: 'Find your maxes', sessions: [a, b], cycles: 1),
          ProgramPhase(name: 'Train', sessions: [c]),
        ],
      );
      final tests = foldOf(tested, [did(a, 0), did(b, 1)]);
      expect(tests.week, 2, reason: 'each max tested once');
      expect(tests.remaining, [c, c, c, c], reason: 'the training phase fills');
    });

    test('a session swapped mid-week leaves a full week as it was', () {
      final full = Program(name: 'p', sessions: [a, b, c], perWeek: 3);
      final swapped = Program(
        name: 'p',
        sessions: [a, b, _v7(DateTime.utc(2027, 1, 5))],
        perWeek: 3,
      );
      expect(foldOf(full, [did(a, 0)]).remaining, [b, c]);
      // the new session joined after the week opened: the week holds A and B, and isn't padded
      expect(foldOf(swapped, [did(a, 0)]).remaining, [b]);
    });

    test('a session added later changes no week behind it', () {
      // two weeks of A, B rotation, then C joins on day 14
      final c2 = _v7(later.add(const Duration(days: 14)));
      final marks = [did(a, 0), did(b, 2), did(a, 4), did(b, 7), did(a, 9), did(b, 11)];
      final before = foldOf(Program(name: 'p', sessions: [a, b], perWeek: 3, weeks: 3), marks);
      final after = foldOf(Program(name: 'p', sessions: [a, b, c2], perWeek: 3, weeks: 3), marks);
      expect(before.week, 3);
      expect(after.week, 3, reason: 'the weeks that went round A and B stay as they were');
      expect(after.finished, isFalse);
      expect(after.remaining, [a, b, c2], reason: 'the week after it joined holds all three');
    });

    test('repeating the week just finished runs it again from where its turn stood', () {
      final two = Program(name: 'p', sessions: [a, b], perWeek: 3);
      final repeated = ProgramPosition.of(
        two,
        marks: [did(a, 0), did(b, 2), did(a, 4)],
        actions: [ProgramAction(kind: .repeat, at: later.add(const Duration(days: 5)))],
        now: later.add(const Duration(days: 40)),
      );
      expect(repeated.week, 1);
      expect(repeated.remaining, [a, b, a]);
    });

    test('a new phase starts its own turn', () {
      final phased = Program(
        name: 'p',
        sessions: [a, b, c, e],
        perWeek: 3,
        phases: [
          ProgramPhase(sessions: [a, b], cycles: 1),
          ProgramPhase(sessions: [c, e]),
        ],
      );
      final second = foldOf(phased, [did(a, 0), did(b, 2), did(a, 4)]);
      expect(second.week, 2);
      expect(second.remaining, [c, e, c]);
      expect(second.next, c);
    });

    test('a finished program has nothing left, and no weeks past its end', () {
      final one = Program(name: 'p', sessions: [a], perWeek: 2, weeks: 1);
      final finished = foldOf(one, [did(a, 0), did(a, 2)]);
      expect(finished.finished, isTrue);
      expect(finished.remaining, isEmpty);
      expect(finished.next, isNull);
      expect(finished.sessionsIn(2), isEmpty);
    });

    test('a week opened before the rule came stays as it was, whenever its sessions are done', () {
      final one = Program(name: 'p', sessions: [a], perWeek: 3);
      // opened in October, done after the rule: one workout still closes it
      final across = foldOf(one, [skipped(a, 30)]);
      expect(across.week, 2);
      final straddle = ProgramPosition.of(
        Program(name: 'p', sessions: [a, b], perWeek: 3),
        marks: [done(a, 30), did(b, 0)],
        actions: const [],
        now: later.add(const Duration(days: 1)),
      );
      expect(straddle.week, 2, reason: 'the week that opened on Oct 30 needed A and B, as it always did');
    });

    test('the weeks ahead are as many as the program has', () {
      final two = Program(name: 'p', sessions: [a, b], perWeek: 3, weeks: 2);
      final position = foldOf(two, []);
      expect(position.sessionsIn(2), [b, a, b]);
      expect(position.sessionsIn(3), isEmpty);
      expect(() => (position.sessionsIn(1) as List).add(a), throwsUnsupportedError);
    });

    test('as many sessions as times a week, or more, or no target, run as they always have', () {
      final more = Program(name: 'p', sessions: [a, b, c], perWeek: 2);
      expect(foldOf(more, []).remaining, [a, b, c]);
      expect(foldOf(more, [did(a, 0), did(b, 1)]).week, 1);
      final none = Program(name: 'p', sessions: [a]);
      expect(foldOf(none, [did(a, 0)]).week, 2);
    });
  });

  test('a mark naming no current session moves nothing', () {
    final position = fold([
      ProgramMark(templateId: null, at: DateTime.utc(2026, 10, 2), isWorkout: true),
      ProgramMark(templateId: 'gone', at: DateTime.utc(2026, 10, 3), isWorkout: true),
    ]);
    expect(position.done, isEmpty);
    expect(position.week, 1);
  });

  test('a session added later joins the next cycle, never undoes the past', () {
    final d = _v7(DateTime.utc(2026, 10, 3));
    final grown = Program(name: 'p', sessions: [a, b, c, d]);
    final position = ProgramPosition.of(
      grown,
      marks: [done(a, 2), done(b, 4), done(c, 6)],
      actions: const [],
      now: now,
    );
    expect(position.week, 2, reason: 'D was added after the first cycle opened');
    expect(position.remaining, [a, b, c, d]);
  });

  test('marks older than every session, a clock behind, still complete a cycle', () {
    final late = Program(name: 'p', sessions: [_v7(DateTime.utc(2026, 11)), _v7(DateTime.utc(2026, 11))]);
    final position = ProgramPosition.of(
      late,
      marks: [
        ProgramMark(templateId: late.sessions.first, at: DateTime.utc(2026, 10, 2), isWorkout: true),
        ProgramMark(templateId: late.sessions.last, at: DateTime.utc(2026, 10, 3), isWorkout: true),
      ],
      actions: const [],
      now: now,
    );
    expect(position.week, 2);
  });

  test('an old template filed into the program later joins when it was filed, not when it was made', () {
    final old = _v7(DateTime.utc(2025, 1, 1));
    final filed = Program(
      name: 'p',
      sessions: [a, b, c, old],
      joined: {old: DateTime.utc(2026, 10, 3)},
    );
    final position = ProgramPosition.of(
      filed,
      marks: [done(a, 2), done(b, 4), done(c, 6)],
      actions: const [],
      now: now,
    );
    expect(position.week, 2, reason: 'the old template joined after the first cycle opened');
  });

  test('a paused or finished program has no weekly target; the count stays a fact', () {
    expect(fold([done(a, 26)]).target, 3);
    final paused = fold([done(a, 26)], [act(.pause, 27)]);
    expect(paused.target, isNull);
    expect(paused.thisWeek, 1);
  });

  test('repeat right after a cycle runs that week again', () {
    final position = fold([done(a, 2), done(b, 3), done(c, 4)], [act(.repeat, 4)]);
    expect(position.week, 1);
    expect(position.remaining, [a, b, c]);
  });

  test('repeat mid-cycle restarts the open cycle at its week', () {
    final position = fold([done(a, 2), done(b, 3), done(c, 4), done(a, 6)], [act(.repeat, 6)]);
    expect(position.week, 2);
    expect(position.done, isEmpty);
  });

  test('replay goes back to its week', () {
    final marks = [
      for (var day = 2; day < 11; day += 3) ...[done(a, day), done(b, day), done(c, day)],
    ];
    final position = fold(marks, [act(.replay, 11, week: 1)]);
    expect(position.week, 1);
  });

  test('pause holds until a resume or a program workout; a skip keeps it paused', () {
    expect(fold([], [act(.pause, 2)]).paused, isTrue);
    expect(fold([], [act(.pause, 2), act(.resume, 3)]).paused, isFalse);
    expect(fold([skipped(a, 3)], [act(.pause, 2)]).paused, isTrue);
    expect(fold([done(a, 3)], [act(.pause, 2)]).paused, isFalse);
  });

  test('a program with a length finishes; then nothing is next', () {
    final marks = [
      for (var week = 0; week < 4; week++) ...[done(a, 2 + week * 3), done(b, 2 + week * 3), done(c, 2 + week * 3)],
    ];
    final position = fold(marks);
    expect(position.week, 5);
    expect(position.finished, isTrue);
    expect(position.next, isNull);
  });

  test('this week counts program workouts since the first weekday, not skips', () {
    final marks = [done(a, 25), done(b, 26), done(c, 27), skipped(a, 28), done(b, 31)];
    expect(fold(marks).thisWeek, 3, reason: 'Mon 26, Tue 27 and Sat 31; Sun 25 is the week before');
    final sundays = ProgramPosition.of(
      program,
      marks: marks,
      actions: const [],
      now: now,
      firstWeekday: DateTime.sunday,
    );
    expect(sundays.thisWeek, 4);
  });

  test('the position goes over the wire', () {
    expect(fold([done(a, 2)]).toMap(), {
      'week': 1,
      'done': [a],
      'remaining': [b, c],
      'next': b,
      'paused': false,
      'lighter': false,
      'finished': false,
      'thisWeek': 0,
      'target': 3,
    });
  });

  test('the current base is the latest', () {
    final bases = currentBases([
      ProgramBase(exerciseId: 'e1', value: 100, at: DateTime.utc(2026, 10, 1)),
      ProgramBase(exerciseId: 'e1', value: 102.5, at: DateTime.utc(2026, 10, 8)),
      ProgramBase(exerciseId: 'e2', value: 60, at: DateTime.utc(2026, 10, 1)),
    ]);
    expect(bases['e1']?.value, 102.5);
    expect(bases['e2']?.value, 60);
  });

  group('a share of the base as a set target', () {
    test('reads and writes share beside the measures', () {
      final target = SetTarget.fromJson(const {
        'share': 0.85,
        'reps': {'min': 5},
      });
      expect(target.share, 0.85);
      expect(target[TargetMeasure.reps], const TargetRange(min: 5));
      expect(target.toMap(), {
        'reps': {'min': 5},
        'share': 0.85,
      });
      expect(target.withShare(null).toMap().containsKey('share'), isFalse);
      expect(SetTarget(const {}, share: 0.7).isEmpty, isFalse);
    });
  });

  group('lighter weeks (heart-api#229)', () {
    test('a program schedules every Nth cycle lighter', () {
      final scheduled = Program(name: 'p', sessions: [a, b, c], deload: const Deload(every: 2));
      List<ProgramMark> cycle(int day) => [done(a, day), done(b, day), done(c, day)];
      ProgramPosition at(List<ProgramMark> marks) =>
          ProgramPosition.of(scheduled, marks: marks, actions: const [], now: now);
      expect(at([]).lighter, isFalse, reason: 'week 1');
      expect(at(cycle(2)).lighter, isTrue, reason: 'week 2');
      expect(at([...cycle(2), ...cycle(5)]).lighter, isFalse, reason: 'week 3');
    });

    test('the user can take one on demand, and it ends with its cycle', () {
      expect(fold([done(a, 2)], [act(.lighter, 2)]).lighter, isTrue);
      expect(fold([done(a, 2), done(b, 3), done(c, 4)], [act(.lighter, 2)]).lighter, isFalse);
    });

    test('a deload round-trips on a program, and is checked', () {
      final program = Program.fromJson(const {
        'name': 'p',
        'deload': {'every': 6, 'load': 0.9, 'volume': 0.5},
      });
      expect(program.deload, const Deload(every: 6));
      expect(program.toMap()['deload'], {'every': 6, 'load': 0.9, 'volume': 0.5});
      expect(program.without({.deload}).deload, isNull);
      expect(() => Deload.fromJson(const {'every': 1}), throwsArgumentError);
      expect(() => Deload.fromJson(const {'every': 4, 'load': 0}), throwsArgumentError);
    });
  });

  group('phases and tests (heart-api#233)', () {
    final phased = Program(
      name: 'p',
      sessions: [a, b, c],
      phases: [
        ProgramPhase(name: 'Volume', sessions: [a, b], cycles: 2),
        ProgramPhase(name: 'Test', sessions: [c], cycles: 1),
        ProgramPhase(name: 'Again', sessions: [a, b]),
      ],
    );
    ProgramPosition at(List<ProgramMark> marks, [List<ProgramAction> actions = const []]) =>
        ProgramPosition.of(phased, marks: marks, actions: actions, now: now);

    test('each phase runs its own sessions for its cycles, the last repeating', () {
      expect(phased.phaseOf(1), 0);
      expect(phased.phaseOf(2), 0);
      expect(phased.phaseOf(3), 1);
      expect(phased.phaseOf(4), 2);
      expect(phased.phaseOf(40), 2);

      expect(at([]).remaining, [a, b]);
      final third = at([done(a, 2), done(b, 3), done(a, 5), done(b, 6)]);
      expect((third.week, third.phase), (3, 1));
      expect(third.remaining, [c]);
      final fourth = at([done(a, 2), done(b, 3), done(a, 5), done(b, 6), done(c, 8)]);
      expect((fourth.week, fourth.phase, fourth.next), (4, 2, a));
    });

    test('a phase whose sessions are all gone runs every session, never stalls', () {
      final gone = Program(name: 'p', sessions: [a, b], phases: phased.phases);
      final third = ProgramPosition.of(
        gone,
        marks: [done(a, 2), done(b, 3), done(a, 5), done(b, 6)],
        actions: const [],
        now: now,
      );
      expect(third.week, 3);
      expect(third.remaining, [a, b]);
      final after = ProgramPosition.of(
        gone,
        marks: [done(a, 2), done(b, 3), done(a, 5), done(b, 6), done(a, 8), done(b, 9)],
        actions: const [],
        now: now,
      );
      expect(after.week, 4);
    });

    test('replay goes back across phases', () {
      final replayed = at([done(a, 2), done(b, 3), done(a, 5), done(b, 6)], [act(.replay, 7, week: 1)]);
      expect((replayed.week, replayed.phase), (1, 0));
    });

    test('without phases, one repeating phase of every session', () {
      expect(Program(name: 'p', sessions: [a]).phaseOf(9), isNull);
      expect(fold([]).phase, isNull);
    });

    test('phases and tests round-trip, and are checked', () {
      final json = {
        'name': 'p',
        'rules': {},
        'phases': [
          {
            'name': 'Volume',
            'sessions': [a],
            'cycles': 2,
          },
          {
            'sessions': [b],
          },
        ],
        'tests': {
          c: {'share': 0.9},
        },
        'archived': false,
        'sessions': [a, b, c],
      };
      final program = Program.fromJson(json);
      expect(program.tests[c]?.share, 0.9);
      expect(program.toMap(), json);
      expect(program.without({.phases, .tests}).toMap().keys, isNot(contains('phases')));
      expect(() => ProgramPhase.fromJson(const {'sessions': []}), throwsArgumentError);
      expect(() => ProgramTest.fromJson(const {'share': 1.5}), throwsArgumentError);
    });
  });
}
