BEGIN;

SELECT plan(35);

SELECT has_table('public'::name, 'day_plans'::name);

SELECT columns_are(
               'public',
               'day_plans',
               ARRAY ['id', 'user_id', 'day', 'template_id', 'template', 'updated_at', 'removed_at', 'ahead_at', 'changed_xid', 'created_at', 'coach_id', 'coach_day', 'hidden_at', 'workout_id', 'stood_at', 'coach_removed_at']
       );

SELECT col_type_is('public'::name, 'day_plans'::name, 'id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'user_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'day'::name, 'date'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'template_id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'template'::name, 'jsonb'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'updated_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'removed_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'ahead_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'changed_xid'::name, 'xid8'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'created_at'::name, 'timestamp with time zone'::name);

SELECT col_type_is('public'::name, 'day_plans'::name, 'coach_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'coach_day'::name, 'date'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'hidden_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'workout_id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'stood_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'day_plans'::name, 'coach_removed_at'::name, 'timestamp with time zone'::name);

SELECT col_is_pk('public'::name, 'day_plans'::name, 'id'::name, 'id is the primary key');
SELECT col_not_null('public'::name, 'day_plans'::name, 'user_id'::name);
SELECT col_not_null('public'::name, 'day_plans'::name, 'updated_at'::name);
SELECT col_not_null('public'::name, 'day_plans'::name, 'changed_xid'::name);
SELECT col_not_null('public'::name, 'day_plans'::name, 'created_at'::name);

SELECT fk_ok('public', 'day_plans', 'user_id', 'public', 'profiles', 'id');
SELECT fk_ok('public', 'day_plans', 'coach_id', 'public', 'profiles', 'id');

SELECT has_index('public'::name, 'day_plans'::name, 'day_plans_user_changed_idx'::name);
SELECT has_index('public'::name, 'day_plans'::name, 'day_plans_coach_idx'::name);
SELECT has_index('public'::name, 'day_plans'::name, 'day_plans_workout_idx'::name);

SELECT lives_ok(
               $$
               INSERT INTO day_plans (id, user_id, day, template, updated_at)
               VALUES (uuidv7(), create_test_profile(), '2026-12-31', '{"exercises": []}', now())
               $$,
               'a plan has its workout'
       );
SELECT lives_ok(
               $$
               INSERT INTO day_plans (id, user_id, updated_at, removed_at)
               VALUES (uuidv7(), create_test_profile(), now(), now())
               $$,
               'a removed one has none, nor a day when it arrived first'
       );
SELECT throws_ok(
               $$
               INSERT INTO day_plans (id, user_id, template, updated_at)
               VALUES (uuidv7(), create_test_profile(), '{}', now())
               $$,
               '23514', NULL, 'a standing plan without a day is refused'
       );
SELECT throws_ok(
               $$
               INSERT INTO day_plans (id, user_id, day, updated_at)
               VALUES (uuidv7(), create_test_profile(), '2026-12-31', now())
               $$,
               '23514', NULL, 'a standing plan without a workout is refused'
       );
SELECT throws_ok(
               $$
               INSERT INTO day_plans (id, user_id, day, template, updated_at, workout_id)
               VALUES (uuidv7(), create_test_profile(), '2026-12-31', '{}', now(), uuidv7())
               $$,
               '23514', NULL, 'and so is a standing one that already became a workout'
       );
SELECT throws_ok(
               $$
               INSERT INTO day_plans (id, user_id, day, template, updated_at, coach_id)
               VALUES (uuidv7(), create_test_profile(), '2026-12-31', '{}', now(), create_test_profile())
               $$,
               '23514', NULL, 'a coach''s plan says where they put it'
       );
SELECT throws_ok(
               $$
               INSERT INTO day_plans (id, user_id, day, template, updated_at)
               VALUES (uuidv7(), create_test_profile(), '2026-12-31', '[]', now())
               $$,
               '23514', NULL, 'the workout is an object'
       );

SELECT * FROM finish();

ROLLBACK;
