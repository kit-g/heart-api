-- A removed day plan can keep its workout. Moving an exercise rewrites those too, but
-- counts and re-sends only the plans that stand. The rest of the function is as it was.

CREATE OR REPLACE FUNCTION _move_exercise_history(
    _user_id TEXT,
    _source_id UUID,
    _target_id UUID,
    _dry_run BOOLEAN DEFAULT false,
    _locale TEXT DEFAULT NULL
)
    RETURNS TABLE (
        workout_exercises_moved  INTEGER,
        template_exercises_moved INTEGER,
        preferences_moved        INTEGER,
        preferences_dropped      INTEGER,
        chart_preferences_moved  INTEGER,
        goals_moved              INTEGER,
        programs_moved           INTEGER,
        day_plans_moved          INTEGER,
        source_deleted           BOOLEAN
    )
    LANGUAGE plpgsql
AS
$$
DECLARE
    _source_user_id  TEXT;
    _source_category TEXT;
    _target_category TEXT;
    _we_moved        INTEGER;
    _te_moved        INTEGER;
    _pref_moved      INTEGER;
    _pref_dropped    INTEGER;
    _chart_moved     INTEGER;
    _goals_moved     INTEGER;
    _programs_moved  INTEGER;
    _plans_moved     INTEGER;
    _programs        UUID[];
    _kept            UUID[];
    _deleted         BOOLEAN := false;
