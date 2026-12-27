package com.cloak.server.adapter.output.database.device;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.usecase.ConcurrentRegistrationException;
import jakarta.persistence.EntityManager;
import jakarta.persistence.LockModeType;
import jakarta.persistence.OptimisticLockException;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Transactional;

/**
 * JPA adapter implementing {@link DeviceKeyRepositoryPort}. Upserts the device row by {@code
 * (ownerSub, deviceNumber)} and replaces all prekeys on every call. The time of the last message
 * expiry is cleared with SQL: {@link DeviceEntity} leaves it out, or JPA would write an old value
 * back.
 *
 * <p>The device row is written before any prekey is touched. A second registration of the device
 * therefore waits there for the first one to end, and then finds that its version is out of date.
 */
@Repository
class DeviceKeyRepositoryAdapter implements DeviceKeyRepositoryPort {
  private final SpringDataDeviceRepository devices;
  private final SpringDataSignedPreKeyRepository signed;
  private final SpringDataKyberPreKeyRepository kyber;
  private final SpringDataOneTimePreKeyRepository oneTime;
  private final EntityManager entities;
  private final JdbcClient jdbc;

  DeviceKeyRepositoryAdapter(
      SpringDataDeviceRepository devices,
      SpringDataSignedPreKeyRepository signed,
      SpringDataKyberPreKeyRepository kyber,
      SpringDataOneTimePreKeyRepository oneTime,
      EntityManager entities,
      JdbcClient jdbc) {
    this.devices = devices;
    this.signed = signed;
    this.kyber = kyber;
    this.oneTime = oneTime;
    this.entities = entities;
    this.jdbc = jdbc;
  }

  @Override
  @Transactional
  public void upsert(String ownerSub, DeviceKeyBundle bundle) {
    UUID deviceId =
        devices
            .findByOwnerSubAndDeviceNumber(ownerSub, bundle.deviceNumber())
            .map(device -> update(device, bundle))
            .orElseGet(() -> insert(ownerSub, bundle));

    signed.deleteByDeviceId(deviceId);
    kyber.deleteByDeviceId(deviceId);
    oneTime.deleteByDeviceId(deviceId);
    // Flush deletes to the DB before inserting new rows so the PK constraint cannot fire
    // on the composite (device_id, key_id) if we are re-registering the same key ids.
    signed.flush();
    kyber.flush();
    oneTime.flush();
    signed.save(
        new SignedPreKeyEntity(
            deviceId,
            bundle.signedPreKey().keyId(),
            bundle.signedPreKey().publicKey(),
            bundle.signedPreKey().signature()));
    kyber.save(
        new KyberPreKeyEntity(
            deviceId,
            bundle.kyberPreKey().keyId(),
            bundle.kyberPreKey().publicKey(),
            bundle.kyberPreKey().signature()));
    bundle
        .oneTimePreKeys()
        .forEach(
            otp -> oneTime.save(new OneTimePreKeyEntity(deviceId, otp.keyId(), otp.publicKey())));
  }

  private UUID insert(String ownerSub, DeviceKeyBundle bundle) {
    return jdbc.sql(DeviceKeyQueries.INSERT_DEVICE)
        .param("ownerSub", ownerSub)
        .param("deviceNumber", bundle.deviceNumber())
        .param("identityKey", bundle.identityKey())
        .param("registrationId", bundle.registrationId())
        .query(UUID.class)
        .optional()
        .orElseThrow(ConcurrentRegistrationException::new);
  }

  private UUID update(DeviceEntity device, DeviceKeyBundle bundle) {
    try {
      // PESSIMISTIC_: raises the version now. OPTIMISTIC_FORCE_INCREMENT would do it at the commit,
      // too late to hold off a second bundle with the same identity key.
      // Saving a changed identity key or registration id below raises it once more; only that it
      // rises matters.
      entities.lock(device, LockModeType.PESSIMISTIC_FORCE_INCREMENT);
    } catch (OptimisticLockException e) {
      throw new ConcurrentRegistrationException();
    }
    // Before JPA writes the new key: afterwards the statement would find no difference.
    jdbc.sql(DeviceKeyQueries.CLEAR_EXPIRY_ON_NEW_KEY)
        .param("id", device.getId())
        .param("identityKey", bundle.identityKey())
        .update();
    device.setIdentityKey(bundle.identityKey());
    device.setRegistrationId(bundle.registrationId());
    devices.saveAndFlush(device);
    return device.getId();
  }
}
