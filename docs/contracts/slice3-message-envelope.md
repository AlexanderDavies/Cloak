# Slice 3 — Message envelope (WebSocket)

**Version:** 1.7

Supersedes `slice2-message-envelope.md`. The Slice 3 envelope adds a deterministic
`conversationId` so the server can group messages into a conversation without ever
seeing plaintext, and gives the local (SQLCipher) history — now authoritative for
relaunch/restore — a stable grouping key.

## Changes from Slice 2

| Field | Slice 2 | Slice 3 |
|-------|---------|---------|
| `conversationId` | absent | **added** (inbound + delivery) — canonical hash of the two member subs; server-validated, frame dropped on mismatch |

No other field changes. `fromSub` remains server-stamped-only on the delivery frame,
as in Slice 2.

## Canonical conversation id

```
conversationId = lowercaseHex( SHA-256( UTF8( members.sorted().joined(separator: ":") ) ) )
```

For a 1:1 conversation, `members = [senderSub, recipientSub]`. Sort lexicographically by
Unicode scalar (ascending), join with a single `:`, SHA-256, lowercase hex. Sorting first
makes the id order-independent — either participant computes the same value regardless of
who is `sender` and who is `recipient` in a given message.

This is a pure function of the two participant `sub`s (both of which the server already
sees on every message), so both client and server can compute it independently — see
`docs/plans/2026-07-29-slice-3-double-ratchet-history.md` (Global Constraints)
for the shared source-of-truth statement of this algorithm.

## Inbound frame (client → server, over `/ws`)

```json
{
  "messageId":      "uuid",
  "toSub":          "string (Keycloak sub of recipient)",
  "toDeviceId":     1,
  "fromDeviceId":   1,
  "messageType":    3,
  "conversationId": "string (lowercase sha256 hex, 64 chars)",
  "ciphertext":     "base64 (opaque Signal ciphertext, never decrypted by the server)",
  "toIdentityKey":  "base64 (33 bytes; optional) the recipient's public identity key the ciphertext was made for"
}
```

There is still **no `fromSub` field** in the inbound frame (unchanged from Slice 2) — the
server derives the sender identity from the validated JWT `sub` claim on the authenticated
WebSocket session.

The server **validates** `conversationId` server-side: it recomputes the canonical hash from
the authenticated sender `sub` and the frame's `toSub`, and **drops the frame** (no delivery,
no persisted row) if the client-supplied value does not match. The client cannot use this
field to misroute or misgroup a message; it is checked, not trusted.

`toIdentityKey` (1.2) is optional. When present and different from the recipient device's current `identityKey`, or when
the recipient has no device, the server neither stores nor delivers the message and answers `recipientKeysChanged`. When
absent, the message is accepted unchecked. A value that is not base64 of 33 bytes makes the frame invalid. The delivery
frame does not carry it.

### Repeated messages and size (1.4)

A client may send a message again with the same `messageId`. While the first copy is stored, the server keeps it, answers
`accepted` and does not deliver it a second time, even if the ciphertext differs. If the stored copy was made for an
identity key the recipient has since replaced, a new one that names the current key in `toIdentityKey` takes its place. A `messageId` stored for another sender,
recipient or recipient device is answered `rejected`.

A frame may be up to 64 KB (65,536 bytes of UTF-8). A larger one closes the connection.

### `messageType` values

| Value | Meaning |
|-------|---------|
| `2` | `SignalMessage` — normal message in an established session. |
| `3` | `PreKeySignalMessage` — first message in a new session; triggers X3DH key agreement on the recipient's side. |

### `ciphertext` contents

`ciphertext` is base64 of the encrypted inner payload `{ sentAt, text }` (see
`app/Cloak/Foundation/Encryption/MessageContent.swift`, Task C2). `sentAt` is the
sender-authoritative send timestamp and drives display order on both ends; it never travels
as cleartext metadata. It is the number of milliseconds since 1970-01-01 00:00 UTC, written as a whole JSON number (1.6);
readers also accept a fraction, which older apps write. The server never decrypts `ciphertext` and has no visibility into
`sentAt` or `text`.

## Delivery frame (server → recipient, over `/ws`)

```json
{
  "messageId":      "uuid",
  "toSub":          "string (Keycloak sub of recipient)",
  "fromSub":        "string (Keycloak sub of sender — server-stamped, NOT client-supplied)",
  "toDeviceId":     1,
  "fromDeviceId":   1,
  "messageType":    3,
  "conversationId": "string (lowercase sha256 hex, 64 chars)",
  "ciphertext":     "base64 (forwarded unchanged, never decrypted by the server)"
}
```

`conversationId` is forwarded unchanged from the (now-validated) inbound frame. `fromSub`
is set server-side from the authenticated sender `sub`, unchanged from Slice 2.

Delivery is **at least once** (1.4): the same message can arrive twice over `/ws`, or over `/ws` and `GET /v1/messages`. The
client skips a `messageId` it has already stored, without decrypting it. Once a message is stored, the client confirms it
(`feature4-saved-messages.md`).

## Receipt frame (server → sender, over `/ws`, 1.2)

