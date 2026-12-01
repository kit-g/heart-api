BEGIN;

CREATE OR REPLACE FUNCTION test__defer_exercise_checks_signature() RETURNS SETOF TEXT AS
$$
BEGIN
    RETURN NEXT has_function('public'::name, '_defer_exercise_checks'::name);
    RETURN NEXT function_returns('public'::name, '_defer_exercise_checks'::name, 'trigger');
    RETURN NEXT function_lang_is('public'::name, '_defer_exercise_checks'::name, 'plpgsql'::name);
    RETURN NEXT trigger_is(
            'public'::name, 'profiles'::name,
            'profiles_defer_exercise_checks'::name,
            'public'::name, '_defer_exercise_checks'::name
        );
END
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION test__defer_exercise_checks_lets_profiles_go_together() RETURNS SETOF TEXT AS
$$
DECLARE
    _first  TEXT := create_test_profile();
    _second TEXT := create_test_profile();
BEGIN
    PERFORM create_test_workout_exercise(
            create_test_workout(_user_id => _first), create_test_exercise('One', 'Barbell', 'Chest', _first), 0
        );
    PERFORM create_test_template_exercise(
            create_test_template(_user_id => _second), create_test_exercise('Two', 'Barbell', 'Chest', _second), 0
        );

    RETURN NEXT lives_ok(
            format('DELETE FROM profiles WHERE id IN (%L, %L)', _first, _second),
            'two profiles go in one statement, each holding its own exercise'
        );
    -- the checks left for commit, run now
    RETURN NEXT lives_ok('SET CONSTRAINTS ALL IMMEDIATE', 'and nothing is left pointing at an exercise that went');
    RETURN NEXT is(
            (SELECT count(*) FROM exercises WHERE user_id IN (_first, _second)), 0::bigint, 'their exercises went'
        );
END
$$ LANGUAGE plpgsql;

-- The check is put off, not dropped: an exercise somebody else still holds stops
-- the delete when the transaction commits.
CREATE OR REPLACE FUNCTION test__defer_exercise_checks_still_refuses_at_commit() RETURNS SETOF TEXT AS
$$
DECLARE
    _going   TEXT := create_test_profile();
    _staying TEXT := create_test_profile();
    _shared  UUID := create_test_exercise('Lent out', 'Barbell', 'Chest', _going);
BEGIN
    PERFORM create_test_workout_exercise(create_test_workout(_user_id => _staying), _shared, 0);

    RETURN NEXT lives_ok(
            format('DELETE FROM profiles WHERE id = %L', _going),
            'the statement goes through with someone else still holding the exercise'
        );
    RETURN NEXT throws_ok(
            'SET CONSTRAINTS ALL IMMEDIATE',
            '23503', NULL, 'and is refused when the checks run, as at commit'
        );
END
$$ LANGUAGE plpgsql;

SELECT * FROM runtests();

ROLLBACK;
