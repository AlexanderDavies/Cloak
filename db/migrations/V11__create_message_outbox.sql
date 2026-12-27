-- Messages stored but not yet confirmed by Kafka. A row is written in the transaction that stores its message
-- and deleted once Kafka has the record, or with the message (ON DELETE CASCADE: a confirmed, expired or
-- replaced message has nothing left to publish). It names the message only: no sub, key or ciphertext.
-- available_at is when a publisher may next take the row: a claim or a failed publish moves it ahead, so the
-- rows of a publisher that died come free by themselves.
-- The table is new and empty, so its foreign key and index are created with it (keel-postgres:migrations).

CREATE TABLE message_outbox (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  message_id   uuid NOT NULL REFERENCES encrypted_message (id) ON DELETE CASCADE,
  traceparent  text CHECK (char_length(traceparent) <= 55),
  available_at timestamptz NOT NULL DEFAULT now(),
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX message_outbox_message_id_idx ON message_outbox (message_id);
