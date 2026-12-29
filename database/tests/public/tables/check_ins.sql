BEGIN;

SELECT plan(33);

SELECT has_table('public'::name, 'check_ins'::name);

SELECT columns_are(
               'public',
               'check_ins',
               ARRAY [
                   'id',
                   'connection_id',
                   'client_id',
                   'due_on',
                   'content',
                   'sent_at',
                   'updated_at',
                   'removed_at',
                   'ahead_at',
                   'received_at',
                   'changed_xid',
                   'created_at'
                   ]
       );

SELECT col_type_is('public'::name, 'check_ins'::name, 'id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'connection_id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'client_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'due_on'::name, 'date'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'content'::name, 'text'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'sent_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'updated_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'removed_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'ahead_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'received_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'changed_xid'::name, 'xid8'::name);
SELECT col_type_is('public'::name, 'check_ins'::name, 'created_at'::name, 'timestamp with time zone'::name);

SELECT col_is_pk('public'::name, 'check_ins'::name, 'id'::name, 'id is the primary key');
SELECT col_not_null('public'::name, 'check_ins'::name, 'connection_id'::name);
SELECT col_not_null('public'::name, 'check_ins'::name, 'client_id'::name);
SELECT col_not_null('public'::name, 'check_ins'::name, 'sent_at'::name);
SELECT col_not_null('public'::name, 'check_ins'::name, 'updated_at'::name);
SELECT col_not_null('public'::name, 'check_ins'::name, 'received_at'::name);
SELECT col_not_null('public'::name, 'check_ins'::name, 'changed_xid'::name);

SELECT fk_ok('public', 'check_ins', 'connection_id', 'public', 'connections', 'id');
SELECT fk_ok('public', 'check_ins', 'client_id', 'public', 'profiles', 'id');

SELECT has_index('public'::name, 'check_ins'::name, 'check_ins_connection_changed_idx'::name);
SELECT has_index('public'::name, 'check_ins'::name, 'check_ins_client_idx'::name);

DO
$$
BEGIN
    PERFORM create_test_profile('ci-coach');
    PERFORM create_test_profile('ci-client');
    INSERT INTO connections (id, initiator_id, target_id, initiator_role, target_role, domain, status)
    VALUES ('019def00-0000-7000-8000-0000000000b1', 'ci-coach', 'ci-client', 'COACH', 'STUDENT', 'fitness', 'active');
END
$$;

CREATE OR REPLACE FUNCTION pg_temp.a_check_in(_content TEXT, _removed_at TIMESTAMPTZ) RETURNS VOID
    LANGUAGE sql
AS
$$
INSERT INTO check_ins (id, connection_id, client_id, content, sent_at, updated_at, removed_at)
VALUES (uuidv7(), '019def00-0000-7000-8000-0000000000b1', 'ci-client', _content, now(), now(), _removed_at)
$$;

SELECT lives_ok($$ SELECT pg_temp.a_check_in(repeat('A', 512), NULL) $$, 'a check-in, asked for or not');
SELECT lives_ok($$ SELECT pg_temp.a_check_in(NULL, now()) $$, 'one taken back holds nothing');
SELECT throws_ok($$ SELECT pg_temp.a_check_in(repeat('A', 512), now()) $$, '23514', NULL, 'and never keeps it');
SELECT throws_ok($$ SELECT pg_temp.a_check_in(NULL, NULL) $$, '23514', NULL, 'a standing one has its content');
SELECT throws_ok($$ SELECT pg_temp.a_check_in('63.2', NULL) $$, '23514', NULL, 'a bare value is refused');
SELECT throws_ok($$ SELECT pg_temp.a_check_in(repeat('A', 16385), NULL) $$, '23514', NULL, 'and one past 16 KB');

SELECT lives_ok($$ DELETE FROM profiles WHERE id = 'ci-coach' $$, 'a coach''s account goes');
SELECT is((SELECT count(*) FROM check_ins WHERE client_id = 'ci-client'), 0::bigint, 'and what they were sent with it');

SELECT * FROM finish();

ROLLBACK;
