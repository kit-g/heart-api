@Tags(['db'])
library;

import 'package:heart/models/errors.dart';
import 'package:heart_models/heart_models.dart';
import 'package:test/test.dart';

import 'db_test_utility.dart';

/// Full integration coverage of the `ApiProfileService` query strings against a
/// live Postgres: account upsert/get, schedule/undo/delete of account deletion,
/// and avatar updates — plus the NotFound and no-op branches the SQL encodes.
///
/// Tagged `db` — skipped by the default `dart test`. Run with:
///   dart test --run-skipped -t db
void main() {
  final h = _Harness();

  /// Upserts a fresh profile through the service, tracking it for cascade
  /// cleanup (it's created via the service, not [seedProfile]).
  Future<User> upsertNew(User user) async {
    h.trackProfile(user.id);
    return h.db.upsertProfile(user);
  }

  setUpAll(h.setupDatabase);
  tearDownAll(h.teardownDatabase);

  group('upsertProfile', () {
    test('inserts a new profile and returns the persisted user', () async {
      final id = h.uid('user');
      final user = User(
        id: id,
        email: '$id@test.local',
        displayName: 'Original Name',
        avatar: 'https://cdn.test/a.png',
        settings: const Settings(themeMode: 'dark', accentColor: '#ff0000'),
      );

      final saved = await upsertNew(user);

      expect(saved.id, id);
      expect(saved.email, '$id@test.local');
      expect(saved.displayName, 'Original Name');
      expect(saved.remoteAvatar, 'https://cdn.test/a.png');
      expect(saved.settings.themeMode, 'dark');
      expect(saved.settings.accentColor, '#ff0000');
      expect(saved.scheduledForDeletionAt, isNull);
    });

    test('upserting the same id updates in place rather than duplicating', () async {
      final id = h.uid('user');
      await upsertNew(User(id: id, email: '$id@test.local', displayName: 'First'));

      final updated = await h.db.upsertProfile(
        User(
          id: id,
          email: 'changed-$id@test.local',
          displayName: 'Second',
          avatar: 'https://cdn.test/new.png',
          settings: const Settings(themeMode: 'light'),
        ),
      );

      // The row reflects the second write...
      expect(updated.displayName, 'Second');
      expect(updated.email, 'changed-$id@test.local');
      expect(updated.remoteAvatar, 'https://cdn.test/new.png');
      expect(updated.settings.themeMode, 'light');

      // ...and there is still exactly one row for this id.
      final rows = await h.exec('SELECT id FROM profiles WHERE id = @id', {'id': id});
      expect(rows, hasLength(1));
    });

    // The app upserts on every sign-in with an empty Settings(), so a replace
    // would wipe what other devices wrote.
    test('an upsert with empty settings keeps the stored ones', () async {
      final id = h.uid('user');
      await upsertNew(
        User(
          id: id,
          email: '$id@test.local',
          displayName: 'Merge',
          settings: const Settings(themeMode: 'dark', extra: {'a': 1}),
        ),
      );

      final saved = await h.db.upsertProfile(User(id: id, email: '$id@test.local', displayName: 'Merge'));

      expect(saved.settings.themeMode, 'dark');
      expect(saved.settings.extra, {'a': 1});

      final row = (await h.exec('SELECT settings FROM profiles WHERE id = @id', {'id': id})).first.toColumnMap();
      expect(row['settings'], {'themeMode': 'dark', 'a': 1});
    });

    test('settings merge shallowly: sent keys win, a sent map replaces the stored one whole', () async {
      final id = h.uid('user');
      await upsertNew(
        User(
          id: id,
          email: '$id@test.local',
          displayName: 'Merge',
          settings: const Settings(
            themeMode: 'dark',
            accentColor: '#ff0000',
            extra: {
              'features': {'x': true, 'y': false},
            },
          ),
        ),
      );

      final saved = await h.db.upsertProfile(
        User(
          id: id,
          email: '$id@test.local',
          displayName: 'Merge',
          settings: const Settings(
            themeMode: 'light',
            extra: {
              'features': {'y': true},
            },
          ),
        ),
      );

      expect(saved.settings.themeMode, 'light');
      expect(saved.settings.accentColor, '#ff0000');
      expect(saved.settings.extra['features'], {'y': true});
    });
  });

  group('scheduleAccountDeletion', () {
    test('sets the schedule ARN and scheduled timestamp', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Sched'),
      ).then((u) => u.id);
      final when = DateTime.utc(2026, 8, 1, 12);

      final scheduled = await h.db.scheduleAccountDeletion(
        userId: id,
        scheduleArn: 'arn:aws:scheduler:del-$id',
        scheduledAt: when,
      );

      // the caller learns the deadline from the same round trip that set it
      expect(scheduled.id, id);
      expect(scheduled.scheduledForDeletionAt?.toUtc(), when);

      final row = (await h.exec(
        'SELECT account_deletion_schedule, scheduled_for_deletion_at FROM profiles WHERE id = @id',
        {'id': id},
      )).first.toColumnMap();
      expect(row['account_deletion_schedule'], 'arn:aws:scheduler:del-$id');
      expect((row['scheduled_for_deletion_at'] as DateTime).toUtc(), when);
    });

    test('null arguments coalesce to the existing values (no clobbering)', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Sched'),
      ).then((u) => u.id);
      final when = DateTime.utc(2026, 8, 2, 9);
      await h.db.scheduleAccountDeletion(userId: id, scheduleArn: 'arn:keep-$id', scheduledAt: when);

      // A second call with nulls must leave the previously-set values intact.
      await h.db.scheduleAccountDeletion(userId: id);

      final row = (await h.exec(
        'SELECT account_deletion_schedule, scheduled_for_deletion_at FROM profiles WHERE id = @id',
        {'id': id},
      )).first.toColumnMap();
      expect(row['account_deletion_schedule'], 'arn:keep-$id');
      expect((row['scheduled_for_deletion_at'] as DateTime).toUtc(), when);
    });

    test('stores the Apple grant alongside the schedule', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Apple'),
      ).then((u) => u.id);

      await h.db.scheduleAccountDeletion(
        userId: id,
        scheduleArn: 'arn:apple-$id',
        scheduledAt: DateTime.utc(2026, 8, 4, 8),
        appleGrant: (refreshToken: 'r-token', clientId: 'me.heart-of.ios'),
      );

      expect(await h.db.getAppleGrant(userId: id), (refreshToken: 'r-token', clientId: 'me.heart-of.ios'));
    });

    test('a grant survives a later call that carries none', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Apple'),
      ).then((u) => u.id);
      await h.db.scheduleAccountDeletion(
        userId: id,
        appleGrant: (refreshToken: 'r-keep', clientId: 'me.heart-of.ios'),
      );

      await h.db.scheduleAccountDeletion(userId: id, scheduleArn: 'arn:later-$id');

      expect((await h.db.getAppleGrant(userId: id))?.refreshToken, 'r-keep');
    });

    test('throws NotFound when the user does not exist', () async {
      // The UPDATE matches nothing, so RETURNING yields no row — the same
      // shape undoAccountDeletion has always had.
      await expectLater(
        h.db.scheduleAccountDeletion(userId: h.uid('ghost'), scheduleArn: 'arn:none'),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('getAppleGrant', () {
    test('is null for an account that never signed in with Apple', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Google'),
      ).then((u) => u.id);
      await h.db.scheduleAccountDeletion(userId: id, scheduleArn: 'arn:google-$id');

      expect(await h.db.getAppleGrant(userId: id), isNull);
    });

    test('is null for a profile that is already gone', () async {
      expect(await h.db.getAppleGrant(userId: h.uid('ghost')), isNull);
    });

    // Neither half is usable without the other, so a row carrying only one
    // reads as nothing to revoke rather than as half a grant.
    test('is null when only the client id survived', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Half'),
      ).then((u) => u.id);
      await h.exec(
        'UPDATE profiles SET apple_client_id = @client WHERE id = @id',
        {'id': id, 'client': 'me.heart-of.ios'},
      );

      expect(await h.db.getAppleGrant(userId: id), isNull);
    });
  });

  group('undoAccountDeletion', () {
    test('clears the schedule fields and returns the user', () async {
      final id = await upsertNew(User(id: h.uid('user'), email: 'x@test.local', displayName: 'Undo')).then((u) => u.id);
      await h.db.scheduleAccountDeletion(
        userId: id,
        scheduleArn: 'arn:undo-$id',
        scheduledAt: DateTime.utc(2026, 8, 3, 10),
      );

      final restored = await h.db.undoAccountDeletion(userId: id);

      expect(restored.id, id);
      expect(restored.scheduledForDeletionAt, isNull);

      final row = (await h.exec(
        'SELECT account_deletion_schedule, scheduled_for_deletion_at FROM profiles WHERE id = @id',
        {'id': id},
      )).first.toColumnMap();
      expect(row['account_deletion_schedule'], isNull);
      expect(row['scheduled_for_deletion_at'], isNull);
    });

    test('drops the Apple grant — nothing was revoked and nothing needs it', () async {
      final id = await upsertNew(User(id: h.uid('user'), email: 'x@test.local', displayName: 'Undo')).then((u) => u.id);
      await h.db.scheduleAccountDeletion(
        userId: id,
        scheduleArn: 'arn:undo-apple-$id',
        scheduledAt: DateTime.utc(2026, 8, 3, 10),
        appleGrant: (refreshToken: 'r-token', clientId: 'me.heart-of.ios'),
      );

      await h.db.undoAccountDeletion(userId: id);

      expect(await h.db.getAppleGrant(userId: id), isNull);
    });

    test('throws NotFound when the user does not exist', () async {
      await expectLater(
        h.db.undoAccountDeletion(userId: h.uid('ghost')),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('updateAvatarUrl', () {
    test('updates the avatar and returns the user', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Avatar', avatar: 'https://cdn.test/old.png'),
      ).then((u) => u.id);

      final updated = await h.db.updateAvatarUrl(userId: id, avatarUrl: 'https://cdn.test/updated.png');

      expect(updated.id, id);
      expect(updated.remoteAvatar, 'https://cdn.test/updated.png');
    });

    test('clears the avatar when passed null', () async {
      final id = await upsertNew(
        User(id: h.uid('user'), email: 'x@test.local', displayName: 'Avatar', avatar: 'https://cdn.test/old.png'),
      ).then((u) => u.id);

      final updated = await h.db.updateAvatarUrl(userId: id, avatarUrl: null);

      expect(updated.remoteAvatar, isNull);
    });

    test('throws NotFound when the user does not exist', () async {
      await expectLater(
        h.db.updateAvatarUrl(userId: h.uid('ghost'), avatarUrl: 'https://cdn.test/x.png'),
        throwsA(isA<NotFound>()),
      );
    });
  });

  group('getAccountSummary', () {
    test('reports zero for every collection on an account that owns nothing', () async {
      final id = await h.seedProfile();

      final summary = await h.db.getAccountSummary(id);

      // Every collection is present and zero — an absent key would mean "this
      // server has no such collection", which is a different claim.
      expect(summary.collections.keys, unorderedEquals(ExportableCollection.values));
      expect(summary.total, 0);
      for (final collection in ExportableCollection.values) {
        expect(summary[collection].count, 0, reason: '${collection.name} should be empty');
        expect(summary[collection].latestId, isNull, reason: '${collection.name} should have no latest id');
      }
    });

    test('is zeroes, not a NotFound, for an id with no profile row', () async {
      final summary = await h.db.getAccountSummary(h.uid('ghost'));

      expect(summary.total, 0);
    });

    test('counts every collection the account owns, and only that account’s', () async {
      final id = await h.seedProfile();
      final other = await h.seedProfile();
      final globalExercise = await h.seedGlobalExercise();

      // Two workouts for the owner, one for the stranger; a global exercise is
      // nobody's custom, so neither account may count it.
      await h.seedWorkout(userId: id);
      final newestWorkout = await h.seedWorkout(userId: id, withExercise: true);
      await h.seedWorkout(userId: other);

      final customExercise = await h.insertId(
        'INSERT INTO exercises (name, category, target, user_id) VALUES (@n, @c, @t, @u) RETURNING id',
        {'n': h.uniqueName('Custom'), 'c': 'Barbell', 't': 'Chest', 'u': id},
      );
      await h.exec(
        'INSERT INTO exercise_preferences (user_id, exercise_id, unit_system) VALUES (@u, @e::uuid, @s)',
        {'u': id, 'e': globalExercise, 's': 'metric'},
      );
      final folder = await h.insertId(
        'INSERT INTO template_folders (user_id, name) VALUES (@u, @n) RETURNING id',
        {'u': id, 'n': h.uniqueName('Folder')},
      );
      await h.insertId(
        'INSERT INTO templates (user_id, name, folder_id) VALUES (@u, @n, @f::uuid) RETURNING id',
        {'u': id, 'n': h.uniqueName('Template'), 'f': folder},
      );
      await h.exec(
        'INSERT INTO goals (user_id, metric, stages) VALUES (@u, @m, @s::jsonb)',
        {'u': id, 'm': 'workouts', 's': '[{"target": 3}]'},
      );
      await h.exec(
        'INSERT INTO workout_images (workout_id, user_id, key) VALUES (@w::uuid, @u, @k)',
        {'w': newestWorkout, 'u': id, 'k': 'images/${h.uid('img')}'},
      );
      await h.exec(
        'INSERT INTO comments (author_id, body, workout_id) VALUES (@a, @b, @w::uuid)',
        {'a': id, 'b': 'good session', 'w': newestWorkout},
      );
      await h.seedConnection(initiator: id, target: other);

      final summary = await h.db.getAccountSummary(id);

      expect(summary[ExportableCollection.workouts].count, 2);
      expect(summary[ExportableCollection.customExercises].count, 1);
      expect(summary[ExportableCollection.exercisePreferences].count, 1);
      expect(summary[ExportableCollection.templateFolders].count, 1);
      expect(summary[ExportableCollection.templates].count, 1);
      expect(summary[ExportableCollection.goals].count, 1);
      expect(summary[ExportableCollection.workoutImages].count, 1);
      expect(summary[ExportableCollection.comments].count, 1);
      expect(summary[ExportableCollection.connections].count, 1);
      // No share was made; the coach side is the only one counted.
      expect(summary[ExportableCollection.templateShares].count, 0);

      // latestId is the newest row — uuid v7, so the second workout wins.
      expect(summary[ExportableCollection.workouts].latestId, newestWorkout);
      expect(summary[ExportableCollection.customExercises].latestId, customExercise);
      expect(summary[ExportableCollection.templateFolders].latestId, folder);

      // Connections are keyed by (initiator, target, domain) and have no id.
      expect(summary[ExportableCollection.connections].latestId, isNull);

      // The stranger sees only their own row, through the same query.
      final theirs = await h.db.getAccountSummary(other);
      expect(theirs[ExportableCollection.workouts].count, 1);
      expect(theirs[ExportableCollection.customExercises].count, 0);
      // The connection is counted from both ends — it belongs to both accounts.
      expect(theirs[ExportableCollection.connections].count, 1);
    });
  });

  group('deleteAccount', () {
    test('removes the profile row', () async {
      // Seeded via the harness so cleanup is a harmless no-op after this delete.
      final id = await h.seedProfile();

      await h.db.deleteAccount(userId: id);

      final rows = await h.exec('SELECT id FROM profiles WHERE id = @id', {'id': id});
      expect(rows, isEmpty);
    });

    test('is a no-op for an unknown user id', () async {
      await expectLater(h.db.deleteAccount(userId: h.uid('ghost')), completes);
    });

    test('takes an account that trained and planned its own exercise', () async {
      final id = await h.seedProfile();
      final exercise = await h.insertId(
        "INSERT INTO exercises (name, category, target, user_id) VALUES (@n, 'Barbell', 'Chest', @u) RETURNING id",
        {'n': h.uniqueName('Own press'), 'u': id},
      );
      final workout = await h.seedWorkout(userId: id);
      await h.exec(
        'INSERT INTO workout_exercises (workout_id, exercise_id, exercise_order) VALUES (@w::uuid, @e::uuid, 0)',
        {'w': workout, 'e': exercise},
      );
      final template = await h.insertId(
        "INSERT INTO templates (user_id, name) VALUES (@u, 'Push') RETURNING id",
        {'u': id},
      );
      await h.exec(
        'INSERT INTO template_exercises (template_id, exercise_id, exercise_order) VALUES (@t::uuid, @e::uuid, 0)',
        {'t': template, 'e': exercise},
      );

      await h.db.deleteAccount(userId: id);

      expect(await h.exec('SELECT 1 FROM profiles WHERE id = @u', {'u': id}), isEmpty);
      expect(await h.exec('SELECT 1 FROM exercises WHERE id = @e::uuid', {'e': exercise}), isEmpty);
      expect(await h.exec('SELECT 1 FROM workouts WHERE id = @w::uuid', {'w': workout}), isEmpty);
      expect(await h.exec('SELECT 1 FROM templates WHERE id = @t::uuid', {'t': template}), isEmpty);
    });
  });

  group('getProfile', () {
    test('reads the stored profile, settings included', () async {
      final id = await h.seedProfile();
      await h.exec(
        """UPDATE profiles SET username = 'Sam', settings = '{"unitSystem": "imperial"}'::jsonb WHERE id = @id""",
        {'id': id},
      );

      final user = await h.db.getProfile(id);

      expect(user?.id, id);
      expect(user?.displayName, 'Sam');
      expect(user?.settings.unitSystem, MeasurementUnit.imperial);
    });

    test('is null for an account with no profile', () async {
      expect(await h.db.getProfile('no-such-${h.token}'), isNull);
    });
  });

  test('every write answers the account as a read does, entitlements included', () async {
    final id = await h.seedProfile();
    await h.exec("INSERT INTO entitlements (user_id, entitlement) VALUES (@id, 'coach')", {'id': id});

    final answers = [
      await h.db.scheduleAccountDeletion(userId: id, scheduleArn: 'arn:x', scheduledAt: DateTime.utc(2026, 8, 3)),
      await h.db.undoAccountDeletion(userId: id),
      await h.db.updateAvatarUrl(userId: id, avatarUrl: null),
    ];
    for (final user in answers) {
      expect(user.entitlements, ['coach']);
    }
  });

  group('getOverdueDeletions', () {
    Future<String> scheduled(Duration ago) async {
      final id = await upsertNew(User(id: h.uid('user'), email: 'x@test.local', displayName: 'Due')).then((u) => u.id);
      await h.db.scheduleAccountDeletion(userId: id, scheduledAt: DateTime.now().toUtc().subtract(ago));
      return id;
    }

    test('lists accounts past their date by more than the grace, longest overdue first', () async {
      const grace = Duration(hours: 1);
      final days = await scheduled(const Duration(days: 3));
      final hours = await scheduled(const Duration(hours: 2));
      final fresh = await scheduled(const Duration(minutes: 10));
      final later = await scheduled(const Duration(days: -5));
      final never = await upsertNew(User(id: h.uid('user'), email: 'x@test.local', displayName: 'Stays'))
          .then((u) => u.id);

      // other tests' accounts may be overdue too; these are told apart by id
      final mine = {days, hours, fresh, later, never};
      final overdue = (await h.db.getOverdueDeletions(grace: grace, limit: 1000)).where(mine.contains).toList();
      expect(overdue, [days, hours]);
      expect(await h.db.getOverdueDeletions(grace: grace, limit: 1), hasLength(1));
    });

    test('deleteOverdueAccount deletes only while the date stands and has passed', () async {
      final due = await scheduled(const Duration(days: 3));
      final later = await scheduled(const Duration(days: -5));
      final undone = await scheduled(const Duration(days: 3));
      await h.db.undoAccountDeletion(userId: undone);

      expect(await h.db.deleteOverdueAccount(userId: later), isFalse);
      expect(await h.db.deleteOverdueAccount(userId: undone), isFalse, reason: 'called off');
      expect(await h.db.getProfile(later), isNotNull);
      expect(await h.db.getProfile(undone), isNotNull);

      expect(await h.db.deleteOverdueAccount(userId: due), isTrue);
      expect(await h.db.getProfile(due), isNull);
      expect(await h.db.deleteOverdueAccount(userId: due), isFalse, reason: 'already gone');
    });
  });
}

class _Harness extends DatabaseTestBase;
