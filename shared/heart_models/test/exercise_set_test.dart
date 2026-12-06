import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'mocks.mocks.dart';

void main() {
  group('ExerciseSet.clearMeasurements', () {
    final start = DateTime.utc(2026, 10, 18, 9);

    MockExercise exerciseOf(Category category) {
      final exercise = MockExercise();
      when(exercise.category).thenReturn(category);
      return exercise;
    }

    test('unsets one measurement and keeps the others', () {
      final set = ExerciseSet(
        exerciseOf(.barbell),
        id: 's-1',
        start: start,
        weight: 60.0,
        reps: 5,
      )..clearMeasurements({.weight});

      expect(set.weight, isNull);
      expect(set.reps, 5);
    });

    test('writes as a set that never had the value', () {
      final barbell = exerciseOf(.barbell);
      final cleared = ExerciseSet(
        barbell,
        id: 's-1',
        start: start,
        weight: 60.0,
        reps: 5,
      )..clearMeasurements({.weight});
      final never = ExerciseSet(barbell, id: 's-1', start: start, reps: 5);

      expect(cleared.toMap(), never.toMap());
      expect(cleared.toMap(), isNot(contains('weight')));
      expect(cleared.toRow(), never.toRow());
    });

    test('its row carries the cleared column, so an update from it clears the stored value', () {
      final set = ExerciseSet(
        exerciseOf(.barbell),
        start: start,
        weight: 60.0,
        reps: 5,
      )..clearMeasurements({.weight});

      expect(set.toRow(), containsPair('weight', null));
      expect(set.toRow(), containsPair('reps', 5));
    });

    test('clears several at once, and a later set fills them again', () {
      final set = ExerciseSet(
        exerciseOf(.cardio),
        start: start,
        duration: 600,
        distance: 2.0,
      )..clearMeasurements({.duration, .distance});

      expect(set.duration, isNull);
      expect(set.distance, isNull);

      set.setMeasurements(distance: 3.0);
      expect(set.distance, 3.0);
      expect(set.duration, isNull);
    });

    test(
      'a field outside the category stays unset, and nothing else moves',
      () {
        final set = ExerciseSet(exerciseOf(.repsOnly), start: start, reps: 12)..clearMeasurements({.weight, .distance});

        expect(set.reps, 12);
        expect(set.weight, isNull);
        expect(set.distance, isNull);
      },
    );

    test('an empty set of fields leaves the set alone', () {
      final set = ExerciseSet(
        exerciseOf(.dumbbell),
        start: start,
        weight: 20.0,
        reps: 8,
      )..clearMeasurements({});

      expect(set.weight, 20.0);
      expect(set.reps, 8);
    });
  });

  group('what a set adds to volume (heart-api#445)', () {
    Exercise counted(
      Category category, {
      int implements = 1,
      bool oneSided = false,
    }) {
      return Exercise.fromJson({
        'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6',
        'name': 'Split squat',
        'category': category.value,
        'target': 'Legs',
        'implements': implements,
        'oneSided': oneSided,
      });
    }

    test('one implement, both sides at once: weight times reps', () {
      final set = ExerciseSet(counted(.barbell), weight: 100.0, reps: 5);
      expect(set.multiplier, 1);
      expect(set.volume, 500);
    });

    test('two implements count the weight twice', () {
      final set = ExerciseSet(
        counted(.dumbbell, implements: 2),
        weight: 20.0,
        reps: 10,
      );
      expect(set.multiplier, 2);
      expect(set.volume, 400);
      expect(set.weight, 20.0, reason: 'the weight stays what was logged');
    });

    test('a one-sided exercise counts once per side done', () {
      final exercise = counted(.dumbbell, oneSided: true);
      expect(ExerciseSet(exercise, weight: 20.0, reps: 10).volume, 400);
      expect(
        ExerciseSet(exercise, weight: 20.0, reps: 10, sides: .left).volume,
        200,
      );
      expect(
        ExerciseSet(exercise, weight: 20.0, reps: 10, sides: .right).volume,
        200,
      );
    });

    test('two implements on a one-sided exercise count both', () {
      final exercise = counted(.dumbbell, implements: 2, oneSided: true);
      expect(ExerciseSet(exercise, weight: 20.0, reps: 10).multiplier, 4);
      expect(
        ExerciseSet(exercise, weight: 20.0, reps: 10, sides: .left).multiplier,
        2,
      );
    });

    test('sides on an exercise that is not one-sided change nothing', () {
      final set = ExerciseSet(
        counted(.barbell),
        weight: 100.0,
        reps: 5,
        sides: .left,
      );
      expect(set.multiplier, 1);
      expect(set.volume, 500);
    });

    test('nothing for a set with no load to count', () {
      expect(
        ExerciseSet(counted(.assistedBodyWeight), weight: 30.0, reps: 5).volume,
        isNull,
      );
      expect(ExerciseSet(counted(.repsOnly), reps: 12).volume, isNull);
      expect(ExerciseSet(counted(.barbell), reps: 5).volume, isNull);
      expect(
        ExerciseSet(
          counted(.weightedDistance),
          weight: 30.0,
          distance: 40.0,
        ).volume,
        isNull,
      );
    });
  });

  group('ExerciseSet.setMeasurements', () {
    test('a null still keeps the value', () {
      final exercise = MockExercise();
      when(exercise.category).thenReturn(Category.machine);
      final set = ExerciseSet(exercise, weight: 40.0, reps: 10)..setMeasurements(reps: 12);

      expect(set.weight, 40.0);
      expect(set.reps, 12);
    });
  });
}
