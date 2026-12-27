package com.cloak.server.adapter.output.database.device;

/** SQL for the device query adapters, grouped here so they stay mapping logic. */
final class DeviceKeyQueries {

  private DeviceKeyQueries() {}

  static final String SELECT_DEVICE =
      """
      SELECT d.id, d.registration_id, d.device_number, d.public_key AS identity_key,
             s.key_id AS signed_key_id, s.public_key AS signed_pub, s.signature AS signed_sig
      FROM device d
      JOIN signed_prekey s ON s.device_id = d.id
      WHERE d.owner_sub = :ownerSub AND d.device_number = 1
      """;

  /**
   * {@code FOR SHARE} holds off a registration that would replace the key until the caller's
   * transaction ends, and lets other messages for the same device through.
   */
  static final String LOCK_IDENTITY_KEY =
      """
      SELECT public_key
      FROM device
      WHERE owner_sub = :ownerSub AND device_number = :deviceNumber
      FOR SHARE
      """;

  /**
   * Waits for another first registration of the device that is not committed yet, and returns no id
   * if there is one in the end. Naming the constraint keeps that apart from every other violation:
   * a key that another device has still fails.
   */
  static final String INSERT_DEVICE =
      """
      INSERT INTO device (owner_sub, device_number, public_key, algorithm, registration_id)
      VALUES (:ownerSub, :deviceNumber, :identityKey, 'CURVE25519', :registrationId)
      ON CONFLICT ON CONSTRAINT uq_device_owner_number DO NOTHING
      RETURNING id
      """;

  /**
   * The messages that expired were for the key being replaced. It does not ask whether a time is
   * set: an expiry that has noted one and not committed yet would be missed, not waited for.
   */
  static final String CLEAR_EXPIRY_ON_NEW_KEY =
      """
      UPDATE device SET messages_expired_at = NULL
      WHERE id = :id AND public_key <> :identityKey
      """;

  static final String SELECT_KYBER =
      """
      SELECT key_id, public_key, signature
      FROM kyber_prekey
      WHERE device_id = :deviceId
      """;

  /**
   * Atomically claims one unconsumed OTP: marks it consumed and returns its key material. {@code
   * FOR UPDATE SKIP LOCKED} stops two concurrent fetches from claiming the same row; the enclosing
   * transaction holds the lock until commit. Returns 0 rows (not an error) when the pool is empty.
   */
  static final String CLAIM_OTP =
      """
      UPDATE one_time_prekey SET consumed_at = now()
      WHERE (device_id, key_id) IN (
        SELECT device_id, key_id FROM one_time_prekey
        WHERE device_id = :deviceId AND consumed_at IS NULL
        ORDER BY key_id LIMIT 1
        FOR UPDATE SKIP LOCKED)
      RETURNING key_id, public_key;
      """;
}
