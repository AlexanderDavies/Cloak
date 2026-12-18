-- Validates V5's checks against the rows already there. VALIDATE takes a SHARE UPDATE EXCLUSIVE lock, so
-- reads and writes go on during the scan (keel-postgres:migrations).

ALTER TABLE device VALIDATE CONSTRAINT device_owner_sub_length;
ALTER TABLE device VALIDATE CONSTRAINT device_algorithm_known;
ALTER TABLE device VALIDATE CONSTRAINT device_registration_id_range;
ALTER TABLE device VALIDATE CONSTRAINT device_registration_id_not_null;
ALTER TABLE device VALIDATE CONSTRAINT device_device_number_positive;

ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_sender_sub_length;
ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_recipient_sub_length;
ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_conversation_id_hex;
ALTER TABLE encrypted_message VALIDATE CONSTRAINT encrypted_message_message_type_known;
