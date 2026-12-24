-- An assisted exercise's weight is help, so its base can come down to none.

ALTER TABLE IF EXISTS program_bases
    DROP CONSTRAINT IF EXISTS program_bases_value_check,
    ADD CONSTRAINT program_bases_value_check
        CHECK (value >= 0);

COMMENT ON CONSTRAINT program_bases_value_check ON program_bases IS
    'Zero is an assisted exercise with no help left';
