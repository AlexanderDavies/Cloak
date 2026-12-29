# Cloak Roadmap

**Shape:** a walking skeleton (every component wired end-to-end, quality gates on, an opaque payload), then thin
vertical slices, each one capability end-to-end, contract-first then test-first on both sides. Each feature has its
own change folder in `docs/specs/changes/`, planned against the merged code it builds on. The MVP is core 1:1
messaging: sign-in, 1:1 E2EE text, history, offline delivery and multi-device fan-out, with WebSocket plus a long-poll
fallback, push notifications and receipts.

| Feature | Goal | Acceptance (summary) | Change folder | Status |
|-------|------|----------------------|---------------|--------|
| 0 | Walking skeleton | Two signed-in users exchange an opaque payload through Keycloak → server → Postgres → Kafka → WebSocket | `changes/archive/2026-06-10-walking-skeleton` | ✅ |
| 0.5 | Observability foundation | Metrics, traces and logs over OTLP to otel-lgtm; `traceId` is the OTel trace id; no content in any signal | `changes/archive/2026-06-11-observability-foundation` | ✅ |
| 1 | Onboarding and device keys | A new user registers on the branded page and their device publishes its public bundle | `changes/archive/2026-06-20-slice-1-onboarding-keys` | ✅ |
| 2 | First real encrypted message (PQXDH) | Two users exchange a genuinely end-to-end encrypted message; the server sees only ciphertext | `changes/archive/2026-06-27-slice-2-x3dh` | ✅ |
| 3 | Double Ratchet conversation and history | Ratcheted back-and-forth; history restored offline on relaunch; missed messages caught up | `changes/archive/2026-07-29-slice-3-double-ratchet-history` | ✅ |
| 4 | Offline delivery | Messages to an offline recipient are delivered in order on reconnect, effectively once. Includes, from the app lock: a dropped chat connection comes back by itself, a failed message can be sent again, quick first messages to a new contact leave in order, and a live copy of a message a sync already stored is skipped without an error. Builds on the server's receipts (H9). Also, from H9's reviews: the conversation list marks a chat whose last message failed, and a message that arrived for a chat just left is fetched when the chat is opened again. Part 1, the server, is done. Part 2, the app, needs its own design; from part 1 it must: confirm saved messages, and stored history once before the 30-day notice is first shown; drop confirmations it has not sent when the device's keys change; read `messagesExpiredAt` with and without fractional seconds; keep a text within a 64 KB frame; and correct `app/README.md`, which says the live path already skips a stored id | part 1: `changes/archive/2026-12-26-reliable-delivery`; part 2: `changes/2026-12-29-offline-delivery-app` | 🟨 |
| 5 | Multi-device and self-sync | Sending fans out to every device of both users | | ⬜ |
| 6 | Long-poll fallback | With WebSocket blocked, messaging still works without drops or duplicates | | ⬜ |
| 7 | Push notifications (APNs) | A backgrounded device is woken, fetches and decrypts; no plaintext in the push | | ⬜ |
| 8 | Delivery and read receipts | The sender sees delivered, then read. Builds on the server's receipts (H9), which say only that a message is stored | | ⬜ |
| 9 | Prekey replenishment and key rotation | One-time prekeys (EC and Kyber) never run out; signed prekeys rotate; a revoked device receives nothing | | ⬜ |

Status: ⬜ not started · 🟨 spec in progress · 🟦 building · ✅ archived

## Restructures and hardening (from the adoption audit)

Each row is its own change; the finding behind it is in the audit in `product.md`. Restructures (R) move a component
onto Keel's shape without changing behaviour; hardening (H) changes behaviour and starts with a design.

