@Tags(['db'])
library;

import 'package:heart/models/errors.dart';
import 'package:heart/models/me.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Full integration coverage of the `ExerciseService` query strings against a
/// live Postgres: list (globals + owned, owned-only filter, locale translations,
/// per-user preferences), create, owner-scoped update, and set-media-by-name,
/// plus the user-scoping / NotFound branches the SQL encodes.
///
/// Tagged `db` — skipped by the default `dart test`. Run with:
///   dart test --run-skipped -t db
void main() {
  final h = _Harness();

  late String ownerId;
  late String otherId; // a second, unrelated user

  /// Finds the exercise with [id] in a `getExercises` response list, or null.
  Map<String, dynamic>? findEx(List<dynamic> list, String id) {
    for (final e in list) {
      final m = e as Map<String, dynamic>;
      if (m['id'] == id) return m;
    }
    return null;
  }

  setUpAll(() async {
    await h.setupDatabase();
    ownerId = await h.seedProfile();
    otherId = await h.seedProfile();
  });

  tearDownAll(h.teardownDatabase);

  group('getExercises', () {
    test('returns both global and user-owned exercises, flagged by ownership', () async {
      final globalId = await h.seedGlobalExercise();
      final owned = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Owned'),
        category: 'Dumbbell',
        target: 'Biceps',
      );
      final ownedId = owned['id'].toString();

      final res = await h.db.getExercises(ownerId);
      final list = res['exercises'] as List;

      final g = findEx(list, globalId);
      final o = findEx(list, ownedId);
      expect(g, isNotNull);
      expect(o, isNotNull);
      expect(g!['own'], isFalse); // user_id IS NULL → not owned
      expect(o!['own'], isTrue); // user_id = caller → owned
    });

    test('owned filter returns only the caller\'s exercises, excluding globals', () async {
      // Isolated owner so the owned-only result contains nothing but this test's rows.
      final soloId = await h.seedProfile();
      final globalId = await h.seedGlobalExercise();
      final mine = await h.db.createExercise(
        userId: soloId,
        name: h.uniqueName('Mine'),
        category: 'Barbell',
        target: 'Back',
      );
      final mineId = mine['id'].toString();

      final res = await h.db.getExercises(soloId, owned: true);
      final list = res['exercises'] as List;

      expect(findEx(list, mineId), isNotNull);
      expect(findEx(list, globalId), isNull); // globals filtered out
      expect(list.every((e) => (e as Map)['own'] == true), isTrue);
    });

    test('applies locale translations to name and instructions when present', () async {
      final id = await h.seedGlobalExercise();
      await h.exec(
        'INSERT INTO exercise_translations (exercise_id, locale, name, instructions) '
        'VALUES (@id::uuid, @loc, @n, @i)',
        {'id': id, 'loc': 'es', 'n': 'Sentadilla', 'i': 'Instrucciones en espanol'},
      );

      final translated = findEx((await h.db.getExercises(ownerId, locale: 'es'))['exercises'] as List, id);
      expect(translated!['name'], 'Sentadilla');
      expect(translated['instructions'], 'Instrucciones en espanol');

      // A locale with no translation row falls back to the base columns.
      final base = findEx((await h.db.getExercises(ownerId, locale: 'de'))['exercises'] as List, id);
      expect(base!['name'], isNot('Sentadilla'));
    });

    test('a regional locale chains through its base language before the master columns', () async {
      final id = await h.seedGlobalExercise();
      await h.exec(
        'INSERT INTO exercise_translations (exercise_id, locale, name, instructions, validated) '
        'VALUES (@id::uuid, @loc, @n, @i, false)',
        {'id': id, 'loc': 'es', 'n': 'Sentadilla', 'i': 'Instrucciones neutras'},
      );

      // no es_ES row → the es copy serves, flag included (es_ES -> es -> en)
      final regional = findEx((await h.db.getExercises(ownerId, locale: 'es_ES'))['exercises'] as List, id);
      expect(regional!['name'], 'Sentadilla');
      expect(regional['instructions'], 'Instrucciones neutras');
      expect(regional['validated'], isFalse);

      // a concrete es_ES row wins over the base language, per field
      await h.exec(
        'INSERT INTO exercise_translations (exercise_id, locale, name, validated) '
        'VALUES (@id::uuid, @loc, @n, true)',
        {'id': id, 'loc': 'es_ES', 'n': 'Sentadilla castellana'},
      );
      final castilian = findEx((await h.db.getExercises(ownerId, locale: 'es_ES'))['exercises'] as List, id);
      expect(castilian!['name'], 'Sentadilla castellana');
      // missing fields still read from the base language, not the master
      expect(castilian['instructions'], 'Instrucciones neutras');
      expect(castilian['validated'], isTrue);
    });

    test('ships copy provenance: validated follows whichever copy the locale serves', () async {
      final id = await h.seedGlobalExercise();
      await h.exec('UPDATE exercises SET validated = false WHERE id = @id::uuid', {'id': id});
      await h.exec(
        'INSERT INTO exercise_translations (exercise_id, locale, name, instructions, validated) '
        'VALUES (@id::uuid, @loc, @n, @i, true)',
        {'id': id, 'loc': 'fr', 'n': 'Nom relu', 'i': 'Relu par un humain'},
      );

      // fallback copy → the exercises row's flag
      final base = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(base!['validated'], isFalse);

      // translated copy → the translation row's own flag, not the fallback's
      final fr = findEx((await h.db.getExercises(ownerId, locale: 'fr'))['exercises'] as List, id);
      expect(fr!['validated'], isTrue);
    });

    test('a user-created exercise takes no stance: validated is null', () async {
      final own = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('My Move'),
        category: 'Dumbbell',
        target: 'Arms',
      );
      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, own['id'].toString());
      expect(row, isNotNull);
      expect(row!['validated'], isNull);
    });

    test('surfaces the caller\'s per-exercise unit and rest-timer preferences', () async {
      final id = await h.seedGlobalExercise();
      await h.exec(
        'INSERT INTO exercise_preferences (user_id, exercise_id, unit_system, rest_timer) '
        'VALUES (@u, @e::uuid, @us, @rt)',
        {'u': ownerId, 'e': id, 'us': 'metric', 'rt': 90},
      );

      final mine = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(mine!['unit_system'], 'metric');
      expect(mine['rest_timer'], 90);

      // Another user, who has no preference row, sees nulls (LEFT JOIN miss).
      final theirs = findEx((await h.db.getExercises(otherId))['exercises'] as List, id);
      expect(theirs!['unit_system'], isNull);
      expect(theirs['rest_timer'], isNull);
    });
  });

  group('search vocabulary', () {
    test('aliases follow the locale ladder; NULL falls through, an empty array stops it', () async {
      final id = await h.seedGlobalExercise();
      await h.exec("UPDATE exercises SET aliases = '{ohp,military press}' WHERE id = @id::uuid", {'id': id});
      await h.exec(
        "INSERT INTO exercise_translations (exercise_id, locale, name, aliases) VALUES (@id::uuid, 'es', 'Press', '{press militar}')",
        {'id': id},
      );
      await h.exec(
        "INSERT INTO exercise_translations (exercise_id, locale, name, aliases) VALUES (@id::uuid, 'fr', 'Développé', '{}')",
        {'id': id},
      );

      Future<Object?> aliases(String? locale) async {
        return findEx((await h.db.getExercises(ownerId, locale: locale))['exercises'] as List, id)!['aliases'];
      }

      expect(await aliases(null), ['ohp', 'military press']);
      expect(await aliases('es'), ['press militar']);
      // no es_ES row: the base language's aliases, like its name
      expect(await aliases('es_ES'), ['press militar']);
      expect(await aliases('fr'), isEmpty);
      // ru has no row at all: the master's
      expect(await aliases('ru'), ['ohp', 'military press']);
    });

    test('a user-created exercise ships an empty alias list', () async {
      final own = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Mine'),
        category: 'Dumbbell',
        target: 'Arms',
      );
      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, own['id'].toString());
      expect(row!['aliases'], isEmpty);
    });

    test('the glossary is the locale\'s own row, else its base language\'s, else empty', () async {
      // made-up locales, so the test never meets the synced library's rows
      await h.exec(
        "INSERT INTO search_glossaries (locale, terms) VALUES ('qa', '{\"db\": {\"words\": [\"dumbbell\"]}}'), "
        "('qa_QB', '{\"lats\": {\"muscles\": [\"latissimus_dorsi\"]}}')",
      );
      addTearDown(() => h.exec("DELETE FROM search_glossaries WHERE locale IN ('qa', 'qa_QB')"));

      Future<Object?> glossary(String locale) async => (await h.db.getExercises(ownerId, locale: locale))['glossary'];

      expect(await glossary('qa'), {
        'db': {
          'words': ['dumbbell'],
        },
      });
      expect(await glossary('qa_QB'), {
        'lats': {
          'muscles': ['latissimus_dorsi'],
        },
      });
      expect(await glossary('qa_QC'), {
        'db': {
          'words': ['dumbbell'],
        },
      });
      expect(await glossary('qz'), isEmpty);
    });
  });

  group('movement', () {
    /// The blob exactly as scripts/library_locales.py writes it — camelCase, so
    /// storage and wire are the same shape and reads ship it verbatim.
    const stored =
        '{"groups": ["squat_bilateral"], "axialLoad": "high", '
        '"stability": "free", "unilateral": false, "impact": "none", "skill": "moderate"}';

    Future<void> setMovement(String exerciseId) => h.exec(
      'UPDATE exercises SET movement = @m::jsonb WHERE id = @id::uuid',
      {'m': stored, 'id': exerciseId},
    );

    test('getExercises ships the blob through in its wire form', () async {
      final id = await h.seedGlobalExercise();
      await setMovement(id);

      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      final movement = row!['movement'] as Map<String, dynamic>;

      expect(movement['groups'], ['squat_bilateral']);
      expect(movement['axialLoad'], 'high');
      expect(movement['stability'], 'free');
      expect(movement['unilateral'], isFalse);
      expect(movement['impact'], 'none');
      expect(movement['skill'], 'moderate');

      // Movement.fromJson reads camelCase only, so a snake_cased key reaching
      // the client would read as axialLoad = none and offer the lifter exactly
      // the high-compression exercise they filtered out.
      expect(movement.containsKey('axial_load'), isFalse);
    });

    test('getExercises returns null for an exercise with no substitutes', () async {
      final id = await h.seedGlobalExercise();
      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(row!['movement'], isNull);
    });

    test('createExercise returns a null movement for a user-made exercise', () async {
      final row = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('NoMovement'),
        category: 'Barbell',
        target: 'Chest',
      );
      expect(row.containsKey('movement'), isTrue);
      expect(row['movement'], isNull);
    });

    test('updateExercise returns the movement rather than dropping it', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('KeepsMovement'),
        category: 'Barbell',
        target: 'Legs',
      );
      final id = created['id'].toString();
      await setMovement(id);

      // A patch unrelated to movement must still round-trip it, or the client
      // would overwrite its cached copy with an empty Movement.
      final updated = await h.db.updateExercise(userId: ownerId, exerciseId: id, target: 'Back');
      expect(updated['target'], 'Back');
      expect((updated['movement'] as Map)['axialLoad'], 'high');
    });
  });

  group('a custom exercise\'s pattern (heart-api#269)', () {
    test('created with it, the movement is that one group and nothing else', () async {
      final row = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Landmine'),
        category: 'Barbell',
        target: 'Shoulders',
        pattern: 'vertical_press',
      );
      expect(row['movement'], {
        'groups': ['vertical_press'],
      });
      final listed = findEx((await h.db.getExercises(ownerId, owned: true))['exercises'] as List, '${row['id']}');
      expect(listed!['movement'], {
        'groups': ['vertical_press'],
      }, reason: 'wherever the user\'s own exercises are returned');
    });

    test('an edit sets, keeps and clears it', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Patterned'),
        category: 'Barbell',
        target: 'Back',
      );
      final id = created['id'].toString();
      expect(created['movement'], isNull);

      final set = await h.db.updateExercise(userId: ownerId, exerciseId: id, pattern: (value: 'horizontal_row'));
      expect(set['movement'], {
        'groups': ['horizontal_row'],
      });
      final kept = await h.db.updateExercise(userId: ownerId, exerciseId: id, target: 'Lats');
      expect(kept['movement'], {
        'groups': ['horizontal_row'],
      }, reason: 'an edit without a pattern, as an older build sends, keeps it');
      final cleared = await h.db.updateExercise(userId: ownerId, exerciseId: id, pattern: (value: null));
      expect(cleared['movement'], isNull);
    });

    test('a replay of an existing exercise keeps what is stored', () async {
      final first = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Replayed'),
        category: 'Barbell',
        target: 'Back',
        pattern: 'horizontal_row',
      );
      final again = await h.db.createExercise(
        userId: ownerId,
        id: first['id'].toString(),
        name: first['name'] as String,
        category: 'Barbell',
        target: 'Back',
      );
      expect(again['created'], isFalse);
      expect(again['movement'], {
        'groups': ['horizontal_row'],
      });
    });

    test('clearing it leaves what else the movement says', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Annotated'),
        category: 'Barbell',
        target: 'Legs',
      );
      final id = created['id'].toString();
      await h.exec(
        'UPDATE exercises SET movement = @m::jsonb WHERE id = @id::uuid',
        {'m': '{"groups": ["squat_bilateral"], "axialLoad": "high"}', 'id': id},
      );
      final moved = await h.db.updateExercise(userId: ownerId, exerciseId: id, pattern: (value: 'lunge_split'));
      expect(moved['movement'], {
        'groups': ['lunge_split'],
        'axialLoad': 'high',
      });
      final cleared = await h.db.updateExercise(userId: ownerId, exerciseId: id, pattern: (value: null));
      expect(cleared['movement'], {'axialLoad': 'high'});
    });
  });

  group('how a custom exercise\'s weight counts (heart-api#445)', () {
    test('created without saying, it is one implement, both sides at once', () async {
      final row = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Plain'),
        category: 'Barbell',
        target: 'Back',
      );
      expect(row['implements'], 1);
      expect(row['oneSided'], isFalse);
    });

    test('created with it, it comes back there and wherever the exercise is listed', () async {
      final row = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Split squat'),
        category: 'Dumbbell',
        target: 'Legs',
        implements: 2,
        oneSided: true,
      );
      expect(row['implements'], 2);
      expect(row['oneSided'], isTrue);
      final listed = findEx((await h.db.getExercises(ownerId, owned: true))['exercises'] as List, '${row['id']}');
      expect(listed, allOf(containsPair('implements', 2), containsPair('oneSided', true)));
      final all = findEx((await h.db.getExercises(ownerId))['exercises'] as List, '${row['id']}');
      expect(all, allOf(containsPair('implements', 2), containsPair('oneSided', true)));
    });

    test('an edit sets each, and one that says neither keeps both', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Counted'),
        category: 'Dumbbell',
        target: 'Arms',
      );
      final id = created['id'].toString();
      final set = await h.db.updateExercise(userId: ownerId, exerciseId: id, implements: 2, oneSided: true);
      expect(set, allOf(containsPair('implements', 2), containsPair('oneSided', true)));
      final kept = await h.db.updateExercise(userId: ownerId, exerciseId: id, target: 'Back');
      expect(
        kept,
        allOf(containsPair('implements', 2), containsPair('oneSided', true)),
        reason: 'an edit from an older build says neither',
      );
      final one = await h.db.updateExercise(userId: ownerId, exerciseId: id, oneSided: false);
      expect(one, allOf(containsPair('implements', 2), containsPair('oneSided', false)));
      final back = await h.db.updateExercise(userId: ownerId, exerciseId: id, implements: 1);
      expect(back, allOf(containsPair('implements', 1), containsPair('oneSided', false)));
    });

    test('a library exercise says it as content', () async {
      final id = await h.seedGlobalExercise(name: h.uniqueName('Library curl'));
      await h.exec('UPDATE exercises SET implements = 2, one_sided = true WHERE id = @id::uuid', {'id': id});
      final listed = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(listed, allOf(containsPair('implements', 2), containsPair('oneSided', true)));
    });
  });

  group('health', () {
    /// The blob exactly as scripts/library_locales.py writes it — the activity
    /// camelCased, so storage and wire are the same shape.
    const stored = '{"activity": "cyclingIndoor"}';

    Future<void> setHealth(String exerciseId) => h.exec(
      'UPDATE exercises SET health = @h::jsonb WHERE id = @id::uuid',
      {'h': stored, 'id': exerciseId},
    );

    test('getExercises ships the blob through in its wire form', () async {
      final id = await h.seedGlobalExercise();
      await setHealth(id);

      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      final health = row!['health'] as Map<String, dynamic>;

      // HealthActivity.fromString reads camelCase only and throws otherwise,
      // so a snake_cased value reaching the client is a failed library read,
      // not a workout quietly written to the health store as strength.
      expect(health['activity'], 'cyclingIndoor');
    });

    test('getExercises returns null for an unannotated exercise', () async {
      final id = await h.seedGlobalExercise();
      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(row!.containsKey('health'), isTrue);
      expect(row['health'], isNull); // the client derives from category
    });

    test('createExercise returns a null health for a user-made exercise', () async {
      final row = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('NoHealth'),
        category: 'Cardio',
        target: 'Cardio',
      );
      expect(row.containsKey('health'), isTrue);
      expect(row['health'], isNull);
    });

    test('updateExercise returns the health rather than dropping it', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('KeepsHealth'),
        category: 'Cardio',
        target: 'Cardio',
      );
      final id = created['id'].toString();
      await setHealth(id);

      final updated = await h.db.updateExercise(userId: ownerId, exerciseId: id, target: 'Legs');
      expect(updated['target'], 'Legs');
      expect((updated['health'] as Map)['activity'], 'cyclingIndoor');
    });
  });

  group('createExercise', () {
    test('persists a user-owned exercise and returns it flagged own', () async {
      final name = h.uniqueName('Create');
      final row = await h.db.createExercise(
        userId: ownerId,
        name: name,
        category: 'Machine',
        target: 'Legs',
        instructions: 'Push through the heels',
      );

      expect(row['name'], name);
      expect(row['category'], 'Machine');
      expect(row['target'], 'Legs');
      expect(row['instructions'], 'Push through the heels');
      expect(row['own'], isTrue);
      expect(row['archived'], isFalse); // column default
    });

    test('name uniqueness is per-user, so two users may reuse the same name', () async {
      final name = h.uniqueName('Shared');
      final a = await h.db.createExercise(userId: ownerId, name: name, category: 'Barbell', target: 'Chest');
      final b = await h.db.createExercise(userId: otherId, name: name, category: 'Barbell', target: 'Chest');
      expect(a['id'], isNot(b['id']));
    });

    // heart-api#66: anonymous-account upsync replay. The client mints its
    // own id offline and may retry a create (flaky network, app relaunch)
    // without knowing whether the first POST landed; these cover the replay
    // being a safe no-op instead of a duplicate or an error.
    test('reposting the same client id is idempotent: first creates, second is a no-op', () async {
      const id = '019def00-0000-7000-8000-0000000000e1';
      final name = h.uniqueName('Idempotent');

      final first = await h.db.createExercise(
        userId: ownerId,
        id: id,
        name: name,
        category: 'Barbell',
        target: 'Chest',
      );
      expect(first['created'], isTrue);
      expect(first['id'], id);

      // Same id, different payload — the replay is ignored wholesale, not
      // merged; the original row comes back untouched.
      final second = await h.db.createExercise(
        userId: ownerId,
        id: id,
        name: h.uniqueName('ShouldBeIgnored'),
        category: 'Dumbbell',
        target: 'Legs',
      );
      expect(second['created'], isFalse);
      expect(second['id'], id);
      expect(second['name'], name);
      expect(second['category'], 'Barbell');

      final mine = (await h.db.getExercises(ownerId, owned: true))['exercises'] as List;
      expect(mine.where((e) => (e as Map)['id'] == id), hasLength(1));
    });

    test('a new id colliding on name (case-insensitive) resolves to the pre-existing row', () async {
      final name = h.uniqueName('CaseName');
      final original = await h.db.createExercise(userId: ownerId, name: name, category: 'Barbell', target: 'Chest');
      final originalId = original['id'].toString();

      const newId = '019def00-0000-7000-8000-0000000000e2';
      final result = await h.db.createExercise(
        userId: ownerId,
        id: newId,
        name: name.toUpperCase(),
        category: 'Machine',
        target: 'Back',
      );

      expect(result['created'], isFalse);
      expect(result['id'], originalId); // the pre-existing custom's id, not newId
      expect(result['category'], 'Barbell'); // untouched by the colliding call's payload

      final mine = (await h.db.getExercises(ownerId, owned: true))['exercises'] as List;
      expect(mine.where((e) => (e as Map)['id'] == newId), isEmpty); // newId was never inserted
    });

    test('an id already owned by a different user is Forbidden with id_taken', () async {
      const id = '019def00-0000-7000-8000-0000000000e3';
      await h.db.createExercise(
        userId: otherId,
        id: id,
        name: h.uniqueName('TakenById'),
        category: 'Barbell',
        target: 'Chest',
      );

      await expectLater(
        h.db.createExercise(
          userId: ownerId,
          id: id,
          name: h.uniqueName('AttemptedTake'),
          category: 'Barbell',
          target: 'Chest',
        ),
        throwsA(isA<Forbidden>().having((e) => e.code, 'code', 'id_taken')),
      );
    });
  });

  group('updateExercise', () {
    test('the owner updates only the provided fields (coalesce preserves the rest)', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Upd'),
        category: 'Barbell',
        target: 'Chest',
        instructions: 'original',
      );
      final id = created['id'].toString();

      // Patch category only; target/instructions/archived must be preserved.
      final updated = await h.db.updateExercise(userId: ownerId, exerciseId: id, category: 'Dumbbell');
      expect(updated['category'], 'Dumbbell');
      expect(updated['target'], 'Chest'); // unchanged
      expect(updated['instructions'], 'original'); // unchanged
      expect(updated['archived'], isFalse);

      final archived = await h.db.updateExercise(userId: ownerId, exerciseId: id, archived: true);
      expect(archived['archived'], isTrue);
    });

    test('an edit clears instructions, and one without them keeps them (heart-api#443)', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Instr'),
        category: 'Barbell',
        target: 'Chest',
        instructions: 'original',
      );
      final id = created['id'].toString();

      final changed = await h.db.updateExercise(userId: ownerId, exerciseId: id, instructions: (value: 'new'));
      expect(changed['instructions'], 'new');

      final cleared = await h.db.updateExercise(userId: ownerId, exerciseId: id, instructions: (value: null));
      expect(cleared['instructions'], isNull);

      final owned = await h.exec('SELECT instructions FROM exercises WHERE id = @id::uuid', {'id': id});
      expect(owned.single[0], isNull, reason: 'gone from the row every read takes it from');

      await h.db.updateExercise(userId: ownerId, exerciseId: id, instructions: (value: 'again'));
      final kept = await h.db.updateExercise(userId: ownerId, exerciseId: id, target: 'Back');
      expect(kept['instructions'], 'again', reason: 'an edit without the key keeps them');
    });

    test('updating another user\'s exercise throws NotFound', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Guarded'),
        category: 'Barbell',
        target: 'Chest',
      );
      await expectLater(
        h.db.updateExercise(userId: otherId, exerciseId: created['id'].toString(), category: 'x'),
        throwsA(isA<NotFound>()),
      );
    });

    test('a global exercise cannot be updated by any user (NotFound)', () async {
      final id = await h.seedGlobalExercise();
      await expectLater(
        h.db.updateExercise(userId: ownerId, exerciseId: id, category: 'x'),
        throwsA(isA<NotFound>()),
      );
    });

    test('a nonexistent exercise id throws NotFound', () async {
      await expectLater(
        h.db.updateExercise(
          userId: ownerId,
          exerciseId: '00000000-0000-7000-8000-000000000000',
          category: 'x',
        ),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('renaming an own exercise (heart-api#429)', () {
    test('the new name comes back, the rest of the row kept', () async {
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Typo'),
        category: 'Barbell',
        target: 'Chest',
      );
      final name = h.uniqueName('Fixed');
      final renamed = await h.db.updateExercise(userId: ownerId, exerciseId: created['id'].toString(), name: name);
      expect(renamed['name'], name);
      expect(renamed['category'], 'Barbell');
      expect(renamed.containsKey('name_taken'), isFalse);

      final listed = await h.db.getExercises(ownerId, owned: true);
      expect(findEx(listed['exercises'] as List, created['id'].toString())?['name'], name);
    });

    test('a case-only fix of its own name goes through', () async {
      final name = h.uniqueName('bench');
      final created = await h.db.createExercise(userId: ownerId, name: name, category: 'Barbell', target: 'Chest');
      final renamed = await h.db.updateExercise(
        userId: ownerId,
        exerciseId: created['id'].toString(),
        name: name.toUpperCase(),
      );
      expect(renamed['name'], name.toUpperCase());
    });

    test('a name another own exercise has, in any case, is a name_taken Conflict and changes nothing', () async {
      final taken = h.uniqueName('Taken');
      await h.db.createExercise(userId: ownerId, name: taken, category: 'Barbell', target: 'Chest');
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Mine'),
        category: 'Barbell',
        target: 'Chest',
      );
      final id = created['id'].toString();

      for (final name in [taken, taken.toLowerCase()]) {
        await expectLater(
          h.db.updateExercise(userId: ownerId, exerciseId: id, name: name, category: 'Dumbbell'),
          throwsA(isA<Conflict>().having((e) => e.code, 'code', 'name_taken')),
        );
      }
      final listed = await h.db.getExercises(ownerId, owned: true);
      final row = findEx(listed['exercises'] as List, id)!;
      expect(row['name'], created['name']);
      expect(row['category'], 'Barbell');
    });

    test('another user\'s name is no collision', () async {
      final name = h.uniqueName('Theirs');
      await h.db.createExercise(userId: otherId, name: name, category: 'Barbell', target: 'Chest');
      final created = await h.db.createExercise(
        userId: ownerId,
        name: h.uniqueName('Ours'),
        category: 'Barbell',
        target: 'Chest',
      );
      final renamed = await h.db.updateExercise(userId: ownerId, exerciseId: created['id'].toString(), name: name);
      expect(renamed['name'], name);
    });

    test('someone else\'s exercise is NotFound even when the name collides with one of the caller\'s', () async {
      final taken = h.uniqueName('Collides');
      await h.db.createExercise(userId: ownerId, name: taken, category: 'Barbell', target: 'Chest');
      final theirs = await h.db.createExercise(
        userId: otherId,
        name: h.uniqueName('Foreign'),
        category: 'Barbell',
        target: 'Chest',
      );
      await expectLater(
        h.db.updateExercise(userId: ownerId, exerciseId: theirs['id'].toString(), name: taken),
        throwsA(isA<NotFound>()),
      );
    });

    test('a library exercise cannot be renamed (NotFound)', () async {
      final id = await h.seedGlobalExercise();
      await expectLater(
        h.db.updateExercise(userId: ownerId, exerciseId: id, name: h.uniqueName('Library')),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('setExerciseMedia', () {
    final asset = {'link': 'https://cdn.test/asset.mp4', 'width': 640, 'height': 480};
    final thumbnail = {'link': 'https://cdn.test/thumb.jpg', 'width': 160, 'height': 120};

    test('writes asset and thumbnail onto the global exercise matched by key', () async {
      final name = h.uniqueName('Media');
      final id = await h.seedGlobalExercise(name: name);

      await h.db.setExerciseMedia(key: DatabaseTestBase.slug(name), asset: asset, thumbnail: thumbnail);

      final row = findEx((await h.db.getExercises(ownerId))['exercises'] as List, id);
      expect(row!['asset'], asset);
      expect(row['thumbnail'], thumbnail);
    });

    test('throws NotFound when no global exercise has that key', () async {
      await expectLater(
        h.db.setExerciseMedia(key: DatabaseTestBase.slug(h.uniqueName('Missing')), asset: asset, thumbnail: thumbnail),
        throwsA(isA<NotFound>()),
      );
    });

    test('a user-owned exercise never matches: keys belong to globals only', () async {
      final name = h.uniqueName('UserOwnedMedia');
      await h.db.createExercise(userId: ownerId, name: name, category: 'Barbell', target: 'Chest');
      // Owned rows carry no key (and the query requires user_id IS NULL).
      await expectLater(
        h.db.setExerciseMedia(key: DatabaseTestBase.slug(name), asset: asset, thumbnail: thumbnail),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('moveExerciseHistory', () {
    /// A custom of [userId], by id; a barbell lift by default, like the
    /// library exercises it moves onto.
    Future<String> seedCustom(String userId, String name, {String category = 'Barbell'}) async {
      final row = await h.db.createExercise(
        userId: userId,
        name: h.uniqueName(name),
        category: category,
        target: 'Core',
      );
      return row['id'].toString();
    }

    /// A workout of [userId] logging [exerciseId] once; the workout exercise id.
    Future<String> seedLogged(String userId, String exerciseId) async {
      final workoutId = await h.seedWorkout(userId: userId);
      return h.insertId(
        'INSERT INTO workout_exercises (workout_id, exercise_id, exercise_order) VALUES (@w, @e::uuid, 0) RETURNING id',
        {'w': workoutId, 'e': exerciseId},
      );
    }

    /// A routine of [userId] holding [exerciseId]; the template id.
    Future<String> seedRoutine(String userId, String exerciseId) async {
      final templateId = await h.insertId(
        'INSERT INTO templates (user_id, name, order_index) VALUES (@u, @n, 0) RETURNING id',
        {'u': userId, 'n': h.uniqueName('Routine')},
      );
      await h.exec(
        'INSERT INTO template_exercises (template_id, exercise_id, exercise_order) VALUES (@t, @e::uuid, 0)',
        {'t': templateId, 'e': exerciseId},
      );
      return templateId;
    }

    Future<void> seedGoal(String userId, String exerciseId) => h.exec(
      "INSERT INTO goals (user_id, metric, exercise_id, stages) VALUES (@u, 'totalReps', @e::uuid, @s::jsonb)",
      {'u': userId, 'e': exerciseId, 's': '[{"id": "s1", "target": 100}]'},
    );

    Future<int> exerciseRows(String id) async {
      final rows = await h.exec('SELECT count(*) AS n FROM exercises WHERE id = @id::uuid', {'id': id});
      return rows.first.toColumnMap()['n'] as int;
    }

    Future<String?> exerciseOfWorkoutExercise(String weId) async {
      final rows = await h.exec('SELECT exercise_id FROM workout_exercises WHERE id = @id::uuid', {'id': weId});
      return rows.first.toColumnMap()['exercise_id']?.toString();
    }

    test('a custom moved onto a library exercise: every row re-keyed, counts reported, custom deleted', () async {
      final userId = await h.seedProfile();
      final source = await seedCustom(userId, 'Brzuszki');
      final target = await h.seedGlobalExercise();
      final we1 = await seedLogged(userId, source);
      final we2 = await seedLogged(userId, source);
      final templateId = await seedRoutine(userId, source);
      await h.exec(
        "INSERT INTO exercise_preferences (user_id, exercise_id, chart_type, rest_timer) VALUES (@u, @e::uuid, 'totalReps', 60)",
        {'u': userId, 'e': source},
      );
      await seedGoal(userId, source);
      final (program, _) = await h.db.createProgramOrExisting(
        userId: userId,
        program: Program(name: 'p', rules: {source: const AddWeight(step: 2.5)}),
        sessions: const [],
      );
      await h.db.createProgramBase(
        userId: userId,
        programId: program.id!,
        base: ProgramBase(exerciseId: source, value: 100, at: DateTime.utc(2026, 10, 1)),
      );

      final report = await h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: target, dryRun: false);

      final moved = await h.db.getProgram(userId: userId, programId: program.id!);
      expect(moved.rules.keys, [target]);
      expect((await h.db.getProgramBases(userId: userId, programId: program.id!)).single.exerciseId, target);
      expect(report.toMap(), {
        'sourceId': source,
        'targetId': target,
        'dryRun': false,
        'workoutExercises': 2,
        'templateExercises': 1,
        'preferences': 1,
        'preferencesDropped': 0,
        'chartPreferences': 1,
        'goals': 1,
        'programs': 1,
        'dayPlans': 0,
        'sourceDeleted': true,
      });
      expect(await exerciseRows(source), 0);
      expect(await exerciseOfWorkoutExercise(we1), target);
      expect(await exerciseOfWorkoutExercise(we2), target);
      final te = await h.exec('SELECT exercise_id FROM template_exercises WHERE template_id = @t::uuid', {
        't': templateId,
      });
      expect(te.first.toColumnMap()['exercise_id'].toString(), target);
      final pref = await h.exec('SELECT exercise_id, rest_timer FROM exercise_preferences WHERE user_id = @u', {
        'u': userId,
      });
      expect(pref.single.toColumnMap()['exercise_id'].toString(), target);
      expect(pref.single.toColumnMap()['rest_timer'], 60);
      final goals = await h.exec('SELECT exercise_id FROM goals WHERE user_id = @u', {'u': userId});
      expect(goals.single.toColumnMap()['exercise_id'].toString(), target);
    });

    test('a preference on both sides: the target\'s row is kept, the source\'s dropped', () async {
      final userId = await h.seedProfile();
      final source = await seedCustom(userId, 'Mine');
      final target = await h.seedGlobalExercise();
      await h.exec(
        "INSERT INTO exercise_preferences (user_id, exercise_id, chart_type, rest_timer) VALUES (@u, @s::uuid, 'totalReps', 60), (@u, @t::uuid, NULL, 120)",
        {'u': userId, 's': source, 't': target},
      );

      final report = await h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: target, dryRun: false);

      expect(report.preferences, 0);
      expect(report.preferencesDropped, 1);
      expect(report.chartPreferences, 0);
      expect(report.sourceDeleted, isTrue);
      final prefs = await h.exec(
        'SELECT exercise_id, chart_type, rest_timer FROM exercise_preferences WHERE user_id = @u',
        {'u': userId},
      );
      final kept = prefs.single.toColumnMap();
      expect(kept['exercise_id'].toString(), target);
      expect(kept['chart_type'], isNull);
      expect(kept['rest_timer'], 120);
    });

    test('a library source is re-keyed for the caller only and never deleted', () async {
      final userId = await h.seedProfile();
      final source = await h.seedGlobalExercise();
      final target = await h.seedGlobalExercise();
      final mine = await seedLogged(userId, source);
      final theirs = await seedLogged(otherId, source);

      final report = await h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: target, dryRun: false);

      expect(report.workoutExercises, 1);
      expect(report.sourceDeleted, isFalse);
      expect(await exerciseRows(source), 1);
      expect(await exerciseOfWorkoutExercise(mine), target);
      expect(await exerciseOfWorkoutExercise(theirs), source);
    });

    test('a dry run reports what the move would do and writes nothing', () async {
      final userId = await h.seedProfile();
      final source = await seedCustom(userId, 'Mine');
      final target = await h.seedGlobalExercise();
      final we = await seedLogged(userId, source);
      await seedRoutine(userId, source);
      await seedGoal(userId, source);

      final preview = await h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: target, dryRun: true);

      expect(preview.dryRun, isTrue);
      expect(preview.workoutExercises, 1);
      expect(preview.templateExercises, 1);
      expect(preview.goals, 1);
      expect(preview.sourceDeleted, isTrue);
      expect(await exerciseRows(source), 1);
      expect(await exerciseOfWorkoutExercise(we), source);

      // the move itself agrees with its preview — and, by deleting the custom,
      // keeps the routine from blocking the profile's cascade teardown
      final moved = await h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: target, dryRun: false);
      expect(moved.toMap()..remove('dryRun'), preview.toMap()..remove('dryRun'));
      expect(await exerciseRows(source), 0);
    });

    test('someone else\'s custom, as source or target, is NotFound(unknown_exercise) naming it', () async {
      final theirs = await seedCustom(otherId, 'Theirs');
      final mine = await seedCustom(ownerId, 'Mine');

      Matcher unknown(String id) => throwsA(
        isA<NotFound>().having((e) => e.code, 'code', 'unknown_exercise').having((e) => e.id, 'id', id),
      );

      await expectLater(
        h.db.moveExerciseHistory(userId: ownerId, sourceId: theirs, targetId: mine, dryRun: false),
        unknown(theirs),
      );
      await expectLater(
        h.db.moveExerciseHistory(userId: ownerId, sourceId: mine, targetId: theirs, dryRun: false),
        unknown(theirs),
      );
      expect(await exerciseRows(theirs), 1);
      expect(await exerciseRows(mine), 1);
    });

    test('the function\'s own source = target guard reads as BadRequest(same_exercise)', () async {
      final mine = await seedCustom(ownerId, 'Mine');

      await expectLater(
        h.db.moveExerciseHistory(userId: ownerId, sourceId: mine, targetId: mine, dryRun: false),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'same_exercise')),
      );
      expect(await exerciseRows(mine), 1);
    });

    test('a target whose sets cannot hold the source\'s is BadRequest(incompatible_exercise), dry or not', () async {
      final userId = await h.seedProfile();
      final source = await seedCustom(userId, 'Ab wheel', category: 'Reps Only');
      final ride = await seedCustom(userId, 'Ride', category: 'Cardio');

      for (final dryRun in [true, false]) {
        await expectLater(
          h.db.moveExerciseHistory(userId: userId, sourceId: source, targetId: ride, dryRun: dryRun),
          throwsA(
            isA<BadRequest>()
                .having((e) => e.code, 'code', 'incompatible_exercise')
                .having((e) => e.reason, 'reason', contains('Reps Only cannot move onto Cardio')),
          ),
        );
      }
      // a move would have deleted the custom source
      expect(await exerciseRows(source), 1);
    });

    test('the load-by-reps categories move onto one another, assisted body weight only onto its own', () async {
      final userId = await h.seedProfile();
      final dumbbell = await seedCustom(userId, 'Dumbbell press', category: 'Dumbbell');
      final machine = await seedCustom(userId, 'Machine press', category: 'Machine');
      final assisted = await seedCustom(userId, 'Assisted dip', category: 'Assisted Body Weight');
      final assistedToo = await seedCustom(userId, 'Assisted dip too', category: 'Assisted Body Weight');

      final moved = await h.db.moveExerciseHistory(userId: userId, sourceId: dumbbell, targetId: machine, dryRun: true);
      expect(moved.sourceDeleted, isTrue);
      await expectLater(
        h.db.moveExerciseHistory(userId: userId, sourceId: assisted, targetId: machine, dryRun: true),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'incompatible_exercise')),
      );
      await expectLater(
        h.db.moveExerciseHistory(userId: userId, sourceId: machine, targetId: assisted, dryRun: true),
        throwsA(isA<BadRequest>().having((e) => e.code, 'code', 'incompatible_exercise')),
      );
      final assistedMove = await h.db.moveExerciseHistory(
        userId: userId,
        sourceId: assisted,
        targetId: assistedToo,
        dryRun: true,
      );
      expect(assistedMove.sourceDeleted, isTrue);
    });
  });

  group('library search', () {
    test("the library's rows parse and match through aliases and the locale's glossary", () async {
      // a locale nothing serves, so its glossary can't collide with the synced ones
      const locale = 'zz';
      final word = h.uniqueName('Zork').split(' ').last;
      final id = await h.seedGlobalExercise(name: h.uniqueName('Glimmer Press'));
      await h.exec('UPDATE exercises SET aliases = @a WHERE id = @id::uuid', {
        'a': ['qx$word'],
        'id': id,
      });
      await h.exec('INSERT INTO search_glossaries (locale, terms) VALUES (@l, @t::jsonb)', {
        'l': locale,
        't': '{"gp$word": {"words": ["glimmer"]}}',
      });

      try {
        final library = await h.db.getExercises(ownerId, locale: locale);
        MeLibrarySearch search(String q) => MeLibrarySearch.fromLibrary(library, q, limit: 50);

        final byAlias = search('qx$word').results.where((r) => r.exercise.id == id).single;
        expect(byAlias.match, SearchMatch.vocabulary);
        final byGlossary = search('gp$word press').results.where((r) => r.exercise.id == id);
        expect(byGlossary, hasLength(1), reason: 'the glossary word stands for "glimmer"');
      } finally {
        await h.exec('DELETE FROM search_glossaries WHERE locale = @l', {'l': locale});
      }
    });
  });
}

class _Harness extends DatabaseTestBase;
