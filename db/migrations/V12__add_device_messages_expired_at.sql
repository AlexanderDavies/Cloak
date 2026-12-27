-- When the server last deleted an unconfirmed message, 30 days old, that this device could still have opened
-- (slice3-message-history 1.3). Null: never, or not since the device registered its current identity key. One time,
-- with no sender and no count; only the device's owner is told it.

ALTER TABLE device ADD COLUMN messages_expired_at timestamptz;
