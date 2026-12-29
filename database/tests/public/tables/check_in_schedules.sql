BEGIN;

SELECT plan(31);

SELECT has_table('public'::name, 'check_in_schedules'::name);

SELECT columns_are(
               'public',
               'check_in_schedules',
               ARRAY [
                   'connection_id',
                   'every',
                   'starts_on',
                   'content',
                   'asked_since',
                   'updated_at',
                   'removed_at',
                   'ahead_at',
                   'received_at',
                   'created_at',
                   'reminders',
                   'reminders_at',
                   'reminded_on'
                   ]
       );

SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'connection_id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'every'::name, 'text'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'starts_on'::name, 'date'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'content'::name, 'text'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'asked_since'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'updated_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'removed_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'ahead_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'received_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'created_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'reminders'::name, 'boolean'::name);
SELECT col_default_is('public', 'check_in_schedules', 'reminders', 'false', 'nobody is reminded until they ask');
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'reminders_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_in_schedules'::name, 'reminded_on'::name, 'date'::name);

SELECT col_is_pk('public'::name, 'check_in_schedules'::name, 'connection_id'::name, 'one schedule a connection');
SELECT col_not_null('public'::name, 'check_in_schedules'::name, 'every'::name);
SELECT col_not_null('public'::name, 'check_in_schedules'::name, 'starts_on'::name);
SELECT col_not_null('public'::name, 'check_in_schedules'::name, 'asked_since'::name);
SELECT col_not_null('public'::name, 'check_in_schedules'::name, 'updated_at'::name);
SELECT col_not_null('public'::name, 'check_in_schedules'::name, 'received_at'::name);

SELECT fk_ok('public', 'check_in_schedules', 'connection_id', 'public', 'connections', 'id');

DO
$$
BEGIN
    PERFORM create_test_profile('sched-coach');
    PERFORM create_test_profile('sched-client');
    INSERT INTO connections (id, initiator_id, target_id, initiator_role, target_role, domain, status)
    VALUES ('019def00-0000-7000-8000-0000000000a1', 'sched-coach', 'sched-client', 'COACH', 'STUDENT', 'fitness', 'active');
END
$$;

CREATE OR REPLACE FUNCTION pg_temp.a_schedule(_every TEXT, _content TEXT, _removed_at TIMESTAMPTZ) RETURNS VOID
    LANGUAGE sql
AS
$$
INSERT INTO check_in_schedules (connection_id, every, starts_on, content, asked_since, updated_at, removed_at)
VALUES ('019def00-0000-7000-8000-0000000000a1', _every, '2027-01-04', _content, now(), now(), _removed_at)
$$;

SELECT throws_ok($$ SELECT pg_temp.a_schedule('Every week', repeat('A', 512), NULL) $$, '23514', NULL, 'how often is one word');
SELECT throws_ok($$ SELECT pg_temp.a_schedule('week', 'waist, hips', NULL) $$, '23514', NULL, 'a readable list is refused');
SELECT throws_ok($$ SELECT pg_temp.a_schedule('week', repeat('A', 8192), NULL) $$, '23514', NULL, 'and a very long one');
SELECT throws_ok($$ SELECT pg_temp.a_schedule('week', NULL, NULL) $$, '23514', NULL, 'a standing one has its content');
SELECT throws_ok($$ SELECT pg_temp.a_schedule('week', repeat('A', 512), now()) $$, '23514', NULL, 'a stopped one none');
SELECT lives_ok($$ SELECT pg_temp.a_schedule('week', repeat('A', 512), NULL) $$, 'a schedule');
SELECT throws_ok($$ SELECT pg_temp.a_schedule('month', repeat('A', 512), NULL) $$, '23505', NULL, 'and no second one');

SELECT lives_ok(
               $$
               DELETE FROM profiles WHERE id = 'sched-coach'
               $$,
               'a coach''s account goes, schedule and all'
       );

SELECT * FROM finish();

ROLLBACK;
