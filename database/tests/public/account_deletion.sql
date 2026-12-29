-- Deleting an account, as a schema invariant, in two parts.
--
-- By structure, for every table there is or will be: a text column named for a
-- person (user_id, coach_id, logged_by, …) is in a foreign key that deletes or
-- clears it, to profiles or to a row that goes with a profile, unless it is listed
-- here as keeping the id on purpose. A new table that holds a person's id out of a
-- cascade's reach fails this, with nothing seeded in it. It goes by the column's
-- name, so a person held under a name not in the pattern, or inside an array or a
-- document, is not seen.
--
-- By example: an account that owns a bit of everything is deleted, and its id is
-- then looked for in every text column of every table. That covers only what the
-- example seeds, and what triggers copy from it.
--
-- Two tables keep a person's id on purpose and are named where they are let off: a
-- report, until its deadline, and the workout archive, which keeps every deleted
-- workout whole for analytics, the ones that went with an account included.
BEGIN;

CREATE OR REPLACE FUNCTION test__every_column_naming_a_person_goes_with_them() RETURNS SETOF TEXT AS
$$
BEGIN
    RETURN NEXT is_empty(
            $q$
            SELECT c.table_schema || '.' || c.table_name || '.' || c.column_name
            FROM information_schema.columns c
            JOIN information_schema.tables t USING (table_schema, table_name)
            WHERE c.table_schema NOT IN ('pg_catalog', 'information_schema')
              AND t.table_type = 'BASE TABLE'
              AND c.data_type = 'text'
              AND (
                c.column_name ~ '(^|_)(user|profile|person|coach|student|author|actor|owner|sender|inviter|initiator|target|blocker|blocked|giver|claimer|reporter|reported)_id$'
                OR c.column_name ~ '_by$'
                OR c.column_name IN ('person_a', 'person_b')
              )
              -- a report stays until its deadline, by plain id; the workout archive keeps
              -- every deleted workout, under the id of whoever trained it
              AND (c.table_schema, c.table_name, c.column_name) NOT IN (
                ('public', 'reports', 'reporter_id'),
                ('public', 'reports', 'reported_id'),
                ('archive', 'deleted_workouts', 'user_id')
              )
              AND NOT EXISTS (
                SELECT 1
                FROM pg_constraint k
                JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = ANY (k.conkey)
                WHERE k.contype = 'f'
                  AND k.conrelid = format('%I.%I', c.table_schema, c.table_name)::regclass
                  AND a.attname = c.column_name
                  AND k.confdeltype IN ('c', 'n')
              )
            ORDER BY 1
            $q$,
            'every text column named for a person is in a foreign key that deletes or clears it'
        );
END
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION test__an_account_with_its_own_exercises_is_deleted_whole() RETURNS SETOF TEXT AS
$$
DECLARE
    _user_id     TEXT := create_test_profile();
    _exercise_id UUID := create_test_exercise('Own press', 'Barbell', 'Chest', _user_id);
    _workout_id  UUID := create_test_workout(_user_id => _user_id, _name => 'went with the account');
    _gone_id     UUID := create_test_workout(_user_id => _user_id, _name => 'deleted earlier');
    _template_id UUID := create_test_template(_user_id => _user_id);
    _we_id       UUID;
    _coach_id    TEXT := create_test_profile();
    _connection  UUID;
    _column      RECORD;
    _held        BIGINT;
    _left        TEXT[] := '{}';
