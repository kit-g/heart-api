BEGIN;

SELECT plan(22);

SELECT has_table('public'::name, 'sealed_entries'::name);

SELECT columns_are(
               'public',
               'sealed_entries',
               ARRAY ['id', 'user_id', 'content', 'updated_at', 'removed_at', 'ahead_at', 'changed_xid', 'created_at']
       );

SELECT col_type_is('public'::name, 'sealed_entries'::name, 'id'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'user_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'content'::name, 'text'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'updated_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'removed_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'ahead_at'::name, 'timestamp with time zone'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'changed_xid'::name, 'xid8'::name);
SELECT col_type_is('public'::name, 'sealed_entries'::name, 'created_at'::name, 'timestamp with time zone'::name);

SELECT col_is_pk('public'::name, 'sealed_entries'::name, 'id'::name, 'id is the primary key');
SELECT col_not_null('public'::name, 'sealed_entries'::name, 'user_id'::name);
SELECT col_not_null('public'::name, 'sealed_entries'::name, 'updated_at'::name);
SELECT col_not_null('public'::name, 'sealed_entries'::name, 'changed_xid'::name);

SELECT fk_ok('public', 'sealed_entries', 'user_id', 'public', 'profiles', 'id');

SELECT has_index('public'::name, 'sealed_entries'::name, 'sealed_entries_user_changed_idx'::name);
SELECT has_index('public'::name, 'sealed_entries'::name, 'sealed_entries_standing_idx'::name);

SELECT lives_ok(
               $$
               INSERT INTO sealed_entries (id, user_id, content, updated_at)
               VALUES (uuidv7(), create_test_profile(), repeat('A', 512), now())
               $$,
               'an entry has its content'
       );
SELECT lives_ok(
               $$
               INSERT INTO sealed_entries (id, user_id, updated_at, removed_at)
               VALUES (uuidv7(), create_test_profile(), now(), now())
               $$,
               'a removed one has none'
       );
SELECT throws_ok(
               $$
               INSERT INTO sealed_entries (id, user_id, content, updated_at, removed_at)
               VALUES (uuidv7(), create_test_profile(), repeat('A', 512), now(), now())
               $$,
               '23514', NULL, 'and never keeps it'
       );
SELECT throws_ok(
               $$
               INSERT INTO sealed_entries (id, user_id, updated_at)
               VALUES (uuidv7(), create_test_profile(), now())
               $$,
               '23514', NULL, 'a standing entry without content is refused'
       );
SELECT throws_ok(
               $$
               INSERT INTO sealed_entries (id, user_id, content, updated_at)
               VALUES (uuidv7(), create_test_profile(), '63.2', now())
               $$,
               '23514', NULL, 'and so is a bare value'
       );

SELECT * FROM finish();

ROLLBACK;
