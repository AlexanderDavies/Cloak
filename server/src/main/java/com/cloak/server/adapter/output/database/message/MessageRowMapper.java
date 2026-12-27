package com.cloak.server.adapter.output.database.message;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import org.springframework.stereotype.Component;

@Component
class MessageRowMapper {

  Message toDomain(EncryptedMessageEntity e) {
    return Message.create(
        new MessageId(e.getId().toString()),
        e.getSenderSub(),
        e.getRecipientSub(),
        e.getConversationId(),
        e.getSenderDeviceId(),
        e.getRecipientDeviceId(),
        e.getMessageType(),
        new Ciphertext(e.getCiphertext()),
        e.getRecipientIdentityKey());
  }
}
