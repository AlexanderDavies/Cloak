-- GET /v1/messages asks with every page whether any message for the caller names a key they have
-- since replaced. Partial: rows that name no key can never answer yes.
-- CONCURRENTLY, alone in its file: the table holds rows, so reads and writes go on during the build,
-- and Flyway runs the file outside a transaction (keel-postgres:migrations).

CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_message_recipient_key
  ON encrypted_message (recipient_sub, recipient_identity_key)
  WHERE recipient_identity_key IS NOT NULL;
