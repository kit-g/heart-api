-- Whether a client wants to be reminded of a check-in that is due, and the last day
-- they were. Nobody is until their app asks.

ALTER TABLE IF EXISTS check_in_schedules
    DROP COLUMN IF EXISTS reminders_at,
    DROP COLUMN IF EXISTS reminded_on,
    ADD COLUMN IF NOT EXISTS reminders_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS reminded_on DATE;

COMMENT ON COLUMN check_in_schedules.reminders_at IS
    'When the client asked to be reminded; NULL while they don''t want to be, and from before the connection was last accepted it no longer counts';
COMMENT ON COLUMN check_in_schedules.reminded_on IS
    'The last day a reminder went out, by the client''s calendar; one a day at most';
