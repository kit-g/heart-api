-- How the weight logged on a set counts toward volume, when it isn't the whole load:
--
--   exercises.implements          1 or 2: how many of the weight a rep moves at once
--                                 (a dumbbell in each hand is 2)
--   exercises.one_sided           done one side at a time, so a set is the reps on
--                                 each side
--   exercise_sets.sides           'left' or 'right' when only that side was done;
--                                 NULL is both, which every set before this means
--   template_exercise_sets.sides  the same, as a plan
--
-- The weight stays what was logged. A set's volume is its weight times its reps,
-- times the implements, times the sides done on a one-sided exercise.
--

ALTER TABLE IF EXISTS exercises
    DROP COLUMN IF EXISTS implements,
    DROP COLUMN IF EXISTS one_sided,
    ADD COLUMN IF NOT EXISTS implements SMALLINT NOT NULL DEFAULT 1,
    ADD COLUMN IF NOT EXISTS one_sided BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE IF EXISTS exercises
    DROP CONSTRAINT IF EXISTS exercises_implements_check,
    ADD CONSTRAINT exercises_implements_check
        CHECK (implements IN (1, 2));

COMMENT ON COLUMN exercises.implements IS
    'How many of the logged weight a rep moves at once: 1, or 2 for one in each hand. Volume counts the weight that many times';
COMMENT ON COLUMN exercises.one_sided IS
    'Done one side at a time: a set is its reps on each side, so volume counts it once per side done';
COMMENT ON CONSTRAINT exercises_implements_check ON exercises IS
    'One implement or two.';

ALTER TABLE IF EXISTS exercise_sets
    DROP COLUMN IF EXISTS sides,
    ADD COLUMN IF NOT EXISTS sides TEXT;

ALTER TABLE IF EXISTS exercise_sets
    DROP CONSTRAINT IF EXISTS exercise_sets_sides_check,
    ADD CONSTRAINT exercise_sets_sides_check
        CHECK (sides IN ('left', 'right'));

COMMENT ON COLUMN exercise_sets.sides IS
    'left or right when the set was done on that side only; NULL is both. What was lifted, never why';
COMMENT ON CONSTRAINT exercise_sets_sides_check ON exercise_sets IS
    'One side is left or right; both sides is NULL, never a word.';

ALTER TABLE IF EXISTS template_exercise_sets
    DROP COLUMN IF EXISTS sides,
    ADD COLUMN IF NOT EXISTS sides TEXT;

ALTER TABLE IF EXISTS template_exercise_sets
    DROP CONSTRAINT IF EXISTS template_exercise_sets_sides_check,
    ADD CONSTRAINT template_exercise_sets_sides_check
        CHECK (sides IN ('left', 'right'));

COMMENT ON COLUMN template_exercise_sets.sides IS
    'left or right when the set is planned for that side only; NULL is both, as on exercise_sets';
COMMENT ON CONSTRAINT template_exercise_sets_sides_check ON template_exercise_sets IS
    'One side is left or right; both sides is NULL, never a word.';

-- The set snapshots carry the sides, spelled out, so the archive of a deleted
-- workout keeps them through the same function.
CREATE OR REPLACE FUNCTION _exercise_sets(_workout_exercise_id UUID)
RETURNS JSONB
LANGUAGE SQL AS
$$
SELECT coalesce(
  jsonb_agg(
    jsonb_build_object(
      'id',           es.id,
      'weight',       es.weight,
      'reps',         es.reps,
      'duration',     es.duration,
      'distance',     es.distance,
      'completed',    es.completed,
      'started_at',   es.started_at,
      'completed_at', es.completed_at,
      'set_order',    es.set_order,
      'set_type',     _set_type_name(es.set_type),
      'rpe',          es.rpe,
      'target',       es.target,
      'sides',        coalesce(es.sides, 'both')
    ) ORDER BY es.set_order
  ) FILTER (WHERE es.id IS NOT NULL),
  '[]'::jsonb
)
FROM exercise_sets es
WHERE es.workout_exercise_id = _workout_exercise_id
$$;

COMMENT ON FUNCTION _exercise_sets(UUID) IS
    'A workout exercise''s sets as JSON in set order, each with its set type spelled out, its RPE, its target and the sides done';

