-- What a coach asks a client for, how often, and what the client sent. What is asked
-- and what is answered are ciphertext only the two people's devices can open; a row
-- says when, and never what.
--
-- Transaction ids belong to one cluster: a move to another one re-stamps
-- changed_xid (docs/2026-09-23.developer-api.md, Moving the database).

DROP TABLE IF EXISTS check_in_schedules;

CREATE TABLE IF NOT EXISTS check_in_schedules
(
    connection_id UUID PRIMARY KEY REFERENCES connections (id) ON DELETE CASCADE,
    every         TEXT        NOT NULL,
    starts_on     DATE        NOT NULL,
    content       TEXT,
    asked_since   TIMESTAMPTZ NOT NULL,
    updated_at    TIMESTAMPTZ NOT NULL,
    removed_at    TIMESTAMPTZ,
    ahead_at      TIMESTAMPTZ,
    received_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT check_in_schedules_every_check CHECK (every ~ '^[a-z][a-z0-9_]{0,31}$'),
    CONSTRAINT check_in_schedules_removed_check CHECK ((removed_at IS NULL) = (content IS NOT NULL)),
    CONSTRAINT check_in_schedules_content_check CHECK (char_length(content) BETWEEN 512 AND 4096)
);

COMMENT ON TABLE check_in_schedules IS 'How often a coach asks a client for a check-in; one a connection';
COMMENT ON COLUMN check_in_schedules.connection_id IS 'The coaching connection it is for';
COMMENT ON COLUMN check_in_schedules.every IS 'How often, such as week or half_month';
COMMENT ON COLUMN check_in_schedules.starts_on IS 'The first date one is due, a calendar day of the client''s';
COMMENT ON COLUMN check_in_schedules.content IS
    'Ciphertext, holding which fields a check-in asks for; NULL once stopped';
COMMENT ON COLUMN check_in_schedules.asked_since IS
    'When the coach last set its dates; one that passed before then was never asked for';
COMMENT ON COLUMN check_in_schedules.updated_at IS
    'When it was last changed or stopped, by the device''s clock and never ahead of the server''s; the later change stands';
COMMENT ON COLUMN check_in_schedules.removed_at IS 'When the coach stopped it; NULL while it stands';
COMMENT ON COLUMN check_in_schedules.ahead_at IS
    'The time the device gave for the last change that came from a clock running ahead; the same change sent again carries it, and is known by it';
COMMENT ON COLUMN check_in_schedules.received_at IS
    'When what stands arrived; one from before the connection was last accepted belongs to a coaching that ended';
COMMENT ON COLUMN check_in_schedules.created_at IS 'When the first one arrived';
COMMENT ON CONSTRAINT check_in_schedules_every_check ON check_in_schedules IS 'A snake_case word of at most 32 characters';
COMMENT ON CONSTRAINT check_in_schedules_removed_check ON check_in_schedules IS
    'A standing schedule has its content, a stopped one none';
COMMENT ON CONSTRAINT check_in_schedules_content_check ON check_in_schedules IS
    'At most 4 KB, since a coach reads every client''s at once, and never as short as a readable list';

DROP TABLE IF EXISTS check_ins;

CREATE TABLE IF NOT EXISTS check_ins
(
    id            UUID PRIMARY KEY,
    connection_id UUID        NOT NULL REFERENCES connections (id) ON DELETE CASCADE,
    client_id     TEXT        NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    due_on        DATE,
    content       TEXT,
    sent_at       TIMESTAMPTZ NOT NULL,
    updated_at    TIMESTAMPTZ NOT NULL,
    removed_at    TIMESTAMPTZ,
    ahead_at      TIMESTAMPTZ,
    received_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    changed_xid   XID8        NOT NULL DEFAULT pg_current_xact_id(),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT check_ins_removed_check CHECK ((removed_at IS NULL) = (content IS NOT NULL)),
    CONSTRAINT check_ins_content_check CHECK (char_length(content) BETWEEN 512 AND 16384)
);

CREATE INDEX IF NOT EXISTS check_ins_connection_changed_idx ON check_ins (connection_id, changed_xid, id);
CREATE INDEX IF NOT EXISTS check_ins_client_idx ON check_ins (client_id, id);

COMMENT ON TABLE check_ins IS
    'What a client sent their coach, as ciphertext only the two people''s devices can open; a copy of its own, linked to no entry';
COMMENT ON COLUMN check_ins.id IS 'Chosen by the device';
COMMENT ON COLUMN check_ins.connection_id IS 'The coaching connection it was sent on';
COMMENT ON COLUMN check_ins.client_id IS
    'Who sent it; the two people''s roles on a connection can turn around, and this doesn''t';
COMMENT ON COLUMN check_ins.due_on IS 'The due date it answers; NULL for one nobody asked for, and once taken back';
COMMENT ON COLUMN check_ins.content IS 'Ciphertext, holding the values and the note; NULL once taken back';
COMMENT ON COLUMN check_ins.sent_at IS 'When it was first sent, or sent again after being taken back';
COMMENT ON COLUMN check_ins.updated_at IS
    'When it was last changed or taken back, by the device''s clock and never ahead of the server''s; the later change stands';
COMMENT ON COLUMN check_ins.removed_at IS 'When the client took it back; NULL while it stands';
COMMENT ON COLUMN check_ins.ahead_at IS
    'The time the device gave for the last change that came from a clock running ahead; the same change sent again carries it, and is known by it';
COMMENT ON COLUMN check_ins.received_at IS
    'When what stands arrived; a coach reads only what arrived since the connection was last accepted';
COMMENT ON COLUMN check_ins.changed_xid IS
    'The transaction that last wrote the row, or last had a write lose to it';
COMMENT ON COLUMN check_ins.created_at IS 'When it first arrived';
COMMENT ON CONSTRAINT check_ins_removed_check ON check_ins IS 'A standing check-in has its content, one taken back none';
COMMENT ON CONSTRAINT check_ins_content_check ON check_ins IS
    'At most 16 KB, and never as short as a bare value: the smallest padded size is 512';
COMMENT ON INDEX check_ins_connection_changed_idx IS
    'One connection''s check-ins in the order their changes finished, by transaction; also the cascade when it goes';
COMMENT ON INDEX check_ins_client_idx IS 'What one person sent; also the cascade when their account goes';