BEGIN
    IF _source_id = _target_id THEN
        RAISE EXCEPTION 'source and target are the same exercise'
            USING ERRCODE = 'invalid_parameter_value', DETAIL = _source_id::text;
    END IF;

    -- An exercise the user may reference is the library's or their own. Someone
    -- else's custom is reported exactly like a missing id, so the call cannot be
    -- used to confirm that it exists. The row is locked: a workout saved
    -- meanwhile that still names the source waits here, then meets the moved
    -- rows (or the deleted custom) instead of slipping in between the re-key
    -- and the delete.
    SELECT user_id, category
    INTO _source_user_id, _source_category
    FROM exercises
    WHERE id = _source_id
    AND (user_id IS NULL OR user_id = _user_id)
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'exercise not found'
            USING ERRCODE = 'no_data_found', DETAIL = _source_id::text;
    END IF;

    SELECT category
    INTO _target_category
    FROM exercises
    WHERE id = _target_id
    AND (user_id IS NULL OR user_id = _user_id);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'exercise not found'
            USING ERRCODE = 'no_data_found', DETAIL = _target_id::text;
    END IF;

    -- A set is kept in the columns its exercise's category reads; moved sets
    -- under a category with other columns would hold values nothing reads.
    -- The four load-by-reps categories share weight and reps; every other
    -- category, an unknown one included, holds only its own. Assisted body
    -- weight shares the columns but not their meaning, its weight being the
    -- assistance and not the load, so it moves only onto its own kind.
    IF _source_category IS DISTINCT FROM _target_category
        AND NOT (
            _source_category IN ('Barbell', 'Dumbbell', 'Machine', 'Weighted Body Weight')
            AND _target_category IN ('Barbell', 'Dumbbell', 'Machine', 'Weighted Body Weight')
        )
    THEN
        RAISE EXCEPTION 'the target''s sets cannot hold the source''s'
            USING ERRCODE = 'datatype_mismatch',
                DETAIL = format('%s cannot move onto %s', _source_category, _target_category);
    END IF;

    BEGIN
        UPDATE workout_exercises we
        SET exercise_id = _target_id
        FROM workouts w
        WHERE w.id = we.workout_id
        AND w.user_id = _user_id
        AND we.exercise_id = _source_id;
        GET DIAGNOSTICS _we_moved = ROW_COUNT;

        -- A routine the user shared is still the user's routine; the students'
        -- copies are their own templates and are not touched.
        UPDATE template_exercises te
        SET exercise_id = _target_id
        FROM templates t
        WHERE t.id = te.template_id
        AND t.user_id = _user_id
        AND te.exercise_id = _source_id;
        GET DIAGNOSTICS _te_moved = ROW_COUNT;

        -- Target wins: one row per (user, exercise), and the user chose the
        -- target because it is the one they use.
        DELETE FROM exercise_preferences
        WHERE user_id = _user_id
        AND exercise_id = _source_id
        AND EXISTS (
            SELECT 1
            FROM exercise_preferences
            WHERE user_id = _user_id
            AND exercise_id = _target_id
        );
        GET DIAGNOSTICS _pref_dropped = ROW_COUNT;

        WITH _moved AS (
            UPDATE exercise_preferences
            SET exercise_id = _target_id
            WHERE user_id = _user_id
            AND exercise_id = _source_id
            RETURNING chart_type
        )
        SELECT count(*), count(chart_type)
        INTO _pref_moved, _chart_moved
        FROM _moved;

        UPDATE goals
        SET exercise_id = _target_id
        WHERE user_id = _user_id
        AND exercise_id = _source_id;
        GET DIAGNOSTICS _goals_moved = ROW_COUNT;

        -- Programs: a rule on the source moves to the target, and the target's
        -- own rule wins where a program has both, as with preferences. Bases move
        -- with their history; a source move from the same workout as a target
        -- move is the one dropped, since one workout moves a base once.
        SELECT coalesce(array_agg(id), '{}')
        INTO _kept
        FROM programs
        WHERE user_id = _user_id
        AND rules ? _source_id::text
        AND rules ? _target_id::text;

        WITH _moved AS (
            UPDATE programs
            SET rules = CASE
                    WHEN rules ? _target_id::text THEN rules - _source_id::text
                    ELSE (rules - _source_id::text) || jsonb_build_object(_target_id::text, rules -> _source_id::text)
                END,
                updated_at = now()
            WHERE user_id = _user_id
            AND rules ? _source_id::text
            RETURNING id
        )
        SELECT coalesce(array_agg(id), '{}')
        INTO _programs
        FROM _moved;

        WITH _dropped AS (
            DELETE FROM program_bases s
            WHERE s.user_id = _user_id
            AND s.exercise_id = _source_id
            AND s.workout_id IS NOT NULL
            AND EXISTS (
                SELECT 1
                FROM program_bases t
                WHERE t.program_id = s.program_id
                AND t.exercise_id = _target_id
                AND t.slot IS NOT DISTINCT FROM s.slot
                AND t.workout_id = s.workout_id
            )
            RETURNING program_id
        )
        SELECT _programs || coalesce(array_agg(program_id), '{}')
        INTO _programs
        FROM _dropped;

        WITH _moved AS (
            UPDATE program_bases
            SET exercise_id = _target_id
            WHERE user_id = _user_id
            AND exercise_id = _source_id
            RETURNING program_id
        )
        SELECT _programs || coalesce(array_agg(program_id), '{}')
        INTO _programs
        FROM _moved;

        -- A ladder's rungs name exercises too. The source becomes the target in
        -- place, and where the ladder already had the target, the first of the
        -- two stays; a ladder left with one rung has nowhere to climb and goes.
        WITH _moved AS (
            UPDATE programs p
            SET rules = (
                    SELECT coalesce(
                        jsonb_object_agg(r.key, CASE WHEN l.rungs IS NULL THEN r.value ELSE jsonb_set(r.value, '{rungs}', l.rungs) END)
                            FILTER (WHERE l.rungs IS NULL OR jsonb_array_length(l.rungs) >= 2),
                        '{}'
                    )
                    FROM jsonb_each(p.rules) r
                    LEFT JOIN LATERAL (
                        SELECT jsonb_agg(to_jsonb(rung) ORDER BY first) AS rungs
                        FROM (
                            SELECT CASE WHEN e.rung = _source_id::text THEN _target_id::text ELSE e.rung END AS rung,
                                min(e.at) AS first
                            FROM jsonb_array_elements_text(r.value -> 'rungs') WITH ORDINALITY e(rung, at)
                            GROUP BY 1
                        ) moved
                    ) l ON r.value -> 'rungs' ? _source_id::text
                ),
                updated_at = now()
            WHERE p.user_id = _user_id
            AND EXISTS (
                SELECT 1
                FROM jsonb_each(p.rules) r
                WHERE jsonb_typeof(r.value -> 'rungs') = 'array'
                AND r.value -> 'rungs' ? _source_id::text
            )
            RETURNING p.id
        )
        SELECT _programs || coalesce(array_agg(id), '{}')
        INTO _programs
        FROM _moved;

        -- and so does a set's share of another exercise's base
        UPDATE template_exercise_sets s
        SET target = jsonb_set(s.target, '{of}', to_jsonb(_target_id::text))
        FROM template_exercises te
        JOIN templates t ON t.id = te.template_id
        WHERE te.id = s.template_exercise_id
        AND t.user_id = _user_id
        AND s.target ->> 'of' = _source_id::text;

        -- a ladder's advances name both exercises
        WITH _moved AS (
            UPDATE program_actions
            SET from_exercise = CASE WHEN from_exercise = _source_id THEN _target_id ELSE from_exercise END,
                to_exercise = CASE WHEN to_exercise = _source_id THEN _target_id ELSE to_exercise END
            WHERE user_id = _user_id
            AND _source_id IN (from_exercise, to_exercise)
            RETURNING program_id
        )
        SELECT _programs || coalesce(array_agg(program_id), '{}')
        INTO _programs
        FROM _moved;

        -- and a stage names the exercise whose stage it moved. Where the
        -- target's own rule won, the source's stages went with its rule; a
        -- stage of a slot's own rule follows the slot, so it stays
        WITH _dropped AS (
            DELETE FROM program_actions
            WHERE user_id = _user_id
            AND kind = 'stage'
            AND exercise_id = _source_id
            AND slot IS NULL
            AND program_id = ANY (_kept)
            RETURNING program_id
        )
        SELECT _programs || coalesce(array_agg(program_id), '{}')
        INTO _programs
        FROM _dropped;

        WITH _moved AS (
            UPDATE program_actions
            SET exercise_id = _target_id
            WHERE user_id = _user_id
            AND exercise_id = _source_id
            RETURNING program_id
        )
        SELECT _programs || coalesce(array_agg(program_id), '{}')
        INTO _programs
        FROM _moved;

        -- A planned day holds its workout as a document. An exercise that was the
        -- source becomes the target whole, keeping nothing of the source's own,
        -- and any other mention of the source names the target. A removed plan keeps
        -- its workout for a coach to read, so it is rewritten too, but it is no plan
        -- of the user's any more: not counted, and nothing to tell a device.
        WITH _moved AS (
            UPDATE day_plans p
            SET template = replace(
                    CASE jsonb_typeof(p.template -> 'exercises')
                        WHEN 'array' THEN jsonb_set(
                            p.template,
                            '{exercises}',
                            (
                                SELECT coalesce(jsonb_agg(
                                    CASE
                                        WHEN e.value #>> '{exercise,id}' = _source_id::text
                                            THEN jsonb_set(e.value, '{exercise}', t.own)
                                        ELSE e.value
                                    END
                                    ORDER BY e.at
                                ), '[]')
                                FROM jsonb_array_elements(p.template -> 'exercises') WITH ORDINALITY e(value, at)
                            )
                        )
                        ELSE p.template
                    END::text,
                    _source_id::text,
                    _target_id::text
                )::jsonb,
                changed_xid = CASE WHEN p.removed_at IS NULL THEN pg_current_xact_id() ELSE p.changed_xid END
            FROM (
                SELECT jsonb_build_object(
                    'id', id,
                    'name', _exercise_name(id, name, _locale),
                    'category', category,
                    'target', target
                ) AS own
                FROM exercises
                WHERE id = _target_id
            ) t
            WHERE p.user_id = _user_id
            AND p.template::text LIKE '%' || _source_id::text || '%'
            RETURNING p.removed_at
        )
        SELECT count(*) FILTER (WHERE removed_at IS NULL)
        INTO _plans_moved
        FROM _moved;

        _programs_moved := (SELECT count(DISTINCT id) FROM unnest(_programs) id);

        -- Last, after every row of the owner's was re-keyed: the FKs from
        -- workout_exercises and template_exercises RESTRICT, so a reference the
        -- updates above missed fails the move instead of being cascaded away.
        IF _source_user_id IS NOT NULL THEN
            DELETE FROM exercises
            WHERE id = _source_id;
            _deleted := true;
        END IF;

        IF _dry_run THEN
            RAISE EXCEPTION 'dry run' USING ERRCODE = 'DRY00';
        END IF;
    EXCEPTION
        WHEN SQLSTATE 'DRY00' THEN
            -- the block's writes are rolled back; the counts, being variables, stay
            NULL;
    END;

    RETURN QUERY SELECT _we_moved, _te_moved, _pref_moved, _pref_dropped, _chart_moved, _goals_moved, _programs_moved, _plans_moved, _deleted;
END
$$;

COMMENT ON FUNCTION _move_exercise_history(TEXT, UUID, UUID, BOOLEAN, TEXT) IS
    'Re-keys one user''s workout exercises, template exercises, planned days, preferences, goals, and programs'' rules (ladder rungs included, a ladder left with one rung dropped), bases, ladder advances, stages (a stage of the source''s rule dropped where the target''s rule wins) and set targets'' share of another exercise from the source exercise to the target, then deletes the source if the user owns it; a dry run returns the same counts and writes nothing. Both exercises must be the library''s or the user''s own (no_data_found otherwise); source and target must differ (invalid_parameter_value); the target''s category must keep sets in the source''s columns, the four load-by-reps categories being interchangeable (datatype_mismatch otherwise). Where the user has a preference row on both, the target''s is kept and the source''s counted as dropped; where a program has a rule on both, the target''s is kept.';