| # | Change | Status |
|---|--------|--------|
| R1 | app: layered SwiftPM packages with the layering check (ADR 0005), composition root, String Catalog and accessibility, UI tests, contract fixtures, test simulator, logging | ⬜ |
| R2 | db: owner, app and monitor roles in `initdb/`, connection and migration timeouts; Postgres 18 (ADR 0006) | ✅ |
| R3 | obs: Keel's Collector in front of otel-lgtm, receivers, SLOs, burn-rate alerts, runbooks; server resource attributes and semantic-convention metrics. Also, from H9's reviews: count rejected frames and closed chat connections, and give metric series an instance label (two servers would overwrite each other's), and say in `obs/CLAUDE.md` that a `sub` may not be in a message's trace or logs, as the privacy test now checks. From Feature 4, part 1: dashboard panels for the delivery metrics and alerts on dead letters and on `cloak_outbox_oldest_age_seconds`, which is `NaN` while the database cannot be read (`x unless x <= N` catches both too old and unknown); check the metrics' export in a test; name the message in the failed-publish log line | ⬜ |
| R4 | queue: topics as code and schemas in `queue/schemas/` with a `history-check` in CI; retention, per-topic DLQs, compatibility level; producers stop registering schemas and creating topics | ⬜ |
| R5 | iam: runbooks, production settings, the `cloak-api` scope and roles | ⬜ |
| R6 | server: entry class `CloakApplication` | ⬜ |
| H1 | server, queue: awaited send with an outbox, idempotent consumers, dead-lettering (with Feature 4). Also: a repeated `messageId` must not overwrite a stored message (`jpa.save` updates the row today, and both senders are told "accepted"); the outbox takes the Kafka send off the thread that reads a connection's frames (`changes/archive/2026-12-26-reliable-delivery`) | ✅ |
| H2 | server: 503 (not 401) while Keycloak is unreachable; key cache with outage tolerance and a rate-limited `kid` refetch (starting without Keycloak, and the wrong-`iss` and wrong-`aud` tests, are done) | ⬜ |
| H3 | db, server: uuidv7 device keys, optimistic locking on `device`, message retention (with Feature 4); it also bounds the query that says whether a user has messages for earlier keys, which reads more rows as messages build up (`changes/archive/2026-12-26-reliable-delivery`) | ✅ |
| H4 | iam, app: Keel's redirect URI scheme (contract change) | ⬜ |
| H5 | app: sign-out button that ends this phone's sign-in (Keycloak's logout endpoint; its revocation endpoint signs the user out on every phone) and wipes the device's data (messages, keys, owner, backlog cursor, and the tables of H9: `seen_peer_identity`, `key_change`, `earlier_messages_told`) (`changes/archive/2026-12-26-sign-out`) | ✅ |
| H6 | iam, app: password policy, email verification (with a local mail catcher), OTP / WebAuthn | ⬜ |
| H7 | server: close a chat connection when its access token expires, so ending a lost phone's sign-in also ends its open chat | ⬜ |
| H8 | app, iam: app lock and a saved, self-renewing sign-in (`changes/archive/2026-12-24-app-lock`) | ✅ |
| H9 | server, db, app: chats carry on after a contact's keys change, with a notice; the server confirms each message (`changes/archive/2026-12-24-contact-key-change`). Comes before H5 | ✅ |
| H10 | app, server: minimum app version (`X-App-Version`, 426); split from H5 | ⬜ |
| H11 | app: sign-out follow-ups (the wording of the contact's security-keys notice is done): a flow test from an unreadable database key to the storage error screen; delete the files off the main actor; VoiceOver by hand on the menu, the alert and the sign-in screen | ⬜ |
| H12 | app: with VoiceOver or another accessibility feature on, a message after one taller than the screen made the chat hang; without one, a long chat did not scroll all the way to it. The chat now draws every row (`ChatScrollTests`) | ✅ |
| H13 | app: long chats are slow, because the whole history is loaded and laid out: with 1,000 messages, on a simulator, opening takes about 0.7 s, a new message stalls the screen for 0.5 s and typing for 0.2 s. Load the history in pages | ⬜ |

## Later / TBC

- Before the first release: check on iOS 17 that a chat scrolls to a new changed-keys notice (`ChatScrollTests`; only newer iOS versions were tested), and try the app with VoiceOver and on a real iPhone
- Group chat
- On-device AI assistance (Gemma 3N or equivalent)
- Media attachments (encrypted images and files)
- Android and web clients
- Verifying a contact's keys, so a changed-keys notice can be checked in person (today the notice is the only warning)