Answers an inbound frame, only on the connection that sent it. The connection closes without a receipt when the frame
cannot be parsed, its `ciphertext` is missing or not base64, an otherwise valid frame has a `messageId` that is missing or
not a UUID, or the message could not be stored. A frame rejected for another reason that has no `messageId` gets no
receipt either.

When a message could not be stored for a reason that may pass, such as the database being unreachable or out of
connections, the connection closes with code 4503 (1.7). It is a private code
because Apple's WebSocket client reports the registered one for this, 1013, as 1005, "no code". The client keeps the message, connects again
after a growing wait and sends it again. Any other fault while storing closes with another code, normally 1011. A client
that does not know 4503 treats it as any other close.

Receipts come in the order in which the server received the frames, one for each frame that gets one (1.6). When a
receipt cannot be sent, no later one is sent on that connection either. So a client can match receipts to the frames it
sent on a connection by their order.

**Release order:** the server first. A client that waits for receipts would show every message as failed on a server older
than 1.2.

```json
{
  "type":      "receipt",
  "messageId": "uuid (from the inbound frame)",
  "outcome":   "accepted"
}
```

| `outcome` | Meaning | Client |
|---|---|---|
| `accepted` | The message is stored; it may not be delivered yet. | Mark it sent. |
| `recipientKeysChanged` | Not stored: `toIdentityKey` is out of date. | Fetch the bundle, start a new session, send again once with the same `messageId`. |
| `rejected` | Not stored: the frame failed validation, or its `messageId` is stored for another message (another sender, recipient or recipient device). | Mark it failed. |

A client treats an unknown `outcome` as `rejected`. Delivery frames have no `type`.

## Cleartext-field justification (principle 6)

### Inbound frame

| Field | Justification |
|-------|--------------|
| `messageId` | Deduplicate and order messages on delivery. |
| `toSub` | Route / fan-out to the correct recipient. |
| `toDeviceId` | Target a specific recipient device (required for Signal multi-device). |
| `fromDeviceId` | Identify the sender's device so the recipient can locate the correct Signal session. |
| `messageType` | Select the correct decrypt path (`SignalMessage` vs `PreKeySignalMessage`). Without this the recipient cannot begin decryption. |
| `conversationId` | Group messages into a conversation for local history and the `GET /v1/messages` backlog cursor, without the server needing to see plaintext. It is a pure (deterministic, order-independent) function of `sender_sub` and `recipient_sub`, **both of which the server already observes on every routed message** — so it reveals no relationship or grouping information beyond what `toSub` + the authenticated sender already disclose. The server does not trust the client's value: it recomputes and validates it, dropping the frame on mismatch, so this field cannot be used to inject a false grouping. |
| `ciphertext` | Opaque; the only content field; encrypted on-device. |
| `toIdentityKey` | Lets the server refuse a message nobody can open any more. It is a public key the server already hands out in the prekey bundle, so it learns nothing new. |

### Receipt frame

| Field | Justification |
|-------|--------------|
| `type` | Tells a receipt from a delivery frame. |
| `messageId` | Says which message; the sender chose it. |
| `outcome` | Lets the sender show the truth and recover from changed keys. It goes only to the sender. |

### Delivery frame (additional field)

| Field | Justification |
|-------|--------------|
| `fromSub` | Route delivery receipts back to the sender (Slice 8); server-stamped from the JWT `sub`. |

`fromSub` and `messageType` cleartext status are revisited under future sealed-sender
hardening, as noted in `slice2-message-envelope.md`; that reasoning is unchanged by this
slice.

## Server trust rules

Unchanged from Slice 2 (sender identity structurally cannot be spoofed; `fromDeviceId`
ownership validation remains deferred), **plus**:

- **`conversationId` is validated, not trusted.** The server recomputes the canonical hash
  from the authenticated sender `sub` and the frame's `toSub` and compares it to the
  client-supplied value. On mismatch the frame is dropped: no delivery to the recipient, no
  persisted row.
- **`toSub` is required and at most 255 characters** (1.1). A missing or longer one is dropped the
  same way; a Keycloak
  `sub` is a 36-character UUID, so no real client sends one. `encrypted_message.recipient_sub`
  has the same bound.

## Known gaps / open design questions

Unchanged from Slice 2 — contact discovery remains outside this slice's scope (see
`slice2-message-envelope.md`).

## Changelog

| Version | Change |
|---|---|
| 1.0 | Slice 3: `conversationId` added, validated by the server. |
| 1.1 | A missing `toSub`, or one longer than 255 characters, is dropped (adoption fix now 10). |
| 1.2 | `toIdentityKey` added (optional); receipt frame added. |
| 1.3 | Wording only: when a frame gets no receipt, and that the server is released first. The fixture is split into the inbound frame and `slice3-message-delivery.json`. |
| 1.4 | A repeated `messageId` is safe to send; frames of up to 64 KB; delivery stated as at least once. |
| 1.5 | Wording only: the `rejected` row also names an id stored for another message, as 1.4 already said. |
| 1.6 | Wording only: `sentAt` is in milliseconds since 1970, and receipts come in the order of the frames. |
| 1.7 | The server closes with 4503 when a message could not be stored for a reason that may pass. Additive: any older client reconnects as before. |
