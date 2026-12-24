package com.cloak.server.domain.message;

/** Routing-metadata + opaque ciphertext. No plaintext field, no decrypt (§0.6.3). */
public final class Message {
  private final MessageId id;
  private final String senderSub;
  private final String recipientSub;
  private final String conversationId;
  private final int senderDeviceId;
  private final int recipientDeviceId;
  private final int messageType;
  private final Ciphertext ciphertext;
  private final byte[] recipientIdentityKey;

  private Message(
      MessageId id,
      String senderSub,
      String recipientSub,
      String conversationId,
      int senderDeviceId,
      int recipientDeviceId,
      int messageType,
      Ciphertext ciphertext,
      byte[] recipientIdentityKey) {
    this.id = id;
    this.senderSub = senderSub;
    this.recipientSub = recipientSub;
    this.conversationId = conversationId;
    this.senderDeviceId = senderDeviceId;
    this.recipientDeviceId = recipientDeviceId;
    this.messageType = messageType;
    this.ciphertext = ciphertext;
    this.recipientIdentityKey = copy(recipientIdentityKey);
  }

  /**
   * Factory for a routed message.
   *
   * @param id message identity
   * @param senderSub authenticated sender {@code sub}
   * @param recipientSub recipient {@code sub}
   * @param conversationId {@link ConversationId#canonical(String, String)} identifying the 1:1
   *     conversation this message belongs to
   * @param senderDeviceId libsignal integer device number of the sender
   * @param recipientDeviceId libsignal integer device number of the recipient
   * @param messageType {@code 2} = normal SignalMessage, {@code 3} = PreKeySignalMessage
   * @param ciphertext opaque encrypted payload
   * @param recipientIdentityKey the recipient's public identity key the ciphertext was made for, or
   *     null when the sender named none
   * @return the assembled message
   */
  public static Message create(
      MessageId id,
      String senderSub,
      String recipientSub,
      String conversationId,
      int senderDeviceId,
      int recipientDeviceId,
      int messageType,
      Ciphertext ciphertext,
      byte[] recipientIdentityKey) {
    return new Message(
        id,
        senderSub,
        recipientSub,
        conversationId,
        senderDeviceId,
        recipientDeviceId,
        messageType,
        ciphertext,
        recipientIdentityKey);
  }

  /** Returns the message identity. */
  public MessageId id() {
    return id;
  }

  /** Returns the authenticated sender {@code sub}. */
  public String senderSub() {
    return senderSub;
  }

  /** Returns the recipient {@code sub}. */
  public String recipientSub() {
    return recipientSub;
  }

  /** Returns the canonical id of the 1:1 conversation this message belongs to. */
  public String conversationId() {
    return conversationId;
  }

  /** Returns the libsignal integer device number of the sender. */
  public int senderDeviceId() {
    return senderDeviceId;
  }

  /** Returns the libsignal integer device number of the recipient. */
  public int recipientDeviceId() {
    return recipientDeviceId;
  }

  /**
   * Returns the message type discriminator: {@code 2} = normal SignalMessage, {@code 3} =
   * PreKeySignalMessage.
   */
  public int messageType() {
    return messageType;
  }

  /** Returns the opaque ciphertext. */
  public Ciphertext ciphertext() {
    return ciphertext;
  }

  /** Returns the recipient identity key the ciphertext was made for, or null if none was named. */
  public byte[] recipientIdentityKey() {
    return copy(recipientIdentityKey);
  }

  private static byte[] copy(byte[] key) {
    return key == null ? null : key.clone();
  }
}
