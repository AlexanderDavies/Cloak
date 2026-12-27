package com.cloak.server.adapter.output.database.device;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Transactional;

/**
 * JPA adapter implementing {@link DeviceKeyRepositoryPort}. Upserts the device row by {@code
 * (ownerSub, deviceNumber)} and replaces all prekeys on every call. The time of the last message
 * expiry is cleared with SQL: {@link DeviceEntity} leaves it out, or JPA would write an old value
 * back.
 */
@Repository
class DeviceKeyRepositoryAdapter implements DeviceKeyRepositoryPort {
  private final SpringDataDeviceRepository devices;
  private final SpringDataSignedPreKeyRepository signed;
  private final SpringDataKyberPreKeyRepository kyber;
  private final SpringDataOneTimePreKeyRepository oneTime;
  private final JdbcClient jdbc;

  DeviceKeyRepositoryAdapter(
      SpringDataDeviceRepository devices,
      SpringDataSignedPreKeyRepository signed,
      SpringDataKyberPreKeyRepository kyber,
      SpringDataOneTimePreKeyRepository oneTime,
      JdbcClient jdbc) {
    this.devices = devices;
    this.signed = signed;
    this.kyber = kyber;
    this.oneTime = oneTime;
    this.jdbc = jdbc;
  }

  @Override
  @Transactional
  public void upsert(String ownerSub, DeviceKeyBundle bundle) {
    DeviceEntity device =
        devices
            .findByOwnerSubAndDeviceNumber(ownerSub, bundle.deviceNumber())
            .orElseGet(() -> new DeviceEntity(UUID.randomUUID(), ownerSub, bundle.deviceNumber()));
    // Before JPA writes the new key: afterwards the statement would find no difference.
    jdbc.sql(DeviceKeyQueries.CLEAR_EXPIRY_ON_NEW_KEY)
        .param("id", device.getId())
        .param("identityKey", bundle.identityKey())
        .update();
    device.setIdentityKey(bundle.identityKey());
    device.setRegistrationId(bundle.registrationId());
    devices.save(device);

    signed.deleteByDeviceId(device.getId());
    kyber.deleteByDeviceId(device.getId());
    oneTime.deleteByDeviceId(device.getId());
    // Flush deletes to the DB before inserting new rows so the PK constraint cannot fire
    // on the composite (device_id, key_id) if we are re-registering the same key ids.
    signed.flush();
    kyber.flush();
    oneTime.flush();
    signed.save(
        new SignedPreKeyEntity(
            device.getId(),
            bundle.signedPreKey().keyId(),
            bundle.signedPreKey().publicKey(),
            bundle.signedPreKey().signature()));
    kyber.save(
        new KyberPreKeyEntity(
            device.getId(),
            bundle.kyberPreKey().keyId(),
            bundle.kyberPreKey().publicKey(),
            bundle.kyberPreKey().signature()));
    bundle
        .oneTimePreKeys()
        .forEach(
            otp ->
                oneTime.save(
                    new OneTimePreKeyEntity(device.getId(), otp.keyId(), otp.publicKey())));
  }
}
