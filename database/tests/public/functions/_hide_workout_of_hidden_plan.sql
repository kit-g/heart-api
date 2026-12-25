-- A hidden plan makes a hidden workout, whichever arrives first, and a plan that
-- isn't hidden, or someone else's, hides nothing.

BEGIN;

CREATE OR REPLACE FUNCTION test__hide_workout_signatures() RETURNS SETOF TEXT AS
$$
BEGIN
    RETURN NEXT has_function('public'::name, '_hide_workout_of_hidden_plan'::name, ARRAY []::name[]);
    RETURN NEXT has_function('public'::name, '_hide_workout_by_its_plan'::name, ARRAY []::name[]);
    RETURN NEXT has_trigger('public'::name, 'day_plans'::name, 'day_plans_hide_workout'::name);
    RETURN NEXT has_function('public'::name, '_lock_planned_workout'::name, ARRAY ['uuid']);
    RETURN NEXT has_trigger('public'::name, 'day_plans'::name, 'day_plans_hide_started_workout'::name);
    RETURN NEXT has_trigger('public'::name, 'workouts'::name, 'workouts_hide_by_plan'::name);
END
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION test__a_hidden_plan_hides_its_workout() RETURNS SETOF TEXT AS
$$
DECLARE
    _user_id  TEXT;
    _other_id TEXT;
    _first    UUID;
    _shown    UUID;
    _later    UUID := uuidv7();
    _foreign  UUID;
BEGIN
    _user_id  := create_test_profile();
    _other_id := create_test_profile();
    _first    := create_test_workout(_user_id => _user_id, _name => 'here already');
    _shown    := create_test_workout(_user_id => _user_id, _name => 'from a plan not hidden');
    _foreign  := create_test_workout(_user_id => _other_id, _name => 'someone else''s');

    RETURN NEXT is(
            (SELECT count(*) FROM workouts WHERE user_id IN (_user_id, _other_id) AND hidden_at IS NOT NULL),
            0::bigint, 'nothing is hidden yet'
        );

    INSERT INTO day_plans (id, user_id, day, template, updated_at, removed_at, hidden_at, workout_id)
    VALUES (uuidv7(), _user_id, '2026-12-31', '{}', now(), now(), now(), _first),
           (uuidv7(), _user_id, '2026-12-31', '{}', now(), now(), NULL, _shown),
           (uuidv7(), _user_id, '2026-12-31', '{}', now(), now(), now(), _later),
           (uuidv7(), _user_id, '2026-12-31', '{}', now(), now(), now(), _foreign);
    INSERT INTO workouts (id, user_id, name, started_at) VALUES (_later, _user_id, 'arrives later', now());

    RETURN NEXT isnt((SELECT hidden_at FROM workouts WHERE id = _first), NULL, 'one here already is hidden');
    RETURN NEXT isnt((SELECT hidden_at FROM workouts WHERE id = _later), NULL, 'and so is one that arrives later');
    RETURN NEXT is((SELECT hidden_at FROM workouts WHERE id = _shown), NULL, 'a plan not hidden hides nothing');
    UPDATE workouts SET hidden_at = NULL WHERE id = _first;
    UPDATE day_plans SET workout_id = workout_id, updated_at = now() WHERE workout_id = _first;
    RETURN NEXT is((SELECT hidden_at FROM workouts WHERE id = _first), NULL, 'one shown since stays shown');
    RETURN NEXT is((SELECT hidden_at FROM workouts WHERE id = _foreign), NULL, 'nor does a plan reach another''s workout');
END
$$ LANGUAGE plpgsql;

SELECT * FROM runtests();

ROLLBACK;
