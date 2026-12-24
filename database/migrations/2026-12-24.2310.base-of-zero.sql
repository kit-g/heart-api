-- An assisted exercise's weight is help, so its base can come down to none.

ALTER TABLE IF EXISTS program_bases
    DROP CONSTRAINT IF EXISTS program_bases_value_check,
    ADD CONSTRAINT program_bases_value_check
        CHECK (value >= 0);

COMMENT ON CONSTRAINT program_bases_value_check ON program_bases IS
    'Zero is an assisted exercise with no help left';
COMMENT ON COLUMN program_bases.value IS
    'A training max or working weight in kilograms, a duration in seconds, a distance in kilometres, or the reps added to each set, per the rule';
