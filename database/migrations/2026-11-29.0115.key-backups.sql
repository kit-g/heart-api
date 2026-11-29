-- An account's message and note keys, sealed with a recovery key only the person holds,
-- so a new device can read what was said once every other device is gone. Nothing here
-- can open it: the recovery key, and anything derived from it, never reaches the server.

DROP TABLE IF EXISTS key_backups;

CREATE TABLE IF NOT EXISTS key_backups
(
    user_id    TEXT PRIMARY KEY REFERENCES profiles (id) ON DELETE CASCADE,
    content    TEXT        NOT NULL,
    revision   UUID        NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT key_backups_content_check CHECK (char_length(content) BETWEEN 1 AND 1048576)
);

COMMENT ON TABLE key_backups IS 'One sealed backup of an account''s keys; a person who turns it off has no row';
COMMENT ON COLUMN key_backups.user_id IS 'Whose keys; the backup goes with the account';
COMMENT ON COLUMN key_backups.content IS 'Ciphertext, which nothing on the server can read';
COMMENT ON COLUMN key_backups.revision IS
    'Names this version of the backup, chosen by the device that wrote it and new on every write, so the same write sent twice is one write. Never a count: a backup turned off and on again is another backup, which may be sealed with another recovery key, and must not pass for the one before it';
COMMENT ON COLUMN key_backups.updated_at IS 'When this version was stored';
COMMENT ON CONSTRAINT key_backups_content_check ON key_backups IS 'A megabyte of text, which is some thousands of keys; a guard';
