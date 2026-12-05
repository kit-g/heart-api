-- Workouts written through the token surface are their own allowance: a
-- workout is history, and the free number can never shrink once it is out, so
-- it is counted apart from the request windows and kept well below them.

ALTER TABLE IF EXISTS api_usage
    DROP COLUMN IF EXISTS workouts_day_start,
    DROP COLUMN IF EXISTS workouts_day_count,
    ADD COLUMN IF NOT EXISTS workouts_day_start TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS workouts_day_count INTEGER NOT NULL DEFAULT 0;

COMMENT ON COLUMN api_usage.workouts_day_start IS
    'When the account''s current day of logging workouts began: a rolling day from the first one in it; NULL if it never logged one';
COMMENT ON COLUMN api_usage.workouts_day_count IS
    'Workouts logged in the day that began at workouts_day_start';
