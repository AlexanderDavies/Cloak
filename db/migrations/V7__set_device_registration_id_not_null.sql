-- registration_id was nullable since V2, and PreKeyBundleQueryAdapter would serve a NULL as 0, outside the
-- contract's 1..16383. V6 validated CHECK (registration_id IS NOT NULL), so SET NOT NULL needs no scan; the
-- check is then redundant (keel-postgres:migrations).

ALTER TABLE device ALTER COLUMN registration_id SET NOT NULL;
ALTER TABLE device DROP CONSTRAINT device_registration_id_not_null;
