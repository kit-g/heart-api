-- The workout archive says what it is for. It reads like a tombstone table that
-- kept too much; it is the full archive, and keeping the whole workout is the point.

COMMENT ON TABLE archive.deleted_workouts IS
    'Every deleted workout, kept whole: a full archive on purpose, for analytics. Nothing removes a row';
