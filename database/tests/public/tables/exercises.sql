BEGIN;

SELECT plan(51);

SELECT has_table('public'::name, 'exercises'::name);

SELECT columns_are(
               'public',
               'exercises',
               ARRAY [
                   'id',
                   'name',
                   'category',
                   'target',
                   'instructions',
                   'asset',
                   'thumbnail',
                   'archived',
                   'muscles',
                   'movement',
                   'health',
                   'user_id',
                   'created_at',
                   'validated',
                   'key',
                   'aliases',
                   'coach_id',
                   'implements',
                   'one_sided'
                   ]
       );

SELECT col_type_is('public'::name, 'exercises'::name, 'id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'name'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'category'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'target'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'instructions'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'asset'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'thumbnail'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'archived'::name, 'boolean'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'muscles'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'movement'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'health'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'user_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'created_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'validated'::name, 'boolean'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'key'::name, 'text'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'implements'::name, 'smallint'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'one_sided'::name, 'boolean'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'aliases'::name, 'text[]'::name);
SELECT col_type_is('public'::name, 'exercises'::name, 'coach_id'::name, 'text'::name);

SELECT has_pk('public'::name, 'exercises'::name, 'exercises has a primary key');
SELECT col_is_pk('public'::name, 'exercises'::name, 'id'::name, 'id is the primary key');

SELECT col_not_null('public'::name, 'exercises'::name, 'id'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'name'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'category'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'target'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'archived'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'created_at'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'implements'::name);
SELECT col_not_null('public'::name, 'exercises'::name, 'one_sided'::name);

SELECT col_default_is('public', 'exercises', 'id', 'uuidv7()', 'id default is uuidv7()');
SELECT col_default_is('public', 'exercises', 'archived', 'false', 'archived default is false');
SELECT col_default_is('public', 'exercises', 'created_at', 'now()', 'created_at default is now()');
SELECT col_default_is('public', 'exercises', 'implements', '1', 'one implement unless said otherwise');
SELECT col_default_is('public', 'exercises', 'one_sided', 'false', 'not one-sided unless said otherwise');

SELECT fk_ok('public', 'exercises', 'user_id', 'public', 'profiles', 'id');
SELECT fk_ok('public', 'exercises', 'coach_id', 'public', 'profiles', 'id');

SELECT has_index('public'::name, 'exercises'::name, 'exercises_global_name_idx'::name);
SELECT has_index('public'::name, 'exercises'::name, 'exercises_user_name_idx'::name);
SELECT has_index('public'::name, 'exercises'::name, 'exercises_user_id_idx'::name);
SELECT has_index('public'::name, 'exercises'::name, 'exercises_movement_groups_idx'::name);
SELECT has_index('public'::name, 'exercises'::name, 'exercises_global_key_idx'::name);
SELECT has_index('public'::name, 'exercises'::name, 'exercises_coach_idx'::name);

SELECT index_is_unique('public'::name, 'exercises'::name, 'exercises_global_name_idx'::name);
SELECT index_is_unique('public'::name, 'exercises'::name, 'exercises_user_name_idx'::name);
SELECT index_is_unique('public'::name, 'exercises'::name, 'exercises_global_key_idx'::name);
SELECT has_check('public'::name, 'exercises'::name, 'exercises has a check constraint (global rows carry a key)');

SELECT lives_ok(
               $$
               INSERT INTO exercises (name, category, target, user_id, implements, one_sided)
               VALUES ('Weight Counts Check Split Squat', 'Dumbbell', 'Legs', create_test_profile('weight-counts-user'), 2, true)
               $$,
               'two implements, one side at a time, is allowed'
       );

SELECT throws_ok(
               $$
               INSERT INTO exercises (name, category, target, user_id, implements)
               VALUES ('Weight Counts Check Three', 'Dumbbell', 'Legs', create_test_profile('weight-counts-user'), 3)
               $$,
               '23514',
               NULL,
               'three implements are rejected'
       );

SELECT throws_ok(
               $$
               INSERT INTO exercises (name, category, target, user_id, implements)
               VALUES ('Weight Counts Check None', 'Dumbbell', 'Legs', create_test_profile('weight-counts-user'), 0)
               $$,
               '23514',
               NULL,
               'no implement is rejected'
       );

SELECT * FROM finish();

ROLLBACK;
