-- A workout planned for a day to come. It is no workout and shares no table with
-- one, so nothing that counts workouts can count it. A plan taken away keeps its
-- row, emptied, so that a device that has it can be told.
--
-- Transaction ids belong to one cluster: a move to another one re-stamps
-- changed_xid (docs/2026-09-23.developer-api.md, Moving the database).

DROP TABLE IF EXISTS day_plans;

CREATE TABLE IF NOT EXISTS day_plans
(
    id          UUID PRIMARY KEY,
    user_id     TEXT        NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    day         DATE,
    template_id UUID,
    template    JSONB,
    updated_at  TIMESTAMPTZ NOT NULL,
    removed_at  TIMESTAMPTZ,
    ahead_at    TIMESTAMPTZ,
    changed_xid XID8        NOT NULL DEFAULT pg_current_xact_id(),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT day_plans_removed_check CHECK (
        (removed_at IS NULL) = (template IS NOT NULL)
            AND (removed_at IS NOT NULL OR day IS NOT NULL)
    ),
    CONSTRAINT day_plans_template_check CHECK (template IS NULL OR jsonb_typeof(template) = 'object')
);

CREATE INDEX IF NOT EXISTS day_plans_user_changed_idx ON day_plans (user_id, changed_xid, id);

COMMENT ON TABLE day_plans IS
    'Workouts planned for days to come, one a row; never a workout, and counted in nothing one is';
COMMENT ON COLUMN day_plans.id IS 'Chosen by the device';
COMMENT ON COLUMN day_plans.user_id IS 'Whose day it is';
COMMENT ON COLUMN day_plans.day IS 'The calendar day the user meant, with no time or zone; NULL only on a removal that arrived before its plan';
COMMENT ON COLUMN day_plans.template_id IS
    'The template it was planned from, if any; a link and not a reference, so a plan can arrive before its template and outlive it';
COMMENT ON COLUMN day_plans.template IS
    'The planned workout as a template carries it, camelCase as the device wrote it; NULL once removed';
COMMENT ON COLUMN day_plans.updated_at IS
    'When it was last changed or removed, by the device''s clock and never ahead of the server''s; the later change stands';
COMMENT ON COLUMN day_plans.removed_at IS 'When it was started or taken away; NULL while it stands';
COMMENT ON COLUMN day_plans.ahead_at IS
    'The time the device gave for the last change that came from a clock running ahead; the same change sent again carries it, and is known by it';
COMMENT ON COLUMN day_plans.changed_xid IS
    'The transaction that last wrote the row, or last had a write lose to it';
COMMENT ON COLUMN day_plans.created_at IS 'When it first arrived';
COMMENT ON CONSTRAINT day_plans_removed_check ON day_plans IS 'A standing plan has its day and its workout, a removed one no workout';
COMMENT ON CONSTRAINT day_plans_template_check ON day_plans IS 'A JSON object';
COMMENT ON INDEX day_plans_user_changed_idx IS
    'One account''s plans in the order their changes finished, by transaction; also the cascade when it goes';
