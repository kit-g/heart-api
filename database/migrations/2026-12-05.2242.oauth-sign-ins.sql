-- A grant is every sign-in of one client by one account, and until now its
-- tokens didn't say which sign-in they came from. They do now, so one sign-in
-- can end without the others, and each keeps the scopes it was given.
-- The columns are only ever added: what they hold can't be made again.

ALTER TABLE IF EXISTS api_tokens
    ADD COLUMN IF NOT EXISTS sign_in_id UUID;

COMMENT ON COLUMN api_tokens.sign_in_id IS
    'The sign-in a grant''s token came from, shared with the refresh tokens of the same sign-in. NULL for a personal token, and for one issued before sign-ins were told apart';

ALTER TABLE IF EXISTS oauth_refresh_tokens
    ADD COLUMN IF NOT EXISTS sign_in_id UUID,
    ADD COLUMN IF NOT EXISTS scopes     TEXT[];

COMMENT ON COLUMN oauth_refresh_tokens.sign_in_id IS
    'The sign-in this token came from: one authorization code exchanged, and every rotation after it. NULL only on a token spent before sign-ins were told apart';
COMMENT ON COLUMN oauth_refresh_tokens.scopes IS
    'What this sign-in was given, which can be less than its grant holds';

-- Every refresh token still live is a sign-in of its own from here on. The
-- access token issued with it can't be told from another's and is left
-- without one; it lasts an hour.
UPDATE oauth_refresh_tokens
SET sign_in_id = uuidv7()
WHERE sign_in_id IS NULL
  AND rotated_at IS NULL;

-- What a sign-in holds is fixed as of now: its grant's newest access token's
-- scopes, which is what its next refresh would have been given, else the
-- grant's. A grant widened after this no longer widens it.
UPDATE oauth_refresh_tokens r
SET scopes = coalesce(
    (
        SELECT t.scopes
        FROM api_tokens t
        WHERE t.grant_id = r.grant_id
        ORDER BY t.id DESC
        LIMIT 1
    ),
    g.scopes
)
FROM oauth_grants g
WHERE g.id = r.grant_id
  AND r.scopes IS NULL;
