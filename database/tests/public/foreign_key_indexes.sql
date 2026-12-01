-- Every foreign key can find the rows that point at a row, as a schema invariant.
-- Deleting or re-keying the row a key points at looks those rows up, to cascade,
-- clear or refuse, and with no index led by the key's first column that is a scan
-- of the whole table for each row deleted. A partial index counts only when it
-- leaves out nothing but that column's NULLs: the lookup can't use one that leaves
-- out anything else. A key that fails here needs an index, not an exemption.
BEGIN;

SELECT plan(1);

SELECT is_empty(
               $$
               SELECT c.conrelid::regclass || '.' || a.attname || ' -> ' || c.confrelid::regclass
               FROM pg_constraint c
               JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
               JOIN pg_namespace n ON n.oid = c.connamespace
               WHERE c.contype = 'f'
                 AND n.nspname NOT IN ('pg_catalog', 'information_schema')
                 AND NOT EXISTS (
                   SELECT 1
                   FROM pg_index i
                   WHERE i.indrelid = c.conrelid
                     AND i.indkey[0] = c.conkey[1]
                     AND (
                       i.indpred IS NULL
                       OR pg_get_expr(i.indpred, i.indrelid) = '(' || quote_ident(a.attname) || ' IS NOT NULL)'
                     )
                 )
               ORDER BY 1
               $$,
               'every foreign key''s first column leads an index its lookups can use'
       );

SELECT * FROM finish();
ROLLBACK;
