-- The hourly expiry picks the oldest messages, whoever they are for, by created_at.
-- CONCURRENTLY, alone in its file: the table holds rows, so reads and writes go on during the build,
-- and Flyway runs the file outside a transaction (keel-postgres:migrations).

CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_message_created_at ON encrypted_message (created_at);
