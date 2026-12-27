-- Messages stored but not yet confirmed by Kafka. A row is written in the transaction that stores its message
-- and deleted once Kafka has the record, or with the message (ON DELETE CASCADE: a confirmed, expired or
-- replaced message has nothing left to publish). It names the message only: no sub, key or ciphertext.
-- available_at is when a publisher may next take the row: a claim or a failed publish moves it ahead, so the
-- rows of a publisher that died come free by themselves.
-- A message has one row at most (UNIQUE), whose index also serves the foreign key's cascade.
-- The table is new and empty, so its constraints are created with it (keel-postgres:migrations).

CREATE TABLE message_outbox (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  message_id   uuid NOT NULL UNIQUE REFERENCES encrypted_message (id) ON DELETE CASCADE,
  traceparent  text CHECK (char_length(traceparent) <= 55),
  available_at timestamptz NOT NULL DEFAULT now(),
  created_at   timestamptz NOT NULL DEFAULT now()
);
