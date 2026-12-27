-- Two registrations of one device at the same moment must not mix. Every registration raises the version, and one
-- that finds it raised since it read the device is refused (slice1-device-key-bundle 1.1).
-- New devices get a time-ordered id; the ids already given stay.
-- Both are catalog changes: the constant default rewrites no row, and SET DEFAULT is for new rows only.

ALTER TABLE device
  ADD COLUMN version bigint NOT NULL DEFAULT 0,
  ALTER COLUMN id SET DEFAULT uuidv7();
