-- Validates V8's check against the rows already there. VALIDATE takes a SHARE UPDATE EXCLUSIVE lock, so
-- reads and writes go on during the scan (keel-postgres:migrations).

ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_recipient_identity_key_length;
