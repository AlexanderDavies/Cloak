-- The recipient identity key the sender says the ciphertext was made for (slice3-message-envelope 1.2),
-- so messages for a key since replaced can be left out of the backlog. A public key the server already
-- hands out in the prekey bundle. Null when the frame named none.
-- NOT VALID, then validated (keel-postgres:migrations).

ALTER TABLE encrypted_message ADD COLUMN recipient_identity_key BYTEA;
ALTER TABLE encrypted_message
  ADD CONSTRAINT encrypted_message_recipient_identity_key_length
  CHECK (octet_length(recipient_identity_key) = 33) NOT VALID;
ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_recipient_identity_key_length;
