BEGIN;

SELECT plan(18);

SELECT has_table('public'::name, 'key_backups'::name);

SELECT columns_are(
               'public',
               'key_backups',
               ARRAY [
                   'user_id',
                   'content',
                   'revision',
                   'updated_at'
                   ]
       );

SELECT has_pk('public'::name, 'key_backups'::name);
SELECT col_is_pk('public'::name, 'key_backups'::name, 'user_id'::name);

SELECT col_type_is('public'::name, 'key_backups'::name, 'user_id'::name, 'text'::name);
SELECT col_type_is('public'::name, 'key_backups'::name, 'content'::name, 'text'::name);
SELECT col_type_is('public'::name, 'key_backups'::name, 'revision'::name, 'uuid'::name);
SELECT col_type_is('public'::name, 'key_backups'::name, 'updated_at'::name, 'timestamp with time zone'::name);

SELECT col_not_null('public'::name, 'key_backups'::name, 'content'::name);
SELECT col_not_null('public'::name, 'key_backups'::name, 'revision'::name);
SELECT col_not_null('public'::name, 'key_backups'::name, 'updated_at'::name);

SELECT col_hasnt_default('public', 'key_backups', 'revision', 'the device that writes a version names it');
SELECT col_default_is('public', 'key_backups', 'updated_at', 'now()', 'stored when written');

SELECT fk_ok('public', 'key_backups', 'user_id', 'public', 'profiles', 'id');

DO
$$
BEGIN
    PERFORM create_test_profile('backup-a');
END
$$;

SELECT throws_ok(
               $$
               INSERT INTO key_backups (user_id, content, revision) VALUES ('backup-a', '', uuidv7())
               $$,
               '23514',
               NULL,
               'a backup holds something'
       );

SELECT throws_ok(
               $$
               INSERT INTO key_backups (user_id, content, revision) VALUES ('backup-a', repeat('x', 1048577), uuidv7())
               $$,
               '23514',
               NULL,
               'at most a megabyte of text'
       );

SELECT lives_ok(
               $$
               INSERT INTO key_backups (user_id, content, revision) VALUES ('backup-a', repeat('x', 1048576), uuidv7())
               $$,
               'a megabyte fits'
       );

DELETE FROM profiles WHERE id = 'backup-a';

SELECT is(
               (SELECT count(*) FROM key_backups WHERE user_id = 'backup-a'),
               0::bigint,
               'the backup goes with the account'
       );

SELECT * FROM finish();

ROLLBACK;
