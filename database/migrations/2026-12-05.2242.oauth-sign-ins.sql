-- A grant is every sign-in of one client by one account, and until now its
-- tokens didn't say which sign-in they came from. They do now, so one sign-in
-- can end without the others, and each keeps the scopes it was given.
-- Tokens issued before this hold NULL in both and count as one sign-in.

ALTER TABLE IF EXISTS api_tokens
    DROP COLUMN IF EXISTS sign_in_id,
    ADD COLUMN IF NOT EXISTS sign_in_id UUID;

COMMENT ON COLUMN api_tokens.sign_in_id IS
    'The sign-in a grant''s token came from, shared with the refresh tokens of the same sign-in. NULL for a personal token, and for one issued before sign-ins were told apart';

ALTER TABLE IF EXISTS oauth_refresh_tokens
    DROP COLUMN IF EXISTS sign_in_id,
    DROP COLUMN IF EXISTS scopes,
    ADD COLUMN IF NOT EXISTS sign_in_id UUID,
    ADD COLUMN IF NOT EXISTS scopes TEXT[];

COMMENT ON COLUMN oauth_refresh_tokens.sign_in_id IS
    'The sign-in this token came from: one authorization code exchanged, and every rotation after it. NULL for a token issued before sign-ins were told apart';
COMMENT ON COLUMN oauth_refresh_tokens.scopes IS
    'What this sign-in was given, which can be less than its grant holds. NULL for a token issued before this was kept';
