-- An index for every foreign key that had none it could use. Deleting the row a
-- key points at looks up the rows pointing at it, to cascade, clear or refuse; with
-- no index on the pointing column that is a scan of the whole table, once per row
-- deleted. A partial index counts only when it leaves out nothing but NULLs.
--
-- Building an index holds writes to its table until the migration commits, so the
-- quiet tables come first and the busy ones last: nothing is waited for while a
-- busy table is held.

SET LOCAL lock_timeout = '5s';

DROP INDEX IF EXISTS oauth_requests_client_idx;
CREATE INDEX IF NOT EXISTS oauth_requests_client_idx ON oauth_requests (client_id);
DROP INDEX IF EXISTS oauth_requests_user_idx;
CREATE INDEX IF NOT EXISTS oauth_requests_user_idx ON oauth_requests (user_id) WHERE user_id IS NOT NULL;
DROP INDEX IF EXISTS oauth_grants_user_idx;
CREATE INDEX IF NOT EXISTS oauth_grants_user_idx ON oauth_grants (user_id);
DROP INDEX IF EXISTS blocks_blocker_idx;
CREATE INDEX IF NOT EXISTS blocks_blocker_idx ON blocks (blocker_id);
DROP INDEX IF EXISTS push_preferences_user_idx;
CREATE INDEX IF NOT EXISTS push_preferences_user_idx ON push_preferences (user_id);

COMMENT ON INDEX oauth_requests_client_idx IS 'The cascade when a client is deleted';
COMMENT ON INDEX oauth_requests_user_idx IS 'The cascade when a profile is deleted';
COMMENT ON INDEX oauth_grants_user_idx IS 'The cascade when a profile is deleted; revoked grants included, which the live key leaves out';
COMMENT ON INDEX blocks_blocker_idx IS 'The cascade when a blocker''s profile is deleted; lifted blocks included, which the live key leaves out';
COMMENT ON INDEX push_preferences_user_idx IS 'One person''s choices, and the cascade when their profile is deleted';

DROP INDEX IF EXISTS exercise_preferences_exercise_id_idx;
CREATE INDEX IF NOT EXISTS exercise_preferences_exercise_id_idx ON exercise_preferences (exercise_id);

COMMENT ON INDEX exercise_preferences_exercise_id_idx IS 'The cascade when an exercise is deleted';

-- Named for what they are looked up by: program_bases_workout_idx is the unique
-- key that makes a base's write safe to repeat, and is another thing.
DROP INDEX IF EXISTS program_bases_by_exercise_idx;
CREATE INDEX IF NOT EXISTS program_bases_by_exercise_idx ON program_bases (exercise_id);
DROP INDEX IF EXISTS program_bases_by_action_idx;
CREATE INDEX IF NOT EXISTS program_bases_by_action_idx ON program_bases (action_id) WHERE action_id IS NOT NULL;
DROP INDEX IF EXISTS program_bases_by_workout_idx;
CREATE INDEX IF NOT EXISTS program_bases_by_workout_idx ON program_bases (workout_id) WHERE workout_id IS NOT NULL;

COMMENT ON INDEX program_bases_by_exercise_idx IS 'The cascade when an exercise is deleted';
COMMENT ON INDEX program_bases_by_action_idx IS 'The cascade when a step is undone';
COMMENT ON INDEX program_bases_by_workout_idx IS 'The cascade when a workout is deleted, which is every time one is';

DROP INDEX IF EXISTS template_exercises_exercise_id_idx;
CREATE INDEX IF NOT EXISTS template_exercises_exercise_id_idx ON template_exercises (exercise_id);
DROP INDEX IF EXISTS workout_exercises_exercise_id_idx;
CREATE INDEX IF NOT EXISTS workout_exercises_exercise_id_idx ON workout_exercises (exercise_id);

COMMENT ON INDEX template_exercises_exercise_id_idx IS 'Whether an exercise is still planned, asked each time one is deleted';
COMMENT ON INDEX workout_exercises_exercise_id_idx IS
    'Whether an exercise is still trained, asked each time one is deleted; and one exercise across workouts';

-- Archived goals are listed too, and go with the account, so the index stops
-- leaving them out. Dropping the old one locks goals against reads as well, so it
-- is the last thing done.
DROP INDEX IF EXISTS goals_user_id_idx;
CREATE INDEX IF NOT EXISTS goals_user_id_idx ON goals (user_id);

COMMENT ON INDEX goals_user_id_idx IS 'One account''s goals, archived or not';
