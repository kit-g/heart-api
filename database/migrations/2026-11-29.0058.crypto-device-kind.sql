-- What kind of device a device is, as it said itself when it published, so its owner
-- can tell their devices apart.

ALTER TABLE IF EXISTS crypto_devices
    DROP COLUMN IF EXISTS kind,
    ADD COLUMN IF NOT EXISTS kind TEXT
        CONSTRAINT crypto_devices_kind_check CHECK (kind IN ('iphone', 'ipad', 'android_phone', 'android_tablet'));

COMMENT ON COLUMN crypto_devices.kind IS
    'What kind of device it is, in its own words; NULL for one that never said. Personal data, however small';
COMMENT ON CONSTRAINT crypto_devices_kind_check ON crypto_devices IS
    'One of a few kinds, so neither a model nor a name someone typed can be kept here';