CREATE OR REPLACE FUNCTION _template_exercise_sets(_template_exercise_id UUID)
RETURNS JSONB
LANGUAGE SQL AS
$$
SELECT coalesce(
    jsonb_agg(
        jsonb_build_object(
            'id', tes.id,
            'weight', tes.weight,
            'reps', tes.reps,
            'duration', tes.duration,
            'distance', tes.distance,
            'set_order', tes.set_order,
            'set_type', _set_type_name(tes.set_type),
            'target', tes.target,
            'sides', coalesce(tes.sides, 'both')
        ) ORDER BY tes.set_order
    ) FILTER (WHERE tes.id IS NOT NULL),
    '[]'::jsonb
)
FROM template_exercise_sets tes
WHERE tes.template_exercise_id = _template_exercise_id
$$;

COMMENT ON FUNCTION _template_exercise_sets(UUID) IS
    'A template exercise''s sets as JSON in set order, each with its set type spelled out, its target and the sides planned';

-- The exercise a workout or a template carries says how its weight counts, so
-- whatever reads the sets can total them without the exercise list.
CREATE OR REPLACE FUNCTION _workout_exercises(_workout_id UUID, _locale TEXT DEFAULT NULL) RETURNS JSONB AS
$$
SELECT COALESCE(
  jsonb_agg(
    jsonb_build_object(
      'id', we.id,
      'exercise', jsonb_build_object(
          'id',         e.id,
          'category',   e.category,
          'target',     e.target,
          'name',       _exercise_name(e.id, e.name, _locale),
          'implements', e.implements,
          'oneSided',   e.one_sided
      ),
      'exercise_order', we.exercise_order,
      'met',            we.met,
      'note',           we.note,
      'superset',       we.superset,
      'sets',           _exercise_sets(we.id)
    ) ORDER BY we.exercise_order
  ) FILTER (WHERE we.id IS NOT NULL),
  '[]'::JSONB
)
FROM workout_exercises we
LEFT JOIN exercises e ON e.id = we.exercise_id
WHERE we.workout_id = _workout_id
$$ LANGUAGE sql;

CREATE OR REPLACE FUNCTION _template_exercises(_template_id UUID, _locale TEXT DEFAULT NULL) RETURNS JSONB AS
$$
SELECT coalesce(
  jsonb_agg(
    jsonb_build_object(
      'id',             te.id,
      'exercise',       jsonb_build_object(
        'id',         e.id,
        'name',       _exercise_name(e.id, e.name, _locale),
        'category',   e.category,
        'target',     e.target,
        'implements', e.implements,
        'oneSided',   e.one_sided
      ),
      'exercise_order', te.exercise_order,
      'rest',           te.rest,
      'superset',       te.superset,
      'pattern',        te.pattern,
      'totalReps',      te.total_reps,
      'sets',           _template_exercise_sets(te.id)
    ) ORDER BY te.exercise_order
  ) FILTER (WHERE te.id IS NOT NULL),
  '[]'::jsonb
)
FROM template_exercises te
JOIN exercises e ON e.id = te.exercise_id
WHERE te.template_id = _template_id
$$ LANGUAGE sql;

COMMENT ON FUNCTION _workout_exercises(UUID, TEXT) IS
    'A workout''s exercises as JSONB, in order: each with its exercise named in the locale and how its weight counts, its order, MET, note, superset and sets';
COMMENT ON FUNCTION _template_exercises(UUID, TEXT) IS
    'A template''s exercises as JSONB, in order: each with its exercise named in the locale and how its weight counts, order, rest, superset, open-slot pattern, total reps and sets';

-- A workout embeds how its exercise counts, so an edit of either on a user's
-- own exercise is a change to the workouts using it, as a rename is.
CREATE OR REPLACE FUNCTION _stamp_workouts_by_exercise() RETURNS trigger
    LANGUAGE plpgsql
AS
$$
BEGIN
    UPDATE workouts
    SET updated_at = now()
    WHERE id IN (
        SELECT we.workout_id
        FROM workout_exercises we
        JOIN new_rows n ON n.id = we.exercise_id
        JOIN old_rows o ON o.id = n.id
        WHERE n.user_id IS NOT NULL
        AND (n.name, n.category, n.target, n.implements, n.one_sided)
            IS DISTINCT FROM (o.name, o.category, o.target, o.implements, o.one_sided)
    )
    AND (changed_xid <> pg_current_xact_id() OR updated_at IS DISTINCT FROM now());
    RETURN NULL;
END
$$;

COMMENT ON FUNCTION _stamp_workouts_by_exercise() IS
    'AFTER statement on exercises: stamps the workouts using a custom exercise whose name, category, target, implements or one_sided changed';