BEGIN
    _we_id := create_test_workout_exercise(_workout_id, _exercise_id, 0);
    PERFORM create_test_exercise_set(_we_id, 0, 100, 5);
    PERFORM create_test_template_exercise(_template_id, _exercise_id, 0);
    INSERT INTO programs (user_id, name) VALUES (_user_id, 'a plan');
    INSERT INTO skips (user_id, at) VALUES (_user_id, now());
    INSERT INTO day_plans (id, user_id, day, template, updated_at) VALUES (uuidv7(), _user_id, '2026-12-31', '{}', now());
    INSERT INTO sealed_entries (id, user_id, content, updated_at) VALUES (uuidv7(), _user_id, repeat('A', 512), now());
    INSERT INTO connections (initiator_id, target_id, initiator_role, target_role, domain, status)
    VALUES (_coach_id, _user_id, 'COACH', 'STUDENT', 'fitness', 'active')
    RETURNING id INTO _connection;
    INSERT INTO check_ins (id, connection_id, client_id, content, sent_at, updated_at)
    VALUES (uuidv7(), _connection, _user_id, repeat('A', 512), now(), now());

    DELETE FROM workouts WHERE id = _gone_id;
    RETURN NEXT is(
            (SELECT count(*) FROM archive.deleted_workouts WHERE user_id = _user_id),
            1::bigint,
            'a workout its owner deleted is in the archive while the account lives'
        );

    RETURN NEXT lives_ok(
            format('DELETE FROM profiles WHERE id = %L', _user_id),
            'the account goes, its own exercise in a workout and a template notwithstanding'
        );
    -- what deleting a profile leaves for commit is checked now
    RETURN NEXT lives_ok(
            'SET CONSTRAINTS ALL IMMEDIATE',
            'and nothing is left pointing at an exercise that went with it'
        );

    FOR _column IN
        SELECT c.table_schema, c.table_name, c.column_name
        FROM information_schema.columns c
        JOIN information_schema.tables t USING (table_schema, table_name)
        WHERE c.table_schema IN ('public', 'archive')
          AND t.table_type = 'BASE TABLE'
          AND c.data_type = 'text'
          AND (c.table_schema, c.table_name) <> ('archive', 'deleted_workouts')
        ORDER BY 1, 2, 3
    LOOP
        EXECUTE format(
                'SELECT count(*) FROM %I.%I WHERE %I = %L',
                _column.table_schema, _column.table_name, _column.column_name, _user_id
            ) INTO _held;
        IF _held > 0 THEN
            _left := _left || format('%s.%s.%s', _column.table_schema, _column.table_name, _column.column_name);
        END IF;
    END LOOP;
    RETURN NEXT is(
            _left, '{}'::text[],
            'no text column of any table but the workout archive holds the deleted account'
        );

    RETURN NEXT is(
            (SELECT count(*) FROM archive.deleted_workouts WHERE id IN (_workout_id, _gone_id)),
            2::bigint,
            'the archive keeps both the workout deleted earlier and the one that went with the account'
        );
    RETURN NEXT is((SELECT count(*) FROM exercises WHERE id = _exercise_id), 0::bigint, 'its exercise went too');
END
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION test__an_exercise_with_history_is_not_deleted_alone() RETURNS SETOF TEXT AS
$$
DECLARE
    _user_id     TEXT := create_test_profile();
    _trained     UUID := create_test_exercise('Trained', 'Barbell', 'Chest', _user_id);
    _planned     UUID := create_test_exercise('Planned', 'Barbell', 'Chest', _user_id);
    _unused      UUID := create_test_exercise('Unused', 'Barbell', 'Chest', _user_id);
BEGIN
    PERFORM create_test_workout_exercise(create_test_workout(_user_id => _user_id), _trained, 0);
    PERFORM create_test_template_exercise(create_test_template(_user_id => _user_id), _planned, 0);

    RETURN NEXT throws_ok(
            format('DELETE FROM exercises WHERE id = %L', _trained),
            '23503', NULL, 'an exercise someone trained stays'
        );
    RETURN NEXT throws_ok(
            format('DELETE FROM exercises WHERE id = %L', _planned),
            '23503', NULL, 'an exercise a template holds stays'
        );
    RETURN NEXT lives_ok(format('DELETE FROM exercises WHERE id = %L', _unused), 'one nothing holds goes');
END
$$ LANGUAGE plpgsql;

SELECT * FROM runtests();

ROLLBACK;
