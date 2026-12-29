-- Numbers a person logs about their body, sealed on their device. The row says
-- nothing of what it holds, its kind and its date included. One taken away keeps
-- its row, emptied, so that a device that has it can be told.
--
-- Transaction ids belong to one cluster: a move to another one re-stamps
-- changed_xid (docs/2026-09-23.developer-api.md, Moving the database).

DROP TABLE IF EXISTS sealed_entries;

CREATE TABLE IF NOT EXISTS sealed_entries
(
    id          UUID PRIMARY KEY,
    user_id     TEXT        NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    content     TEXT,
    updated_at  TIMESTAMPTZ NOT NULL,
    removed_at  TIMESTAMPTZ,
    ahead_at    TIMESTAMPTZ,
    changed_xid XID8        NOT NULL DEFAULT pg_current_xact_id(),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT sealed_entries_removed_check CHECK ((removed_at IS NULL) = (content IS NOT NULL)),
    CONSTRAINT sealed_entries_content_check CHECK (char_length(content) BETWEEN 512 AND 16384)
);

CREATE INDEX IF NOT EXISTS sealed_entries_user_changed_idx ON sealed_entries (user_id, changed_xid, id);
CREATE INDEX IF NOT EXISTS sealed_entries_standing_idx ON sealed_entries (user_id, id) WHERE removed_at IS NULL;

COMMENT ON TABLE sealed_entries IS
    'What a person logs about their body, one entry a row, as ciphertext only their own devices can open';
COMMENT ON COLUMN sealed_entries.id IS 'Chosen by the device';
COMMENT ON COLUMN sealed_entries.user_id IS 'Whose entry it is, and the only one who can open it';
COMMENT ON COLUMN sealed_entries.content IS
    'Ciphertext, holding the kind, the date and the value; NULL once removed';
COMMENT ON COLUMN sealed_entries.updated_at IS
    'When it was last changed or removed, by the device''s clock and never ahead of the server''s; the later change stands';
COMMENT ON COLUMN sealed_entries.removed_at IS 'When it was taken away; NULL while it stands';
COMMENT ON COLUMN sealed_entries.ahead_at IS
    'The time the device gave for the last change that came from a clock running ahead; the same change sent again carries it, and is known by it';
COMMENT ON COLUMN sealed_entries.changed_xid IS
    'The transaction that last wrote the row, or last had a write lose to it';
COMMENT ON COLUMN sealed_entries.created_at IS 'When it first arrived';
COMMENT ON CONSTRAINT sealed_entries_removed_check ON sealed_entries IS 'A standing entry has its content, a removed one none';
COMMENT ON CONSTRAINT sealed_entries_content_check ON sealed_entries IS
    'At most 16 KB, and never as short as a bare value: the smallest padded size is 512';
COMMENT ON INDEX sealed_entries_user_changed_idx IS
    'One account''s entries in the order their changes finished, by transaction; also the cascade when it goes';
COMMENT ON INDEX sealed_entries_standing_idx IS 'Counting one account''s standing entries without reading them';
