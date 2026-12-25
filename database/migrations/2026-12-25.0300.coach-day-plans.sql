-- A day plan a coach made for its owner, one the owner hid, and the workout a plan
-- became. A plan that was started, or that a coach made, keeps its workout when it
-- is removed: the coach reads what became of it.

ALTER TABLE IF EXISTS day_plans
    ADD COLUMN IF NOT EXISTS coach_id TEXT REFERENCES profiles (id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS coach_day DATE,
    ADD COLUMN IF NOT EXISTS hidden_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS workout_id UUID,
    ADD COLUMN IF NOT EXISTS stood_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS coach_removed_at TIMESTAMPTZ;

ALTER TABLE IF EXISTS day_plans
    DROP CONSTRAINT IF EXISTS day_plans_removed_check,
    ADD CONSTRAINT day_plans_removed_check
        CHECK (removed_at IS NOT NULL OR (template IS NOT NULL AND day IS NOT NULL)),
    DROP CONSTRAINT IF EXISTS day_plans_workout_check,
    ADD CONSTRAINT day_plans_workout_check
        CHECK (workout_id IS NULL OR removed_at IS NOT NULL),
    DROP CONSTRAINT IF EXISTS day_plans_coach_check,
    ADD CONSTRAINT day_plans_coach_check
        CHECK (coach_id IS NULL OR coach_day IS NOT NULL);

CREATE INDEX IF NOT EXISTS day_plans_coach_idx ON day_plans (coach_id, user_id) WHERE coach_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS day_plans_workout_idx ON day_plans (workout_id) WHERE workout_id IS NOT NULL;

COMMENT ON COLUMN day_plans.coach_id IS
    'The coach who planned it for its owner; it stays the owner''s, and NULL once that account is gone';
COMMENT ON COLUMN day_plans.coach_day IS
    'The day the coach last put it on, which the owner may have moved it from; NULL on a plan of the owner''s own';
COMMENT ON COLUMN day_plans.hidden_at IS 'When its owner hid it from their coaches; NULL while it isn''t hidden';
COMMENT ON COLUMN day_plans.workout_id IS
    'The workout it was started as; a link and not a reference, since the plan can be removed before the workout arrives';
COMMENT ON COLUMN day_plans.stood_at IS
    'On a removed plan, updated_at as it was while the plan stood; NULL on one that stands';
COMMENT ON COLUMN day_plans.coach_removed_at IS
    'When its coach took it back, which can be after it was started; NULL unless they did';
COMMENT ON COLUMN day_plans.template IS
    'The planned workout as a template carries it, camelCase as the device wrote it; kept on a removed plan that was started or a coach''s, NULL on any other';
COMMENT ON CONSTRAINT day_plans_removed_check ON day_plans IS 'A standing plan has its day and its workout';
COMMENT ON CONSTRAINT day_plans_workout_check ON day_plans IS 'Only a plan that is done being one became a workout';
COMMENT ON CONSTRAINT day_plans_coach_check ON day_plans IS 'A coach''s plan says where they put it';
COMMENT ON INDEX day_plans_coach_idx IS 'What one coach planned, by client; also the SET NULL when a coach''s account goes';
COMMENT ON INDEX day_plans_workout_idx IS 'The plan a workout was started from';

-- A hidden plan makes a hidden workout, whichever of the two arrives first.
-- Two that arrive at once can't see each other, so both first take a lock on the
-- workout's id, and the second to get it reads what the first wrote.
CREATE OR REPLACE FUNCTION _lock_planned_workout(_workout_id UUID) RETURNS VOID
    LANGUAGE sql
AS
$$
SELECT pg_advisory_xact_lock(hashtextextended('planned workout ' || _workout_id::text, 0))
$$;

COMMENT ON FUNCTION _lock_planned_workout(UUID) IS
    'Held until commit by whoever writes a workout a hidden plan became, or that plan';

CREATE OR REPLACE FUNCTION _hide_workout_of_hidden_plan() RETURNS trigger
    LANGUAGE plpgsql
AS
$$
BEGIN
    PERFORM _lock_planned_workout(NEW.workout_id);
    UPDATE workouts
    SET hidden_at = now()
    WHERE id = NEW.workout_id
    AND user_id = NEW.user_id
    AND hidden_at IS NULL;
    RETURN NULL;
END
$$;

COMMENT ON FUNCTION _hide_workout_of_hidden_plan() IS
    'AFTER INSERT or a changed workout_id on day_plans: hides the workout a hidden plan was started as';

DROP TRIGGER IF EXISTS day_plans_hide_workout ON day_plans;
CREATE TRIGGER day_plans_hide_workout
    AFTER INSERT
    ON day_plans
    FOR EACH ROW
    WHEN (NEW.workout_id IS NOT NULL AND NEW.hidden_at IS NOT NULL)
EXECUTE FUNCTION _hide_workout_of_hidden_plan();

-- only when the workout is news: its owner may have shown it since
DROP TRIGGER IF EXISTS day_plans_hide_started_workout ON day_plans;
CREATE TRIGGER day_plans_hide_started_workout
    AFTER UPDATE OF workout_id
    ON day_plans
    FOR EACH ROW
    WHEN (NEW.workout_id IS DISTINCT FROM OLD.workout_id AND NEW.workout_id IS NOT NULL AND NEW.hidden_at IS NOT NULL)
EXECUTE FUNCTION _hide_workout_of_hidden_plan();

COMMENT ON TRIGGER day_plans_hide_started_workout ON day_plans IS 'A hidden plan started as a workout already here';

COMMENT ON TRIGGER day_plans_hide_workout ON day_plans IS 'A hidden plan that arrives already started';

CREATE OR REPLACE FUNCTION _hide_workout_by_its_plan() RETURNS trigger
    LANGUAGE plpgsql
AS
$$
BEGIN
    -- no lock for the many who hide no plans
    IF NOT EXISTS (
        SELECT 1
        FROM day_plans
        WHERE user_id = NEW.user_id
        AND hidden_at IS NOT NULL
    ) THEN
        RETURN NEW;
    END IF;
    PERFORM _lock_planned_workout(NEW.id);
    IF EXISTS (
        SELECT 1
        FROM day_plans
        WHERE workout_id = NEW.id
        AND user_id = NEW.user_id
        AND hidden_at IS NOT NULL
    ) THEN
        NEW.hidden_at := now();
    END IF;
    RETURN NEW;
END
$$;

COMMENT ON FUNCTION _hide_workout_by_its_plan() IS
    'BEFORE INSERT on workouts: hides one that a hidden plan was started as';

DROP TRIGGER IF EXISTS workouts_hide_by_plan ON workouts;
CREATE TRIGGER workouts_hide_by_plan
    BEFORE INSERT
    ON workouts
    FOR EACH ROW
    WHEN (NEW.hidden_at IS NULL AND NEW.import_id IS NULL)
EXECUTE FUNCTION _hide_workout_by_its_plan();

COMMENT ON TRIGGER workouts_hide_by_plan ON workouts IS 'A workout that arrives after the hidden plan it came from';
