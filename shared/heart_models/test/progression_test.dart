import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

final _bench = Exercise.fromJson({
  'id': '018f2c9a-0000-7000-8000-000000000001',
  'name': 'Bench Press',
  'category': 'Barbell',
  'target': 'Chest',
});

final _plank = Exercise.fromJson({
  'id': '018f2c9a-0000-7000-8000-000000000002',
  'name': 'Plank',
  'category': 'Duration',
  'target': 'Core',
});

/// A ticked working set of [reps] aiming at [target].
ExerciseSet _set(int reps, {SetTarget? target, double weight = 100, SetType type = SetType.normal, bool done = true}) {
  return ExerciseSet(_bench, reps: reps, weight: weight, target: target, setType: type)..isCompleted = done;
}

SetTarget _reps(num min, [num? max, bool amrap = false]) =>
    SetTarget({TargetMeasure.reps: TargetRange(min: min, max: max, amrap: amrap)});

final _assistedDip = Exercise.fromJson({
  'id': '018f2c9a-0000-7000-8000-000000000003',
  'name': 'Chest Dip (Assisted)',
  'category': 'Assisted Body Weight',
  'target': 'Chest',
});

void main() {
  group('assisted work: the weight is help (heart-api#563)', () {
    final target = _reps(8, 8);
    List<ExerciseSet> did(int reps, {SetTarget? aim}) {
      return [ExerciseSet(_assistedDip, reps: reps, weight: 20, target: aim ?? target)..isCompleted = true];
    }

    test('a step takes help off under every weight rule', () {
      for (final rule in const [
        AddWeight(step: 2.5),
        RangeThenWeight(step: 2.5),
        EffortThenWeight(step: 2.5),
        Stages(stages: [Stage(sets: 3, reps: 8), Stage(sets: 4, reps: 6)], step: 2.5),
      ]) {
        expect(
          Progression.next(rule: rule, base: 20, sets: did(8)),
          const Grow(17.5),
          reason: '$rule',
        );
      }
    });

    test('it stops at none, and holds there', () {
      const rule = AddWeight(step: 2.5);
      expect(Progression.next(rule: rule, base: 2, sets: did(8)), const Grow(0));
      expect(Progression.next(rule: rule, base: 0, sets: did(8)), const Hold());
    });

    test('a cut gives help back, rounded up, and a step of it where there was none', () {
      const rule = AddWeight(step: 2.5);
      ProgressionStep third(num base) => Progression.next(rule: rule, base: base, sets: did(5), misses: 2);
      expect(third(20), const Cut(22.5), reason: '22 up to 2.5 kg');
      expect(third(25), const Cut(27.5), reason: '27.5 already is one');
      expect(third(0), const Cut(2.5));
      expect(Progression.next(rule: rule, base: 20, sets: did(5)), const Missed(1));
    });

    test('a miss that cuts nothing changes nothing', () {
      const rule = AddWeight(step: 2.5, miss: MissRule(after: 1, cut: 0));
      expect(Progression.next(rule: rule, base: 0, sets: did(5)), const Cut(0));
    });

    test('the last stage starts over with more help', () {
      const rule = Stages(stages: [Stage(sets: 3, reps: 8), Stage(sets: 4, reps: 6)], step: 2.5);
      expect(Progression.next(rule: rule, base: 20, sets: did(5), stage: 1), const ToStage(0, base: 22.5));
    });

    test('an AMRAP table reads the same way: above zero is harder', () {
      const rule = AddWeight(step: 2.5, amrap: [AmrapStep(reps: 0, step: -5), AmrapStep(reps: 10, step: 5)]);
      expect(
        Progression.next(
          rule: rule,
          base: 20,
          sets: did(12, aim: _reps(5)),
        ),
        const Grow(15),
      );
      expect(
        Progression.next(
          rule: rule,
          base: 20,
          sets: did(6, aim: _reps(5)),
        ),
        const Cut(25),
      );
    });

    test('a cut made outside a session goes the way of the category', () {
      num eased(num base, Category category, {GrowthRule rule = const AddWeight(step: 2.5), num step = 2.5}) {
        return Progression.eased(base, rule: rule, share: 0.1, step: step, category: category);
      }

      expect(eased(100, .barbell), 90);
      expect(eased(20, .assistedBodyWeight), 22.5);
      expect(
        eased(5, .assistedBodyWeight, rule: const MoreReps(step: 1), step: 1),
        4,
        reason: 'reps added are no help: fewer is easier',
      );
    });

    test('help kept in pounds comes down to none, not to a sliver of it', () {
      const pound = 0.45359237;
      const rule = AddWeight(step: 5 * pound);
      num base = 55 * pound;
      for (var session = 0; session < 11; session++) {
        base = (Progression.next(rule: rule, base: base, sets: did(8)) as Grow).value;
      }
      expect(base, 0);
      expect(Progression.next(rule: rule, base: 0.0001, sets: did(8)), const Hold());
    });

    test('a test finds no base in help', () {
      expect(Progression.test(did(5)), isNull);
    });
  });

  group('more reps (heart-api#562)', () {
    const rule = MoreReps(step: 1, top: 12);
    ProgressionStep next(List<ExerciseSet> sets, {num? base, GrowthRule rule = rule, bool lighter = false}) {
      return Progression.next(rule: rule, base: base, sets: sets, lighter: lighter);
    }

    test('every set at its own target adds a step, from no base at all', () {
      final made = [_set(10, target: _reps(10, 10)), _set(8, target: _reps(8, 8)), _set(6, target: _reps(6, 6))];
      expect(next(made), const Grow(1));
      expect(next(made, base: 3), const Grow(4));
    });

    test('a range is made at its top', () {
      expect(next([_set(10, target: _reps(8, 12))], base: 1), const Hold());
      expect(next([_set(11, target: _reps(8, 11))], base: 1), const Grow(2));
    });

    test('a miss holds, however many in a row, and a lighter week moves nothing', () {
      final short = [_set(10, target: _reps(10, 10)), _set(7, target: _reps(8, 8))];
      expect(Progression.next(rule: rule, base: 2, sets: short, misses: 5), const Hold());
      expect(next([_set(10, target: _reps(10, 10))], base: 2, lighter: true), const Hold());
    });

    test('it holds once every set aims at the top, and grows while one is below', () {
      expect(next([_set(12, target: _reps(12, 12)), _set(12, target: _reps(12, 12))], base: 4), const Hold());
      expect(next([_set(12, target: _reps(12, 12)), _set(10, target: _reps(10, 10))], base: 4), const Grow(5));
      expect(next([_set(30, target: _reps(30, 30))], base: 4, rule: const MoreReps(step: 2)), const Grow(6));
    });

    test('its base is no weight, so a test finds none for it', () {
      final sets = [_set(5, weight: 20)];
      expect(Progression.test(sets, rule: rule), isNull);
      expect(Progression.test(sets, rule: const AddWeight(step: 2.5)), 20);
      expect(rule.grows, BaseMeasure.reps);
      expect(const Longer(step: 5).grows, BaseMeasure.length);
      expect(const NoGrowth().grows, isNull);
    });

    test('sets that name no reps say nothing to grow from', () {
      expect(next([_set(12)], base: 1), const Hold());
    });

    test('on the wire', () {
      for (final json in [
        {'kind': 'moreReps', 'step': 1},
        {'kind': 'moreReps', 'step': 2, 'top': 20},
      ]) {
        expect(GrowthRule.fromJson(json), isA<MoreReps>());
        expect(GrowthRule.fromJson(json).toMap(), json);
      }
      for (final bad in [
        {'kind': 'moreReps'},
        {'kind': 'moreReps', 'step': 0.5},
        {'kind': 'moreReps', 'step': 1, 'top': 0},
      ]) {
        expect(() => GrowthRule.fromJson(bad), throwsArgumentError, reason: '$bad');
      }
    });
  });

  group('Progression.next', () {
    group('add weight', () {
      const rule = AddWeight(step: 2.5);
      final target = _reps(5, 5);

      test('every set made: the base grows by the step', () {
        expect(
          Progression.next(
            rule: rule,
            base: 100,
            sets: [
              _set(5, target: target),
              _set(5, target: target),
            ],
          ),
          const Grow(102.5),
        );
      });

      test('a set short is a miss; the third in a row cuts 10%, down to the step', () {
        final sets = [_set(5, target: target), _set(3, target: target)];
        expect(Progression.next(rule: rule, base: 100, sets: sets), const Missed(1));
        expect(Progression.next(rule: rule, base: 100, sets: sets, misses: 1), const Missed(2));
        expect(Progression.next(rule: rule, base: 100, sets: sets, misses: 2), const Cut(90));
        expect(
          Progression.next(rule: rule, base: 102.5, sets: sets, misses: 2),
          const Cut(90),
          reason: '92.25 down to 2.5 kg',
        );
      });

      test('warm-ups, unticked and supplemental sets are not judged', () {
        final sets = [
          _set(2, target: target, type: SetType.warmup),
          _set(1, target: target, done: false),
          _set(1, target: SetTarget({TargetMeasure.reps: const TargetRange(min: 5, max: 5)}, supplemental: true)),
          _set(5, target: target),
        ];
        expect(Progression.next(rule: rule, base: 100, sets: sets), const Grow(102.5));
      });

      test('a lighter week, or no base yet, moves nothing', () {
        final sets = [_set(5, target: target)];
        expect(Progression.next(rule: rule, base: 100, sets: sets, lighter: true), const Hold());
        expect(Progression.next(rule: rule, base: null, sets: sets), const Hold());
        expect(Progression.next(rule: rule, base: 100, sets: const []), const Hold());
      });

      test('the AMRAP table: double the step past 10, the rule\'s step below', () {
        const doubling = AddWeight(step: 2.5, amrap: [AmrapStep(reps: 10, step: 5)]);
        final sets = [_set(5, target: target), _set(5, target: target)];
        List<ExerciseSet> last(int reps) => [...sets, _set(reps, target: _reps(5))];
        expect(Progression.next(rule: doubling, base: 100, sets: last(12)), const Grow(105));
        expect(Progression.next(rule: doubling, base: 100, sets: last(7)), const Grow(102.5));
      });

      test('a miss beats the AMRAP table: a short set holds however many the AMRAP made', () {
        const doubling = AddWeight(step: 2.5, amrap: [AmrapStep(reps: 10, step: 5)]);
        final sets = [_set(3, target: target), _set(15, target: _reps(5))];
        expect(Progression.next(rule: doubling, base: 100, sets: sets), const Missed(1));
      });

      test('the highest row met wins, in any order; a step of 0 holds and a negative one cuts', () {
        const table = AddWeight(
          step: 2.5,
          miss: MissRule(when: MissWhen.amrap),
          amrap: [
            AmrapStep(reps: 8, step: 5),
            AmrapStep(reps: 5, step: 0),
            AmrapStep(reps: 12, step: 7.5),
          ],
        );
        List<ExerciseSet> amrap(int reps) => [_set(5, target: target), _set(reps, target: _reps(5))];
        expect(Progression.next(rule: table, base: 100, sets: amrap(13)), const Grow(107.5));
        expect(Progression.next(rule: table, base: 100, sets: amrap(9)), const Grow(105));
        expect(Progression.next(rule: table, base: 100, sets: amrap(5)), const Hold());

        const cutting = AddWeight(step: 2.5, amrap: [AmrapStep(reps: 0, step: -5), AmrapStep(reps: 8, step: 2.5)]);
        expect(Progression.next(rule: cutting, base: 100, sets: amrap(6)), const Cut(95));
        expect(
          Progression.next(rule: cutting, base: 3, sets: amrap(6)),
          const Cut(0),
          reason: 'never below zero',
        );
      });

      test('an AMRAP miss judges the AMRAP set alone, or every set when there is none', () {
        const rule = AddWeight(step: 2.5, miss: MissRule(when: MissWhen.amrap));
        expect(
          Progression.next(
            rule: rule,
            base: 100,
            sets: [
              _set(3, target: target),
              _set(6, target: _reps(5)),
            ],
          ),
          const Grow(102.5),
          reason: 'a short straight set is no miss when the AMRAP made it',
        );
        expect(
          Progression.next(
            rule: rule,
            base: 100,
            sets: [
              _set(5, target: target),
              _set(4, target: _reps(5)),
            ],
          ),
          const Missed(1),
        );
        expect(
          Progression.next(
            rule: rule,
            base: 100,
            sets: [
              _set(5, target: target),
              _set(3, target: target),
            ],
          ),
          const Missed(1),
          reason: 'without an AMRAP set, any set short',
        );
      });

      test('a hold short of its seconds is a miss', () {
        final hold = SetTarget({TargetMeasure.duration: const TargetRange(min: 30)});
        final weightedPlank = ExerciseSet(_bench, weight: 10, duration: 20, target: hold)..isCompleted = true;
        expect(Progression.next(rule: rule, base: 10, sets: [weightedPlank]), const Missed(1));
      });

      test('a set with no target is never short', () {
        expect(Progression.next(rule: rule, base: 100, sets: [_set(1)]), const Grow(102.5));
      });

      test('a cut lands on the step, whatever the step', () {
        const fine = AddWeight(step: 1.25, miss: MissRule(after: 1));
        final short = [_set(3, target: target)];
        expect(
          Progression.next(rule: fine, base: 61.25, sets: short),
          const Cut(55),
          reason: '55.125 down to 1.25',
        );
        const deeper = AddWeight(step: 2.5, miss: MissRule(after: 1, cut: 0.2));
        expect(Progression.next(rule: deeper, base: 100, sets: short), const Cut(80));
        const none = AddWeight(step: 2.5, miss: MissRule(after: 1, cut: 0));
        expect(
          Progression.next(rule: none, base: 100, sets: short),
          const Cut(100),
          reason: 'a cut of 0 holds',
        );
      });

      test('a total-reps miss, as the r/Fitness beginner routine counts it', () {
        const totals = AddWeight(step: 2.5, miss: MissRule(when: MissWhen.totalReps, floor: 15, after: 1));
        final sets = [_set(5, target: target), _set(5, target: target), _set(4, target: _reps(5))];
        expect(Progression.next(rule: totals, base: 100, sets: sets), const Cut(90));
      });

      test('a total-reps miss without a floor is under the targets\' minimums added up', () {
        const totals = AddWeight(step: 2.5, miss: MissRule(when: MissWhen.totalReps));
        expect(
          Progression.next(
            rule: totals,
            base: 100,
            sets: [
              _set(6, target: target),
              _set(4, target: target),
            ],
          ),
          const Grow(102.5),
          reason: '10 of 10',
        );
        expect(
          Progression.next(
            rule: totals,
            base: 100,
            sets: [
              _set(5, target: target),
              _set(4, target: target),
            ],
          ),
          const Missed(1),
        );
      });
    });

    group('range, then weight', () {
      const rule = RangeThenWeight(step: 2.5);
      final range = _reps(8, 12);

      test('every set at the top of its range: the weight goes up', () {
        expect(
          Progression.next(
            rule: rule,
            base: 60,
            sets: [
              _set(12, target: range),
              _set(12, target: range),
            ],
          ),
          const Grow(62.5),
        );
      });

      test('inside the range: hold; below it: a miss', () {
        expect(
          Progression.next(
            rule: rule,
            base: 60,
            sets: [
              _set(12, target: range),
              _set(10, target: range),
            ],
          ),
          const Hold(),
        );
        expect(
          Progression.next(
            rule: rule,
            base: 60,
            sets: [
              _set(12, target: range),
              _set(6, target: range),
            ],
          ),
          const Missed(1),
        );
      });

      test('the top is a range\'s max, a fixed target\'s min, and nothing without one', () {
        expect(
          Progression.next(
            rule: rule,
            base: 60,
            sets: [
              _set(10, target: _reps(10)),
              _set(12, target: range),
            ],
          ),
          const Grow(62.5),
        );
        expect(Progression.next(rule: rule, base: 60, sets: [_set(3)]), const Grow(62.5));
      });

      test('three misses in a row cut, as for adding weight', () {
        final short = [_set(6, target: range)];
        expect(Progression.next(rule: rule, base: 60, sets: short, misses: 2), const Cut(52.5));
      });
    });

    group('effort, then weight (heart-api#495)', () {
      const rule = EffortThenWeight(step: 2.5);
      // 8 to 12 reps, stopping with two in the tank: an RPE of 8
      final target = _reps(8, 12).withRir(2);

      ExerciseSet rated(int reps, double? rpe, [SetTarget? aim]) => _set(reps, target: aim ?? target)..rpe = rpe;

      test('every set at the top, at or under the effort asked: the weight goes up', () {
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 7), rated(12, 8)]), const Grow(62.5));
      });

      test('a set rated harder than asked holds the weight', () {
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 8), rated(12, 9)]), const Hold());
        expect(
          Progression.next(rule: rule, base: 60, sets: [rated(12, 8.5)]),
          const Hold(),
          reason: 'one and a half in reserve where two were asked',
        );
      });

      test('a set that asks for an effort and was not rated holds: a rating is never guessed', () {
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 8), rated(12, null)]), const Hold());
      });

      test('a set that asks for no effort is judged on its reps alone', () {
        final plain = _reps(8, 12);
        expect(
          Progression.next(rule: rule, base: 60, sets: [rated(12, 8), rated(12, null, plain)]),
          const Grow(62.5),
        );
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 10, plain)]), const Grow(62.5));
      });

      test('none in reserve is met by any rating, and by none short of one', () {
        final all = _reps(5, 5).withRir(0);
        expect(Progression.next(rule: rule, base: 60, sets: [rated(5, 10, all)]), const Grow(62.5));
        expect(Progression.next(rule: rule, base: 60, sets: [rated(5, null, all)]), const Hold());
      });

      test('no rating says more than nine in reserve, so asking for more asks for nine', () {
        final easy = _reps(5, 5).withRir(10);
        expect(Progression.next(rule: rule, base: 60, sets: [rated(5, 1, easy)]), const Grow(62.5));
        expect(Progression.next(rule: rule, base: 60, sets: [rated(5, 1.5, easy)]), const Hold());
      });

      test('a session logged without its plan is asked the rule\'s effort for the week', () {
        const byWeek = EffortThenWeight(step: 2.5, rir: [3, 1]);
        final plain = _reps(8, 12);
        ExerciseSet bare(double? rpe, {SetType type = SetType.normal}) =>
            _set(12, target: plain, type: type)..rpe = rpe;

        expect(
          Progression.next(rule: byWeek, base: 60, sets: [bare(null)]),
          const Hold(),
          reason: 'asked, not rated',
        );
        expect(
          Progression.next(rule: byWeek, base: 60, sets: [bare(8)]),
          const Hold(),
          reason: 'week 1 asks three',
        );
        expect(Progression.next(rule: byWeek, base: 60, sets: [bare(8)], week: 2), const Grow(62.5));
        expect(
          Progression.next(rule: byWeek, base: 60, sets: [rated(12, 8), bare(null)], week: 2),
          const Hold(),
          reason: 'the set\'s own target, two, is met; the bare one is asked the week\'s and was not rated',
        );
        expect(
          Progression.next(
            rule: byWeek,
            base: 60,
            sets: [
              bare(7),
              bare(10, type: SetType.failure),
            ],
          ),
          const Grow(62.5),
          reason: 'a failure set names its own effort, and the plan lays none on it',
        );
      });

      test('inside the range: hold, however easy; below it: a miss, and the third cuts', () {
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 7), rated(10, 7)]), const Hold());
        final short = [rated(12, 8), rated(6, 10)];
        expect(Progression.next(rule: rule, base: 60, sets: short), const Missed(1));
        expect(Progression.next(rule: rule, base: 60, sets: short, misses: 2), const Cut(52.5));
        expect(Progression.streak(rule, [short, short]), 2);
      });

      test('a session harder than asked that made its reps is no miss', () {
        expect(
          Progression.streak(rule, [
            [rated(6, 10)],
            [rated(12, 10)],
          ]),
          0,
        );
      });

      test('a lighter week moves nothing', () {
        expect(Progression.next(rule: rule, base: 60, sets: [rated(12, 6)], lighter: true), const Hold());
      });

      test('the effort by week repeats, and round-trips', () {
        final json = {
          'kind': 'effortThenWeight',
          'step': 2.5,
          'rir': [3, 2, 1, 0.5, 4],
          'tempo': '3-1-1',
        };
        final byWeek = GrowthRule.fromJson(json) as EffortThenWeight;
        expect([for (var week = 1; week <= 6; week++) byWeek.reserveOf(week)], [3, 2, 1, 0.5, 4, 3]);
        expect(byWeek.reserveOf(4, lighter: true), 4, reason: 'a lighter week asks for the easiest it names');
        expect(rule.reserveOf(4, lighter: true), isNull);
        expect(byWeek.extra, {'tempo': '3-1-1'});
        expect(byWeek.toMap(), json);
        expect(rule.reserveOf(3), isNull);
        expect(rule.toMap(), {'kind': 'effortThenWeight', 'step': 2.5});
        expect(rule.miss.after, 3);
      });

      test('a bad effort by week is refused', () {
        for (final rir in [
          <num>[],
          [3, -1],
          [11],
          [9.5],
          [2.25],
          ['two'],
          2,
          List.filled(EffortThenWeight.maxWeeks + 1, 2),
        ]) {
          expect(
            () => GrowthRule.fromJson({'kind': 'effortThenWeight', 'step': 2.5, 'rir': rir}),
            throwsArgumentError,
            reason: '$rir',
          );
        }
        expect(() => GrowthRule.fromJson(const {'kind': 'effortThenWeight'}), throwsArgumentError);
      });
    });

    group('share of a max', () {
      final rule = GrowthRule.fromJson(const {
        'kind': 'shareOfMax',
        'step': 5,
        'waves': [
          [
            {'share': 0.65, 'reps': 5},
            {'share': 0.85, 'reps': 5, 'amrap': true},
          ],
          [
            {'share': 0.4, 'reps': 5},
          ],
        ],
      });
      List<ExerciseSet> session(int amrap) => [_set(5, target: _reps(5, 5)), _set(amrap, target: _reps(5))];

      test('the max moves only at the end of a wave', () {
        expect(Progression.next(rule: rule, base: 100, sets: session(7), week: 1), const Hold());
        expect(Progression.next(rule: rule, base: 100, sets: session(7), week: 2), const Grow(105));
        expect(Progression.next(rule: rule, base: 100, sets: session(7), week: 2, closesCycle: false), const Hold());
      });

      test('a supplemental set never decides: not as the AMRAP, not as a miss', () {
        final supplemental = SetTarget({TargetMeasure.reps: const TargetRange(min: 5)}, supplemental: true);
        final sets = [...session(7), _set(1, target: supplemental)];
        expect(Progression.next(rule: rule, base: 100, sets: sets, week: 2), const Grow(105));
      });

      test('a miss counts in any week; the max moves only at a wave\'s end', () {
        expect(Progression.next(rule: rule, base: 100, sets: session(3), week: 2), const Missed(1));
        expect(Progression.next(rule: rule, base: 100, sets: session(7), week: 3), const Hold());
        expect(Progression.next(rule: rule, base: 100, sets: session(7), week: 4), const Grow(105));
      });

      test('an AMRAP short is a miss; two in a row cut the max 10%', () {
        expect(Progression.next(rule: rule, base: 100, sets: session(3), week: 1), const Missed(1));
        expect(Progression.next(rule: rule, base: 100, sets: session(3), week: 1, misses: 1), const Cut(90));
      });
    });

    test('longer: a cycle with every hold at the base adds the step', () {
      const rule = Longer(step: 5);
      final hold = ExerciseSet(_plank, duration: 30)..isCompleted = true;
      expect(Progression.next(rule: rule, base: 30, sets: [hold]), const Grow(35));
      expect(Progression.next(rule: rule, base: 30, sets: [hold], closesCycle: false), const Hold());
      expect(Progression.next(rule: rule, base: 40, sets: [hold]), const Hold());
    });

    test('longer: a run grows by the measure its target names, not by its time', () {
      const rule = Longer(step: 1);
      final run = Exercise.fromJson({
        'id': '018f2c9a-0000-7000-8000-000000000003',
        'name': 'Running',
        'category': 'Cardio',
        'target': 'Cardio',
      });
      final km = SetTarget({TargetMeasure.distance: const TargetRange(min: 5)});
      final short = ExerciseSet(run, duration: 1500, distance: 3, target: km)..isCompleted = true;
      final far = ExerciseSet(run, distance: 5, target: km)..isCompleted = true;
      expect(Progression.next(rule: rule, base: 5, sets: [short]), const Hold());
      expect(Progression.next(rule: rule, base: 5, sets: [far]), const Grow(6));
    });

    test('as written: nothing moves', () {
      expect(Progression.next(rule: const NoGrowth(), base: 100, sets: [_set(5)]), const Hold());
    });
  });

  group('Progression.streak', () {
    test('misses in a row at the end, a made session resetting it', () {
      const rule = AddWeight(step: 2.5);
      final target = _reps(5, 5);
      final made = [_set(5, target: target)];
      final missed = [_set(3, target: target)];
      expect(Progression.streak(rule, [missed, made, missed, missed]), 2);
      expect(Progression.streak(rule, [missed, made]), 0);
      expect(Progression.streak(const NoGrowth(), [missed]), 0);
    });

    test('a session with no working sets breaks nothing', () {
      const rule = AddWeight(step: 2.5);
      final target = _reps(5, 5);
      final missed = [_set(3, target: target)];
      final empty = [_set(5, target: target, type: SetType.warmup)];
      expect(Progression.streak(rule, [missed, empty, missed]), 2);
      expect(Progression.streak(rule, const []), 0);
    });

    test('it counts as the rule counts a miss', () {
      const totals = AddWeight(step: 2.5, miss: MissRule(when: MissWhen.totalReps, floor: 15));
      final target = _reps(5, 5);
      final fourteen = [_set(5, target: target), _set(5, target: target), _set(4, target: target)];
      final fifteen = [_set(5, target: target), _set(5, target: target), _set(5, target: target)];
      expect(Progression.streak(totals, [fourteen, fourteen]), 2);
      expect(Progression.streak(totals, [fourteen, fifteen]), 0);
    });

    test('a lighter week neither misses nor breaks a streak', () {
      const rule = AddWeight(step: 2.5);
      final target = _reps(5, 5);
      final made = [_set(5, target: target)];
      final missed = [_set(3, target: target)];
      expect(Progression.streak(rule, [made, missed], lighter: [false, true]), 0);
      expect(Progression.streak(rule, [missed, made, missed], lighter: [false, true]), 2);
    });
  });

  group('Progression.test', () {
    test('a share of the best estimated max, from sets of 10 or fewer, down to the step', () {
      final sets = [
        _set(5, weight: 100),
        _set(12, weight: 90),
        _set(3, weight: 105),
      ];
      // Brzycki: 100 × 5 → 112.5; 105 × 3 → 111.1; the 12-rep set doesn't count
      expect(Progression.test(sets), 100);
      expect(Progression.test([_set(12, weight: 90)]), isNull);
    });

    test('a single is its own max; share and step are the caller\'s', () {
      expect(Progression.test([_set(1, weight: 100)], share: 1), 100);
      expect(Progression.test([_set(1, weight: 100)]), 90);
      expect(Progression.test([_set(5, weight: 100)], share: 0.85, step: 5), 95, reason: '95.6 down to 5');
    });

    test('only working sets with a weight and reps count', () {
      expect(Progression.test([_set(5, weight: 0)]), isNull);
      expect(Progression.test([_set(0, weight: 100)]), isNull);
      expect(Progression.test([_set(5, weight: 200, type: SetType.warmup), _set(5, weight: 200, done: false)]), isNull);
    });
  });

  group('rules', () {
    test('miss and amrap round-trip; a field this build doesn\'t know is kept', () {
      final json = {
        'kind': 'rangeThenWeight',
        'step': 2.5,
        'miss': {'when': 'anySet', 'after': 3, 'cut': 0.1},
        'amrap': [
          {'reps': 10, 'step': 5},
        ],
        'tempo': '3-1-1',
      };
      final rule = GrowthRule.fromJson(json);
      expect(rule.miss?.after, 3);
      expect(rule.extra, {'tempo': '3-1-1'});
      expect(rule.toMap(), json);
    });

    test('defaults: a miss is any set short, three in a row, cut 10%; no AMRAP table', () {
      final rule = GrowthRule.fromJson(const {'kind': 'addWeight', 'step': 2.5});
      expect(rule.miss?.when, MissWhen.anySet);
      expect(rule.miss?.after, 3);
      expect(rule.miss?.cut, 0.1);
      expect(rule.amrap, isEmpty);
      expect(rule.toMap(), {'kind': 'addWeight', 'step': 2.5});
      expect(const NoGrowth().miss, isNull);
    });

    test('every kind keeps a field this build doesn\'t know', () {
      for (final json in <Map<String, dynamic>>[
        {'kind': 'none', 'note': 'x'},
        {'kind': 'addWeight', 'step': 2.5, 'note': 'x'},
        {'kind': 'effortThenWeight', 'step': 2.5, 'note': 'x'},
        {'kind': 'longer', 'step': 5, 'note': 'x'},
        {
          'kind': 'shareOfMax',
          'step': 5,
          'waves': [
            [
              {'share': 0.85, 'reps': 5, 'amrap': true},
            ],
          ],
          'note': 'x',
        },
      ]) {
        // share of a max writes its defaults out, so compare what was sent
        expect(GrowthRule.fromJson(json).toMap(), containsPair('note', 'x'), reason: '${json['kind']}');
        expect(GrowthRule.fromJson(json).extra, {'note': 'x'}, reason: '${json['kind']}');
      }
    });

    test('share of a max reads its old fields as its miss rule', () {
      final rule = GrowthRule.fromJson(const {
        'kind': 'shareOfMax',
        'step': 5,
        'misses': 2,
        'missCut': 0.1,
        'waves': [
          [
            {'share': 0.85, 'reps': 5, 'amrap': true},
          ],
        ],
      });
      expect(rule.miss?.when, MissWhen.amrap);
      expect(rule.miss?.after, 2);
    });

    test('a bad miss or amrap table is refused', () {
      for (final json in [
        {
          'kind': 'addWeight',
          'step': 2.5,
          'miss': {'when': 'sometimes'},
        },
        {
          'kind': 'addWeight',
          'step': 2.5,
          'miss': {'cut': 1},
        },
        {'kind': 'addWeight', 'step': 2.5, 'amrap': 'double'},
      ]) {
        expect(() => GrowthRule.fromJson(json), throwsArgumentError, reason: '$json');
      }
    });
  });

  group('ladders (heart-api#231)', () {
    Exercise bodyweight(String id) =>
        Exercise.fromJson({'id': id, 'name': id, 'category': 'Reps Only', 'target': 'Chest'});
    final incline = bodyweight('018f2c9a-0000-7000-8000-0000000000a1');
    final knees = bodyweight('018f2c9a-0000-7000-8000-0000000000a2');
    final floor = bodyweight('018f2c9a-0000-7000-8000-0000000000a3');
    final rule = Ladder(rungs: [incline.id, knees.id, floor.id], top: 12, bottom: 8);
    ExerciseSet rep(Exercise on, int reps) => ExerciseSet(on, reps: reps)..isCompleted = true;

    test('every set at the top moves to the next rung', () {
      // a bodyweight ladder keeps no base
      expect(Progression.next(rule: rule, base: null, sets: [rep(incline, 12), rep(incline, 12)]), Advance(knees.id));
      expect(Progression.next(rule: rule, base: null, sets: [rep(incline, 12), rep(incline, 10)]), const Hold());
    });

    test('the last rung grows by reps alone; off the ladder nothing moves', () {
      expect(Progression.next(rule: rule, base: null, sets: [rep(floor, 15)]), const Hold());
      expect(
        Progression.next(rule: rule, base: null, sets: [rep(bodyweight('018f2c9a-0000-7000-8000-0000000000a9'), 15)]),
        const Hold(),
      );
    });

    test('a ladder round-trips and is checked', () {
      final json = {
        'kind': 'ladder',
        'rungs': [incline.id, knees.id],
        'top': 12,
        'bottom': 8,
      };
      expect(GrowthRule.fromJson(json).toMap(), json);
      for (final bad in [
        {
          ...json,
          'rungs': [incline.id],
        },
        {
          ...json,
          'rungs': [incline.id, incline.id],
        },
        {...json, 'bottom': 12},
        {...json, 'top': 1},
      ]) {
        expect(() => GrowthRule.fromJson(bad), throwsArgumentError, reason: '$bad');
      }
    });

    test('an advance action round-trips its exercises and cause', () {
      final json = {
        'kind': 'advance',
        'from': incline.id,
        'to': knees.id,
        'workoutId': 'w1',
        'at': '2026-10-15T08:00:00.000Z',
      };
      expect(ProgramAction.fromJson(json).toMap(), json);
    });
  });
}
