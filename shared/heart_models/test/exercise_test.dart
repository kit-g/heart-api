import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

void main() {
  group('Category.isTimed', () {
    test(
      'a stopwatch can fill Duration, Cardio and Weighted Duration sets',
      () {
        final timed = Category.values.where((each) => each.isTimed);
        expect(
          timed,
          unorderedEquals([
            Category.duration,
            Category.cardio,
            Category.weightedDuration,
          ]),
        );
      },
    );
  });

  group('Category.distanceScale', () {
    test('a carry reads in metres or yards, everything else in kilometres or miles', () {
      expect(Category.weightedDistance.distanceScale, DistanceScale.short);
      for (final each in Category.values.where(
        (each) => each != Category.weightedDistance,
      )) {
        expect(each.distanceScale, DistanceScale.long, reason: each.value);
      }
    });
  });

  group('Movement.distanceTo', () {
    Movement movement({
      String axialLoad = 'none',
      String impact = 'none',
      String skill = 'low',
      String stability = 'free',
      bool unilateral = false,
    }) {
      return Movement.fromJson({
        'groups': ['squat_bilateral'],
        'axialLoad': axialLoad,
        'impact': impact,
        'skill': skill,
        'stability': stability,
        'unilateral': unilateral,
      });
    }

    test('identical movements are zero apart', () {
      expect(movement().distanceTo(movement()), 0);
    });

    test('ordinal attributes contribute the gap between them', () {
      expect(movement().distanceTo(movement(axialLoad: 'high')), 3);
      expect(
        movement(axialLoad: 'low').distanceTo(movement(axialLoad: 'moderate')),
        1,
      );
      expect(movement().distanceTo(movement(impact: 'high')), 2);
      expect(movement().distanceTo(movement(skill: 'high')), 2);
    });

    test('unordered attributes contribute a flat mismatch', () {
      expect(movement().distanceTo(movement(stability: 'machine')), 1);
      expect(
        movement(stability: 'supported').distanceTo(movement(stability: 'machine')),
        1,
      );
      expect(movement().distanceTo(movement(unilateral: true)), 1);
    });

    test('is symmetric and additive across dimensions', () {
      final a = movement(axialLoad: 'high', skill: 'moderate');
      final b = movement(impact: 'low', stability: 'machine', unilateral: true);
      // axial 3 + impact 1 + skill 1 + stability 1 + unilateral 1
      expect(a.distanceTo(b), 7);
      expect(b.distanceTo(a), 7);
    });

    test(
      'ranks a machine squat closer to a barbell squat than a pistol squat is',
      () {
        final barbell = movement(axialLoad: 'high', skill: 'moderate');
        final machine = movement(
          axialLoad: 'moderate',
          skill: 'low',
          stability: 'machine',
        );
        final pistol = movement(
          axialLoad: 'low',
          skill: 'high',
          impact: 'low',
          unilateral: true,
        );
        expect(
          barbell.distanceTo(machine),
          lessThan(barbell.distanceTo(pistol)),
        );
      },
    );
  });

  group('MovementFilter', () {
    final press = Movement.fromJson({
      'groups': ['horizontal_press', 'push'],
      'skill': 'moderate',
      'stability': 'free',
    });

    test('PatternFilter matches any of the exercise\'s patterns', () {
      expect(const PatternFilter('horizontal_press').matches(press), isTrue);
      expect(const PatternFilter('push').matches(press), isTrue);
      expect(const PatternFilter('squat_bilateral').matches(press), isFalse);
      expect(const PatternFilter('push').dimension, 'pattern');
      expect(const PatternFilter('push').value, 'push');
    });

    test('SkillCeiling is a ceiling, not a match', () {
      expect(const SkillCeiling(SkillLevel.low).matches(press), isFalse);
      expect(const SkillCeiling(SkillLevel.moderate).matches(press), isTrue);
      expect(const SkillCeiling(SkillLevel.high).matches(press), isTrue);
      expect(const SkillCeiling(SkillLevel.high).dimension, 'skill');
      expect(const SkillCeiling(SkillLevel.high).value, 'high');
    });

    test('StabilityFilter is set membership', () {
      expect(const StabilityFilter(Stability.free).matches(press), isTrue);
      expect(const StabilityFilter(Stability.machine).matches(press), isFalse);
      expect(const StabilityFilter(Stability.machine).dimension, 'stability');
      expect(const StabilityFilter(Stability.machine).value, 'machine');
    });

    test('equality is by what the filter says', () {
      expect(const PatternFilter('push'), const PatternFilter('push'));
      expect(
        const PatternFilter('push').hashCode,
        const PatternFilter('push').hashCode,
      );
      expect(const PatternFilter('push'), isNot(const PatternFilter('pull')));
      expect(
        const SkillCeiling(SkillLevel.low),
        const SkillCeiling(SkillLevel.low),
      );
      expect(
        const StabilityFilter(Stability.free),
        const StabilityFilter(Stability.free),
      );
      expect(
        const StabilityFilter(Stability.free),
        isNot(const StabilityFilter(Stability.machine)),
      );
    });
  });

  group('Exercise.matchesMovement', () {
    final bench = Exercise(
      name: 'Bench Press',
      category: Category.barbell,
      target: Target.chest,
      movement: Movement.fromJson({
        'groups': ['horizontal_press'],
        'skill': 'moderate',
        'stability': 'free',
      }),
    );
    final machinePress = Exercise(
      name: 'Chest Press',
      category: Category.machine,
      target: Target.chest,
      movement: Movement.fromJson({
        'groups': ['horizontal_press'],
        'skill': 'low',
        'stability': 'machine',
      }),
    );
    final custom = Exercise(
      name: 'My thing',
      category: Category.barbell,
      target: Target.chest,
    );

    test('no movement filters => always true, including for an unannotated exercise', () {
      expect(bench.matchesMovement([]), isTrue);
      expect(bench.matchesMovement([Category.barbell, Target.chest]), isTrue);
      expect(custom.matchesMovement([Category.barbell]), isTrue);
    });

    test('an unannotated exercise never matches an active movement filter', () {
      // Movement.empty reads as skill: low — a ceiling it would otherwise pass
      expect(
        custom.matchesMovement([const SkillCeiling(SkillLevel.high)]),
        isFalse,
      );
      expect(
        custom.matchesMovement([const StabilityFilter(Stability.free)]),
        isFalse,
      );
    });

    test('filters in one dimension are OR-ed', () {
      expect(
        bench.matchesMovement([
          const PatternFilter('horizontal_press'),
          const PatternFilter('squat_bilateral'),
        ]),
        isTrue,
      );
      expect(
        bench.matchesMovement([
          const StabilityFilter(Stability.machine),
          const StabilityFilter(Stability.free),
        ]),
        isTrue,
      );
    });

    test('dimensions are AND-ed', () {
      const pressOnMachine = [
        PatternFilter('horizontal_press'),
        StabilityFilter(Stability.machine),
      ];
      expect(machinePress.matchesMovement(pressOnMachine), isTrue);
      expect(bench.matchesMovement(pressOnMachine), isFalse);
      expect(
        bench.matchesMovement([
          const PatternFilter('horizontal_press'),
          const SkillCeiling(SkillLevel.low),
        ]),
        isFalse,
      );
    });

    test(
      'fits applies the movement dimensions alongside category and target',
      () {
        expect(
          bench.fits([
            Category.barbell,
            const PatternFilter('horizontal_press'),
          ]),
          isTrue,
        );
        expect(
          bench.fits([
            Category.barbell,
            const StabilityFilter(Stability.machine),
          ]),
          isFalse,
        );
        expect(
          bench.fits([
            Category.machine,
            const PatternFilter('horizontal_press'),
          ]),
          isFalse,
        );
        expect(custom.fits([Category.barbell]), isTrue);
        expect(
          custom.fits([
            Category.barbell,
            const PatternFilter('horizontal_press'),
          ]),
          isFalse,
        );
      },
    );
  });

  group('Iterable<Exercise>.byId', () {
    test('keys every exercise by its id', () {
      final a = Exercise(
        name: 'A',
        category: Category.barbell,
        target: Target.chest,
      );
      final b = Exercise(
        name: 'B',
        category: Category.cardio,
        target: Target.cardio,
      );
      final map = [a, b].byId;
      expect(map, hasLength(2));
      expect(map[a.id], same(a));
      expect(map[b.id], same(b));
      expect(<Exercise>[].byId, isEmpty);
    });
  });

  group('Category', () {
    test('value and toString return label', () {
      for (final c in Category.values) {
        expect(c.value, isNotEmpty);
        expect(c.toString(), c.value);
      }
    });

    test('fromString parses all valid values', () {
      for (final c in Category.values) {
        expect(
          Category.fromString(c.value),
          c,
          reason: 'Failed for ${c.value}',
        );
      }
    });

    test('fromString throws on invalid', () {
      expect(() => Category.fromString('Nope'), throwsArgumentError);
    });

    test('canSwitchTo only true within weight categories', () {
      final weight = {
        Category.weightedBodyWeight,
        Category.machine,
        Category.dumbbell,
        Category.barbell,
      };
      final nonWeight = {
        Category.assistedBodyWeight,
        Category.repsOnly,
        Category.cardio,
        Category.duration,
        Category.weightedDistance,
        Category.weightedDuration,
      };

      // weight <-> weight: true
      for (final a in weight) {
        for (final b in weight) {
          expect(
            a.canSwitchTo(b),
            isTrue,
            reason: '$a -> $b should be switchable',
          );
        }
      }

      // weight -> nonWeight: false
      for (final a in weight) {
        for (final b in nonWeight) {
          expect(
            a.canSwitchTo(b),
            isFalse,
            reason: '$a -> $b should NOT be switchable',
          );
        }
      }

      // nonWeight -> weight: false
      for (final a in nonWeight) {
        for (final b in weight) {
          expect(
            a.canSwitchTo(b),
            isFalse,
            reason: '$a -> $b should NOT be switchable',
          );
        }
      }

      // nonWeight <-> nonWeight: false
      for (final a in nonWeight) {
        for (final b in nonWeight) {
          expect(
            a.canSwitchTo(b),
            isFalse,
            reason: '$a -> $b should NOT be switchable',
          );
        }
      }
    });
  });

  group('Target', () {
    test('value and toString return label', () {
      for (final t in Target.values) {
        expect(t.value, isNotEmpty);
        expect(t.toString(), t.value);
      }
    });

    test('fromString parses all valid values', () {
      for (final t in Target.values) {
        expect(Target.fromString(t.value), t, reason: 'Failed for ${t.value}');
      }
    });

    test('fromString throws on invalid', () {
      expect(() => Target.fromString('Nope'), throwsArgumentError);
    });

    test('icon is defined for all values', () {
      for (final t in Target.values) {
        expect(t.icon, isNotEmpty, reason: 'Missing icon for $t');
      }
    });
  });

  group('AxialLoad.fromString', () {
    for (final v in AxialLoad.values) {
      test('parses ${v.value} and round-trips through toString', () {
        expect(AxialLoad.fromString(v.value), v);
        expect(v.toString(), v.value);
      });
    }

    for (final raw in ['Nope', '', 'High', 'crushing']) {
      test('throws on $raw', () {
        expect(() => AxialLoad.fromString(raw), throwsA(isA<ArgumentError>()));
      });
    }
  });

  group('AxialLoad ordering', () {
    test('is declared ascending, which is what makes atMost meaningful', () {
      expect(AxialLoad.values, <AxialLoad>[.none, .low, .moderate, .high]);
    });

    // the "protect my back" filter: nothing heavier than moderate
    for (final (load, expected) in <(AxialLoad, bool)>[
      (.none, true),
      (.low, true),
      (.moderate, true),
      (.high, false),
    ]) {
      test('${load.value}.atMost(moderate) -> $expected', () {
        expect(load.atMost(AxialLoad.moderate), expected);
      });
    }
  });

  group('Stability.fromString', () {
    for (final v in Stability.values) {
      test('parses ${v.value} and round-trips through toString', () {
        expect(Stability.fromString(v.value), v);
        expect(v.toString(), v.value);
      });
    }

    for (final raw in ['Nope', '', 'Machine']) {
      test('throws on $raw', () {
        expect(() => Stability.fromString(raw), throwsA(isA<ArgumentError>()));
      });
    }
  });

  group('Impact.fromString', () {
    for (final v in Impact.values) {
      test('parses ${v.value} and round-trips through toString', () {
        expect(Impact.fromString(v.value), v);
        expect(v.toString(), v.value);
      });
    }

    for (final raw in ['Nope', '', 'moderate']) {
      test('throws on $raw', () {
        expect(() => Impact.fromString(raw), throwsA(isA<ArgumentError>()));
      });
    }
  });

  group('SkillLevel.fromString', () {
    for (final v in SkillLevel.values) {
      test('parses ${v.value} and round-trips through toString', () {
        expect(SkillLevel.fromString(v.value), v);
        expect(v.toString(), v.value);
      });
    }

    for (final raw in ['Nope', '', 'expert']) {
      test('throws on $raw', () {
        expect(() => SkillLevel.fromString(raw), throwsA(isA<ArgumentError>()));
      });
    }
  });

  group('Movement', () {
    // Storage and wire are the same shape: scripts/library_locales.py writes
    // exercises.movement camelCased, so read paths ship the blob verbatim.
    const json = {
      'groups': ['squat_bilateral'],
      'axialLoad': 'moderate',
      'stability': 'machine',
      'unilateral': false,
      'impact': 'none',
      'skill': 'low',
    };

    test('fromJson parses every field', () {
      final m = Movement.fromJson(json);
      expect(m.groups, ['squat_bilateral']);
      expect(m.axialLoad, AxialLoad.moderate);
      expect(m.stability, Stability.machine);
      expect(m.unilateral, isFalse);
      expect(m.impact, Impact.none);
      expect(m.skill, SkillLevel.low);
      expect(m.isEmpty, isFalse);
    });

    test('toMap emits camelCase and round-trips', () {
      expect(Movement.fromJson(json).toMap(), json);
      expect(Movement.fromJson(Movement.fromJson(json).toMap()).toMap(), json);
    });

    test('the sync script blob parses as-is', () {
      // Pins the contract with Movement.to_dict() in scripts/library_locales.py.
      // A key mismatch there does not fail loudly — it reads as the default.
      final m = Movement.fromJson({
        'groups': ['squat_bilateral'],
        'axialLoad': 'high',
        'stability': 'free',
        'unilateral': false,
        'impact': 'none',
        'skill': 'moderate',
      });
      expect(m.axialLoad, AxialLoad.high);
      expect(m.skill, SkillLevel.moderate);
    });

    test('a snake_cased key is not read', () {
      // The library used to store snake_case. Nothing should still emit it, and
      // quietly accepting it would hide a sync script that regressed.
      expect(
        Movement.fromJson({'axial_load': 'high'}).axialLoad,
        AxialLoad.none,
      );
    });

    for (final (raw, expected) in <(Object, bool)>[
      (true, true),
      (false, false),
      (1, true), // sqlite, if the blob is ever flattened
      (0, false),
    ]) {
      test('unilateral accepts $raw -> $expected', () {
        expect(Movement.fromJson({'unilateral': raw}).unilateral, expected);
      });
    }

    test('falls back to the schema defaults for absent keys', () {
      final m = Movement.fromJson({
        'groups': ['mobility'],
      });
      expect(m.axialLoad, AxialLoad.none);
      expect(m.stability, Stability.free);
      expect(m.unilateral, isFalse);
      expect(m.impact, Impact.none);
      expect(m.skill, SkillLevel.low);
    });

    // Reading a word this build doesn't know as "unloaded" would hand a lifter
    // avoiding spinal load exactly the exercise they are avoiding; failing the
    // exercise would make it vanish from the library. So the whole annotation
    // reads as absent: nothing claimed, nothing matched.
    test('an unrecognised word reads the whole annotation as empty', () {
      for (final json in [
        {...json, 'axialLoad': 'crushing'},
        {...json, 'stability': 'floating'},
        {...json, 'impact': 'brutal'},
        {...json, 'skill': 'elite'},
      ]) {
        final m = Movement.fromJson(json);
        expect(m.isEmpty, isTrue, reason: json.toString());
        expect(m.groups, isEmpty);
        expect(
          m.sharesPatternWith(Movement.fromJson(json..remove('axialLoad'))),
          isFalse,
        );
      }
    });

    test('empty() has no groups and is isEmpty', () {
      final m = Movement.empty();
      expect(m.groups, isEmpty);
      expect(m.isEmpty, isTrue);
    });
  });

  group('Movement.sharesPatternWith', () {
    final squat = Movement.fromJson({
      'groups': ['squat_bilateral'],
    });
    final thruster = Movement.fromJson({
      'groups': ['squat_bilateral', 'vertical_press'],
    });
    final curl = Movement.fromJson({
      'groups': ['elbow_flexion'],
    });

    for (final (label, a, b, expected) in <(String, Movement, Movement, bool)>[
      ('same single group', squat, squat, true),
      ('overlapping multi-group', squat, thruster, true),
      ('overlapping multi-group, reversed', thruster, squat, true),
      ('disjoint groups', squat, curl, false),
      // an unannotated exercise offers and accepts no substitutions
      ('annotated vs empty', squat, Movement.empty(), false),
      ('empty vs annotated', Movement.empty(), squat, false),
    ]) {
      test('$label -> $expected', () {
        expect(a.sharesPatternWith(b), expected);
      });
    }
  });

  group('HealthActivity.fromString', () {
    // Fails when a value is added to the enum without a fromString arm — the
    // same guard the app repo keeps for the per-platform table.
    for (final activity in HealthActivity.values) {
      test('round-trips ${activity.value}', () {
        expect(HealthActivity.fromString(activity.value), activity);
      });
    }

    test('the YAML snake_case spelling is not read', () {
      // The wire is the DB blob, camelCased by scripts/library_locales.py.
      // Quietly accepting snake_case would hide a sync script that regressed.
      expect(
        () => HealthActivity.fromString('cycling_indoor'),
        throwsA(isA<ArgumentError>()),
      );
    });

    for (final raw in ['Nope', '', 'crossTraining', 'mixedCardio']) {
      test('throws on $raw', () {
        // crossTraining/mixedCardio are session-level, derived by the client,
        // and must never arrive annotated on an exercise.
        expect(
          () => HealthActivity.fromString(raw),
          throwsA(isA<ArgumentError>()),
        );
      });
    }
  });

  group('Health', () {
    const json = {'activity': 'swimming'};

    test('fromJson parses, toMap round-trips', () {
      final h = Health.fromJson(json);
      expect(h.activity, HealthActivity.swimming);
      expect(h.isEmpty, isFalse);
      expect(h.toMap(), json);
      expect(Health.fromJson(Health.fromJson(json).toMap()).toMap(), json);
    });

    test('absent activity reads as empty', () {
      expect(Health.fromJson(const {}).isEmpty, isTrue);
      expect(Health.empty().isEmpty, isTrue);
      expect(Health.empty().activity, isNull);
    });

    // A word this build doesn't know reads as no annotation, so the category
    // fallback labels the session — never a guess at what the word meant.
    test('an unrecognised word reads as no annotation', () {
      final health = Health.fromJson(const {'activity': 'parkour'});
      expect(health.activity, isNull);
      expect(health.isEmpty, isTrue);
      expect(health.resolve(Category.cardio), HealthActivity.other);
      expect(health.resolve(Category.barbell), HealthActivity.strength);
    });
  });

  group('Health.resolve', () {
    test('an explicit annotation wins over the category', () {
      final h = Health.fromJson(const {'activity': 'swimming'});
      expect(h.resolve(Category.cardio), HealthActivity.swimming);
      expect(h.resolve(Category.barbell), HealthActivity.swimming);
    });

    for (final category in Category.values) {
      final expected = switch (category) {
        Category.cardio || Category.duration => HealthActivity.other,
        _ => HealthActivity.strength,
      };
      test('unannotated $category -> $expected', () {
        expect(Health.empty().resolve(category), expected);
      });
    }

    test('an unannotated cardio exercise never resolves to strength', () {
      // The regression this fallback exists for: a custom user exercise has no
      // library entry at all, and a cardio one must not land as strength.
      for (final category in [Category.cardio, Category.duration]) {
        expect(
          Health.empty().resolve(category),
          isNot(HealthActivity.strength),
        );
      }
    });
  });

  group('_Exercise model', () {
    const baseJson = {
      'id': '1',
      'category': 'Weighted Body Weight',
      'name': 'Bench Press',
      'target': 'Chest',
    };

    test('factory Exercise() asserts non-empty name', () {
      expect(
        () => Exercise(name: '', category: Category.machine, target: Target.arms),
        throwsA(isA<AssertionError>()),
      );
    });

    test('fromJson minimal creates model, toMap round-trips base fields', () {
      final e = Exercise.fromJson(baseJson);
      expect(e.name, 'Bench Press');
      expect(e.category, Category.weightedBodyWeight);
      expect(e.target, Target.chest);
      expect(e.asset, isNull);
      expect(e.thumbnail, isNull);
      expect(e.instructions, isNull);
      expect(e.isMine, isFalse);
      expect(e.isArchived, isFalse);
      expect(e.muscles.isEmpty, isTrue);

      expect(e.toMap(), {
        ...baseJson,
        'own': 0,
        'archived': 0,
        'implements': 1,
        'oneSided': 0,
      });
      expect(e.unitSystem, isNull);
    });

    test('how the weight counts reads from the wire and the local row, and defaults to once (heart-api#445)', () {
      final plain = Exercise.fromJson(baseJson);
      expect(plain.implementCount, 1);
      expect(plain.oneSided, isFalse);

      final wire = Exercise.fromJson({
        ...baseJson,
        'implements': 2,
        'oneSided': true,
      });
      expect(wire.implementCount, 2);
      expect(wire.oneSided, isTrue);
      expect(wire.toMap(), containsPair('implements', 2));
      expect(wire.toMap(), containsPair('oneSided', 1));

      // the local store keeps the flag as an int, and a row may spell it in snake_case
      expect(Exercise.fromJson(wire.toMap()).oneSided, isTrue);
      expect(Exercise.fromJson({...baseJson, 'one_sided': 1}).oneSided, isTrue);

      // nothing readable is one implement
      for (final odd in [0, -1, null, 'two', 2.5]) {
        expect(
          Exercise.fromJson({...baseJson, 'implements': odd}).implementCount,
          1,
          reason: '$odd',
        );
      }

      final copied = plain.copyWith(implementCount: 2, oneSided: true);
      expect(copied.implementCount, 2);
      expect(copied.oneSided, isTrue);
      expect(wire.copyWith(target: .back).implementCount, 2);
      expect(wire.copyWith(target: .back).oneSided, isTrue);
    });

    test('fromJson parses unit_system and toMap round-trips it', () {
      // fromJson reads the snake_cased API/SQL key; toMap emits camelCase JSON
      final e = Exercise.fromJson({...baseJson, 'unit_system': 'imperial'});
      expect(e.unitSystem, MeasurementUnit.imperial);
      expect(e.toMap()['unitSystem'], 'imperial');

      // also tolerates a camelCase source key, and omits it when absent
      expect(
        Exercise.fromJson({...baseJson, 'unitSystem': 'metric'}).unitSystem,
        MeasurementUnit.metric,
      );
      expect(
        Exercise.fromJson(baseJson).toMap().containsKey('unitSystem'),
        isFalse,
      );
    });

    test('fromJson parses validated and toMap round-trips it as local 1/0', () {
      // API ships a bool; the local store keeps it as an int next to own/archived
      final reviewed = Exercise.fromJson({...baseJson, 'validated': true});
      expect(reviewed.validated, isTrue);
      expect(reviewed.toMap()['validated'], 1);

      final machine = Exercise.fromJson({...baseJson, 'validated': false});
      expect(machine.validated, isFalse);
      expect(machine.toMap()['validated'], 0);

      // local ints read back as bools
      expect(
        Exercise.fromJson({...baseJson, 'validated': 1}).validated,
        isTrue,
      );
      expect(
        Exercise.fromJson({...baseJson, 'validated': 0}).validated,
        isFalse,
      );

      // absent = no library-managed copy: no stance, and the key is omitted
      final custom = Exercise.fromJson(baseJson);
      expect(custom.validated, isNull);
      expect(custom.toMap().containsKey('validated'), isFalse);

      // server-owned: survives copyWith untouched
      expect(machine.copyWith(instructions: 'edited').validated, isFalse);
    });

    test('fromJson parses rest_timer and toMap round-trips it', () {
      final e = Exercise.fromJson({...baseJson, 'rest_timer': 90});
      expect(e.restTimer, 90);
      expect(e.toMap()['restTimer'], 90);

      // tolerates camelCase source key, null when absent
      expect(Exercise.fromJson({...baseJson, 'restTimer': 120}).restTimer, 120);
      expect(Exercise.fromJson(baseJson).restTimer, isNull);
      expect(
        Exercise.fromJson(baseJson).toMap().containsKey('restTimer'),
        isFalse,
      );
    });

    test('fromJson with movement, toMap includes it', () {
      final json = {
        ...baseJson,
        'movement': {
          'groups': ['horizontal_press'],
          'axialLoad': 'none',
          'stability': 'supported',
          'unilateral': false,
          'impact': 'none',
          'skill': 'moderate',
        },
      };
      final e = Exercise.fromJson(json);
      expect(e.movement.isEmpty, isFalse);
      expect(e.movement.groups, contains('horizontal_press'));
      expect(e.movement.axialLoad, AxialLoad.none);
      expect(e.movement.skill, SkillLevel.moderate);

      expect(e.toMap()['movement'], json['movement']);
    });

    test('movement defaults to empty and is omitted from toMap', () {
      final e = Exercise.fromJson(baseJson);
      expect(e.movement.isEmpty, isTrue);
      expect(e.toMap().containsKey('movement'), isFalse);

      final created = Exercise(
        name: 'Test',
        category: Category.barbell,
        target: Target.chest,
      );
      expect(created.movement.isEmpty, isTrue);
    });

    test('fromJson with health, toMap includes it', () {
      final json = {
        ...baseJson,
        'category': 'Cardio',
        'target': 'Cardio',
        'health': {'activity': 'rowing'},
      };
      final e = Exercise.fromJson(json);
      expect(e.health.isEmpty, isFalse);
      expect(e.activity, HealthActivity.rowing);

      expect(e.toMap()['health'], json['health']);
    });

    test('health defaults to empty and is omitted from toMap', () {
      final e = Exercise.fromJson(baseJson);
      expect(e.health.isEmpty, isTrue);
      expect(e.toMap().containsKey('health'), isFalse);
      expect(e.activity, HealthActivity.strength);

      // a custom cardio exercise has no library entry and must still resolve —
      // and never to strength
      final created = Exercise(
        name: 'Pool Laps',
        category: Category.cardio,
        target: Target.cardio,
      );
      expect(created.health.isEmpty, isTrue);
      expect(created.activity, HealthActivity.other);
    });

    test('fromJson with muscles, toMap includes it', () {
      final json = {
        ...baseJson,
        'muscles': {
          'primary': {
            'ids': ['chest_middle'],
            'groups': ['chest'],
          },
        },
      };
      final e = Exercise.fromJson(json);
      expect(e.muscles.isEmpty, isFalse);
      expect(e.muscles.primary.ids, contains('chest_middle'));

      final map = e.toMap();
      expect(map['muscles'], contains('primary'));
    });

    test('factory Exercise() defaults muscles to empty', () {
      final e = Exercise(
        name: 'Test',
        category: Category.barbell,
        target: Target.chest,
      );
      expect(e.muscles.isEmpty, isTrue);
    });

    test('fromJson accepts remote-shaped asset/thumbnail', () {
      final json = {
        ...baseJson,
        'asset': {'link': 'https://a', 'width': 100, 'height': 200},
        'thumbnail': {'link': 'https://t', 'width': 20, 'height': 40},
        'instructions': 'Keep elbows in',
        'own': true,
        'archived': true,
      };
      final e = Exercise.fromJson(json);
      expect(e.asset, isNotNull);
      expect(e.asset!.link, 'https://a');
      expect(e.asset!.width, 100);
      expect(e.asset!.height, 200);
      expect(e.thumbnail, isNotNull);
      expect(e.thumbnail!.link, 'https://t');
      expect(e.thumbnail!.width, 20);
      expect(e.thumbnail!.height, 40);
      expect(e.instructions, 'Keep elbows in');
      expect(e.isMine, isTrue);
      expect(e.isArchived, isTrue);

      // toMap should flatten to primitive link fields
      final map = e.toMap();
      expect(map['asset'], 'https://a');
      expect(map['assetWidth'], 100);
      expect(map['assetHeight'], 200);
      expect(map['thumbnail'], 'https://t');
      expect(map['thumbnailWidth'], 20);
      expect(map['thumbnailHeight'], 40);
      expect(map['instructions'], 'Keep elbows in');
    });

    test('fromJson accepts local-shaped asset/thumbnail', () {
      final json = {
        ...baseJson,
        'asset': 'file://a',
        'assetWidth': 640,
        'assetHeight': 480,
        'thumbnail': 'file://t',
        'thumbnailWidth': 64,
        'thumbnailHeight': 64,
      };
      final e = Exercise.fromJson(json);
      expect(e.asset, isNotNull);
      expect(e.asset!.link, 'file://a');
      expect(e.asset!.width, 640);
      expect(e.asset!.height, 480);
      expect(e.thumbnail, isNotNull);
      expect(e.thumbnail!.link, 'file://t');
      expect(e.thumbnail!.width, 64);
      expect(e.thumbnail!.height, 64);

      final map = e.toMap();
      expect(map['asset'], 'file://a');
      expect(map['assetWidth'], 640);
      expect(map['assetHeight'], 480);
      expect(map['thumbnail'], 'file://t');
      expect(map['thumbnailWidth'], 64);
      expect(map['thumbnailHeight'], 64);
    });

    group('contains()', () {
      final e = Exercise(
        name: 'Bench Press (Barbell)',
        category: Category.barbell,
        target: Target.chest,
      );

      final eWithDash = Exercise(
        name: 'Iso-Lateral Chest Press (Machine)',
        category: Category.barbell,
        target: Target.chest,
      );

      test('empty query returns true', () {
        expect(e.contains(''), isTrue);
      });

      test('matches case-insensitively by tokens', () {
        expect(e.contains('bench'), isTrue);
        expect(e.contains('Bench'), isTrue);
        expect(e.contains('Press'), isTrue);
        expect(e.contains('barb'), isTrue);
        expect(e.contains('barbell'), isTrue);
      });

      test('matches multiple words, order-insensitive, substring per word', () {
        expect(e.contains('bench press'), isTrue);
        expect(e.contains('press bench'), isTrue);
        expect(e.contains('ben pre'), isTrue);
      });

      test('trims and handles extra spaces/parentheses', () {
        expect(e.contains(' Press'), isTrue);
        expect(e.contains(' press '), isTrue);
        expect(e.contains('bench   press'), isTrue);
      });

      test('non-matching returns false', () {
        expect(e.contains('squat'), isFalse);
        expect(e.contains('dumbbell only'), isFalse);
      });

      test('non-matching returns false', () {
        expect(eWithDash.contains('isolateral'), isTrue);
        expect(eWithDash.contains('press'), isTrue);
      });

      test('whatever contains finds, match finds too', () {
        for (final (exercise, query) in [
          (e, ''),
          (e, 'Bench'),
          (e, 'barb'),
          (e, 'press bench'),
          (e, 'ben pre'),
          (e, ' press '),
          (e, 'bench   press'),
          (eWithDash, 'isolateral'),
          (eWithDash, 'press'),
        ]) {
          expect(exercise.contains(query), isTrue, reason: query);
          expect(exercise.match(query), isNotNull, reason: query);
        }
        expect(e.match('squat'), isNull);
      });
    });

    group('fits()', () {
      final chestWeighted = Exercise(
        name: 'Bench',
        category: Category.barbell,
        target: Target.chest,
      );
      final legsWeighted = Exercise(
        name: 'Squat',
        category: Category.barbell,
        target: Target.legs,
      );
      final cardio = Exercise(
        name: 'Run',
        category: Category.cardio,
        target: Target.cardio,
      );

      test('no filters => always true', () {
        expect(chestWeighted.fits([]), isTrue);
        expect(legsWeighted.fits([]), isTrue);
        expect(cardio.fits([]), isTrue);
      });

      test('category-only filters', () {
        expect(chestWeighted.fits([Category.barbell]), isTrue);
        expect(chestWeighted.fits([Category.cardio]), isFalse);
      });

      test('target-only filters', () {
        expect(chestWeighted.fits([Target.chest]), isTrue);
        expect(chestWeighted.fits([Target.legs]), isFalse);
      });

      test('both category and target must match', () {
        // match both
        expect(chestWeighted.fits([Category.barbell, Target.chest]), isTrue);
        // category mismatch
        expect(chestWeighted.fits([Category.cardio, Target.chest]), isFalse);
        // target mismatch
        expect(chestWeighted.fits([Category.barbell, Target.legs]), isFalse);
      });

      test('multiple filters: contains in any of each type', () {
        // category among many, target among many
        expect(
          chestWeighted.fits([
            Category.machine,
            Category.barbell,
            Target.back,
            Target.chest,
          ]),
          isTrue,
        );
        // category ok, target missing among provided
        expect(
          chestWeighted.fits([Category.barbell, Target.back, Target.legs]),
          isFalse,
        );
        // target ok, category missing among provided
        expect(chestWeighted.fits([Category.machine, Target.chest]), isFalse);
      });
    });

    group('equality/hash/compare', () {
      test('equality and hashCode depend on id only', () {
        const id = '0198c1a2-b3c4-7d5e-8f60-718293a4b5c6';
        // two locales' views of the same exercise: same id, different copy
        final a1 = Exercise.fromJson(const {
          'id': id,
          'name': 'Bench Press',
          'category': 'Barbell',
          'target': 'Chest',
        });
        final a2 = Exercise.fromJson(const {
          'id': id,
          'name': 'Жим лёжа',
          'category': 'Barbell',
          'target': 'Chest',
        });
        // same name, different id: a different exercise
        final b = Exercise.fromJson(const {
          'id': '0198c1a2-b3c4-7d5e-8f60-718293a4b5c7',
          'name': 'Bench Press',
          'category': 'Barbell',
          'target': 'Chest',
        });
        // the factory mints a fresh identity every call
        final c1 = Exercise(
          name: 'Bench',
          category: Category.barbell,
          target: Target.chest,
        );
        final c2 = Exercise(
          name: 'Bench',
          category: Category.barbell,
          target: Target.chest,
        );

        expect(a1, equals(a2));
        expect(a1.hashCode, equals(a2.hashCode));
        expect(a1 == b, isFalse);
        expect(c1 == c2, isFalse);
      });

      test('compareTo uses case-insensitive name ordering', () {
        final a = Exercise(
          name: 'alpha',
          category: Category.barbell,
          target: Target.chest,
        );
        final b = Exercise(
          name: 'Bravo',
          category: Category.barbell,
          target: Target.chest,
        );
        final c = Exercise(
          name: 'charlie',
          category: Category.barbell,
          target: Target.chest,
        );

        final list = [c, b, a]..sort();
        expect(list.map((e) => e.name).toList(), ['alpha', 'Bravo', 'charlie']);
      });
    });

    group('hasInfo and copyWith', () {
      test('hasInfo true when any of asset/instructions/thumbnail present', () {
        final base = Exercise(
          name: 'X',
          category: Category.cardio,
          target: Target.cardio,
        );
        expect(base.hasInfo, isFalse);

        final withAsset = base.copyWith(
          asset: (link: 'l', width: 1, height: 2),
        );
        expect(withAsset.hasInfo, isTrue);

        final withThumb = base.copyWith(
          thumbnail: (link: 't', width: 3, height: 4),
        );
        expect(withThumb.hasInfo, isTrue);

        final withInstr = base.copyWith(instructions: 'Do it');
        expect(withInstr.hasInfo, isTrue);
      });

      test('copyWith replaces only provided fields, preserves others', () {
        final base = Exercise(
          name: 'X',
          category: Category.barbell,
          target: Target.chest,
          instructions: 'A',
        );
        final tagging = MuscleTagging.fromJson({
          'primary': {
            'ids': ['p'],
          },
        });
        final movement = Movement.fromJson({
          'groups': ['squat_bilateral'],
          'axialLoad': 'high',
        });
        final copied = base.copyWith(
          category: Category.machine,
          target: Target.back,
          isMine: true,
          isArchived: true,
          asset: (link: 'a', width: 10, height: 20),
          thumbnail: (link: 't', width: 1, height: 2),
          tags: tagging,
          movement: movement,
        );

        expect(copied.name, 'X');
        expect(copied.category, Category.machine);
        expect(copied.target, Target.back);
        expect(copied.isMine, isTrue);
        expect(copied.isArchived, isTrue);
        expect(copied.asset?.link, 'a');
        expect(copied.thumbnail?.link, 't');
        expect(copied.instructions, 'A', reason: 'not overridden');
        expect(copied.muscles, tagging);
        expect(copied.movement, movement);
        expect(
          base.copyWith(isMine: true).movement,
          base.movement,
          reason: 'preserved',
        );
      });
    });
  });
}
