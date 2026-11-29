-- Deleting an account takes everything it owns. An account's own exercises stopped
-- the delete outright, once a workout or a template of that account held one.
--
-- The workout archive is not touched: it keeps every deleted workout whole, the
-- ones that go with an account included.

SET LOCAL lock_timeout = '5s';

-- Deleting a profile leaves whether its exercises are still held to be checked at
-- commit (the keys this names are changed below, to allow it).
CREATE OR REPLACE FUNCTION _defer_exercise_checks() RETURNS trigger
    LANGUAGE plpgsql
AS
$$
BEGIN
    SET CONSTRAINTS public.workout_exercises_exercise_id_fkey, public.template_exercises_exercise_id_fkey DEFERRED;
    RETURN NULL;
END
$$;

COMMENT ON FUNCTION _defer_exercise_checks() IS
    'BEFORE DELETE on profiles: leaves whether an exercise is still held to be checked at commit, when the profile''s workouts and templates have gone with it, whatever order the cascade took';

DROP TRIGGER IF EXISTS profiles_defer_exercise_checks ON profiles;
CREATE TRIGGER profiles_defer_exercise_checks
    BEFORE DELETE
    ON profiles
    FOR EACH STATEMENT
EXECUTE FUNCTION _defer_exercise_checks();

COMMENT ON TRIGGER profiles_defer_exercise_checks ON profiles IS
    'Once a statement, ahead of the cascade, whose order nothing fixes';

-- An exercise that a workout or a template holds is not deleted, and a profile's
-- exercises go with it. Those two met when a profile was deleted: the cascade may
-- reach its exercises before its workouts and templates, and RESTRICT refused there
-- and then. The check now waits when asked to, and deleting a profile asks: by
-- commit the same delete has taken the workouts and templates too. Everywhere else
-- it is checked when the statement ends, so an exercise deleted on its own is
-- refused as before.
--
-- These come last: swapping a key locks its table and the one it points at against
-- everything, reads included, until the migration commits, so nothing else is waited
-- for while they are held.
ALTER TABLE IF EXISTS workout_exercises
    DROP CONSTRAINT IF EXISTS workout_exercises_exercise_id_fkey,
    ADD CONSTRAINT workout_exercises_exercise_id_fkey
        FOREIGN KEY (exercise_id) REFERENCES exercises (id) DEFERRABLE INITIALLY IMMEDIATE;

ALTER TABLE IF EXISTS template_exercises
    DROP CONSTRAINT IF EXISTS template_exercises_exercise_id_fkey,
    ADD CONSTRAINT template_exercises_exercise_id_fkey
        FOREIGN KEY (exercise_id) REFERENCES exercises (id) DEFERRABLE INITIALLY IMMEDIATE;

COMMENT ON CONSTRAINT workout_exercises_exercise_id_fkey ON workout_exercises IS
    'An exercise someone trained is not deleted. Checked when the statement ends, or at commit in a transaction that deletes a profile';
COMMENT ON CONSTRAINT template_exercises_exercise_id_fkey ON template_exercises IS
    'An exercise a template holds is not deleted. Checked when the statement ends, or at commit in a transaction that deletes a profile';
