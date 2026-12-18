-- Bounds the schema enforces itself (keel-postgres:schema-and-data), matching what the domain already
-- validates and the contracts state: subs at most 255 characters (slice3-message-envelope 1.1), the one
-- key algorithm, registration ids 1..16383 and device numbers from 1 (slice2-prekey-bundle), message
-- types 2 and 3, and the canonical conversation id (lowercase SHA-256 hex).
-- NOT VALID: new rows are checked at once with no scan under the exclusive lock; V6 validates the rows
-- already there (keel-postgres:migrations).

ALTER TABLE device
  ADD CONSTRAINT device_owner_sub_length CHECK (char_length(owner_sub) <= 255) NOT VALID,
  ADD CONSTRAINT device_algorithm_known CHECK (algorithm IN ('CURVE25519')) NOT VALID,
  ADD CONSTRAINT device_registration_id_range CHECK (registration_id BETWEEN 1 AND 16383) NOT VALID,
  ADD CONSTRAINT device_registration_id_not_null CHECK (registration_id IS NOT NULL) NOT VALID,
  ADD CONSTRAINT device_device_number_positive CHECK (device_number >= 1) NOT VALID;

ALTER TABLE encrypted_message
  ADD CONSTRAINT encrypted_message_sender_sub_length CHECK (char_length(sender_sub) <= 255) NOT VALID,
  ADD CONSTRAINT encrypted_message_recipient_sub_length CHECK (char_length(recipient_sub) <= 255) NOT VALID,
  ADD CONSTRAINT encrypted_message_conversation_id_hex CHECK (conversation_id ~ '^[0-9a-f]{64}$') NOT VALID,
  ADD CONSTRAINT encrypted_message_message_type_known CHECK (message_type IN (2, 3)) NOT VALID;
