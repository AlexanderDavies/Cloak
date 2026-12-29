import Foundation
import GRDB

/// GRDB/SQLCipher-backed ``MessageRepository`` — the authoritative local message history
/// (keel-ios:data-and-sync, app/CLAUDE.md encryption boundary).
///
/// Double-Ratchet decryption is destructive: once a ciphertext is decrypted the ratchet advances and
/// it can never be decrypted again, so this table (not the server's ciphertext queue) is the only
/// source of truth for history. `save` keeps the first copy of a `message_id` so the same message arriving twice —
/// once live, once via backlog pull — never double-renders.
///
/// Ids are compared ignoring case: older builds sent them in capitals, which live delivery repeats, while the backlog
/// returns them in lower case. Stored ids are not rewritten.
struct GRDBMessageRepository: MessageRepository {
    /// Also creates the tables of ``GRDBConfirmationStore`` and ``GRDBUnopenedMessageStore``, because what goes in
    /// them is written in the transaction that saves a message, and of ``GRDBExpiryStore``, which depends on what
    /// `message` held when it was created.
    private let database: DatabaseQueue

    init(database: DatabaseQueue) throws {
        self.database = database
        try database.write { conn in
            // Kept until sign-out wipes it.
            try conn.execute(sql: """
                CREATE TABLE IF NOT EXISTS message(
                    message_id      TEXT PRIMARY KEY,
                    conversation_id TEXT    NOT NULL,
                    peer_sub        TEXT    NOT NULL,
                    is_mine         INTEGER NOT NULL,
                    sent_at         DOUBLE  NOT NULL,
                    body            TEXT    NOT NULL,
                    status          TEXT    NOT NULL
                )
                """)
            try conn.execute(sql:
                "CREATE INDEX IF NOT EXISTS idx_message_thread ON message(conversation_id, sent_at)")
            // The primary key's index compares bytes, so it cannot serve a lookup ignoring case. Not unique: an
            // existing store may hold one message in both forms.
            try conn.execute(sql:
                "CREATE INDEX IF NOT EXISTS idx_message_id_nocase ON message(message_id COLLATE NOCASE)")
            try Self.addQueueColumns(conn)
            // The first opening by a build with confirmations; it must run before the table below is created.
            if try !conn.tableExists("pending_confirmation") { try Self.queueSendingMessages(conn) }
            try ConfirmationRows.createTable(in: conn)
            try UnopenedRows.createTable(in: conn)
            try ExpiryRows.createTable(in: conn)
        }
    }

    /// `queue_order` is null when a message is not in the outgoing queue. A counter rather than a time, so that the
    /// phone's clock cannot reorder the queue.
    private static func addQueueColumns(_ conn: Database) throws {
        let existing = try Set(conn.columns(in: "message").map(\.name))
        for (name, type) in [("queued_at", "DOUBLE"), ("tries", "INTEGER NOT NULL DEFAULT 0"),
                             ("queue_order", "INTEGER")] where !existing.contains(name) {
            try conn.execute(sql: "ALTER TABLE message ADD COLUMN \(name) \(type)")
        }
    }

    /// Puts the messages an earlier build left at `sending` in the queue, oldest first.
    private static func queueSendingMessages(_ conn: Database) throws {
        let ids = try String.fetchAll(conn, sql:
            "SELECT message_id FROM message WHERE status = ? ORDER BY sent_at, message_id",
            arguments: [MessageStatus.sending.rawValue])
        for (index, id) in ids.enumerated() {
            try conn.execute(sql: "UPDATE message SET queued_at = sent_at, queue_order = ? WHERE message_id = ?",
                             arguments: [index + 1, id])
        }
    }

    func save(_ message: StoredMessage) throws {
        try database.write { conn in _ = try Self.insert(message, in: conn) }
    }

    /// Inside the caller's transaction. Returns whether it was stored: an id already there keeps its first copy.
    static func insert(_ message: StoredMessage, in conn: Database) throws -> Bool {
        guard try !isStored(message.messageId, in: conn) else { return false }
        try conn.execute(sql: """
            INSERT INTO message(message_id, conversation_id, peer_sub, is_mine, sent_at, body, status)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [message.messageId, message.conversationId, message.peerSub, message.isMine,
                             message.sentAt.timeIntervalSince1970, message.body, message.status.rawValue])
        return true
    }

    func contains(messageId: String) throws -> Bool {
        try database.readUnlessClosed { conn in try Self.isStored(messageId, in: conn) }
    }

    func updateStatus(messageId: String, status: MessageStatus) throws {
        try database.write { conn in
            try conn.execute(sql: "UPDATE message SET status = ? WHERE message_id = ? COLLATE NOCASE",
                             arguments: [status.rawValue, messageId])
        }
    }

    /// Fails every send left at `sending`. Call once at launch, before any send can start: a
    /// `sending` row then can only belong to a process that was killed mid-send, and nothing else
    /// will ever move it on — without this it shows "Sending…" forever.
    func failInterruptedSends() throws {
        try database.write { conn in
            try conn.execute(sql: "UPDATE message SET status = ? WHERE status = ?",
                             arguments: [MessageStatus.failed.rawValue, MessageStatus.sending.rawValue])
        }
    }

    func loadThread(conversationId: String) throws -> [StoredMessage] {
        try database.readUnlessClosed { conn in
            try Row.fetchAll(conn, sql:
                "SELECT * FROM message WHERE conversation_id = ? ORDER BY sent_at, message_id",
                arguments: [conversationId]).map(Self.decode)
        }
    }

    func latestPerConversation() throws -> [StoredMessage] {
        try database.readUnlessClosed { conn in
            try Row.fetchAll(conn, sql: """
                SELECT * FROM (
                    SELECT m.*, ROW_NUMBER() OVER (
                        PARTITION BY conversation_id
                        ORDER BY sent_at DESC, message_id DESC) AS rn
                    FROM message m
                )
                WHERE rn = 1
                ORDER BY sent_at DESC
                """).map(Self.decode)
        }
    }

    static func isStored(_ messageId: String, in conn: Database) throws -> Bool {
        try Bool.fetchOne(conn, sql: "SELECT EXISTS(SELECT 1 FROM message WHERE message_id = ? COLLATE NOCASE)",
                          arguments: [messageId]) ?? false
    }

    private static func decode(_ row: Row) -> StoredMessage {
        StoredMessage(
            messageId: row["message_id"], conversationId: row["conversation_id"],
            peerSub: row["peer_sub"], isMine: (row["is_mine"] as Int64) != 0,
            sentAt: Date(timeIntervalSince1970: row["sent_at"]), body: row["body"],
            status: MessageStatus(rawValue: row["status"]) ?? .sent)
    }
}

extension GRDBMessageRepository: OutgoingMessageStore {
    private static let nextQueueOrder = "(SELECT COALESCE(MAX(queue_order), 0) + 1 FROM message)"

    func enqueue(_ message: StoredMessage) throws {
        var message = message
        message.status = .sending
        try database.write { conn in
            guard try Self.insert(message, in: conn) else { return }
            try conn.execute(sql: """
                UPDATE message SET queued_at = sent_at, queue_order = \(Self.nextQueueOrder) WHERE message_id = ?
                """, arguments: [message.messageId])
        }
    }

    func queued() throws -> [QueuedMessage] {
        try database.readUnlessClosed { conn in
            // `updateStatus` and `failInterruptedSends` leave `queue_order` behind, hence the status too.
            try Row.fetchAll(conn, sql: """
                SELECT * FROM message WHERE queue_order IS NOT NULL AND status = ? ORDER BY queue_order
                """, arguments: [MessageStatus.sending.rawValue]).map { row in
                QueuedMessage(
                    messageId: row["message_id"], peerSub: row["peer_sub"], text: row["body"],
                    sentAt: Date(timeIntervalSince1970: row["sent_at"]),
                    queuedAt: Date(timeIntervalSince1970: row["queued_at"]), tries: row["tries"])
            }
        }
    }

    func recordTry(messageId: String) throws -> Int {
        try database.write { conn in
            try Int.fetchOne(conn, sql: """
                UPDATE message SET tries = tries + 1
                WHERE message_id = ? COLLATE NOCASE AND status = ? RETURNING tries
                """, arguments: [messageId, MessageStatus.sending.rawValue]) ?? 0
        }
    }

    func finish(messageId: String, as status: MessageStatus) throws -> Bool {
        let changeable: String
        switch status {
        case .sent: changeable = "status != 'sent'"
        case .failed, .rejected: changeable = "status = 'sending'"
        case .sending: return false
        }
        return try database.write { conn in
            try conn.execute(sql: """
                UPDATE message SET status = ?, queue_order = NULL
                WHERE message_id = ? COLLATE NOCASE AND \(changeable)
                """, arguments: [status.rawValue, messageId])
            return conn.changesCount > 0
        }
    }

    func requeue(messageId: String, at now: Date) throws -> Bool {
        try database.write { conn in
            try conn.execute(sql: """
                UPDATE message
                SET status = ?, tries = 0, sent_at = ?, queued_at = ?, queue_order = \(Self.nextQueueOrder)
                WHERE message_id = ? COLLATE NOCASE AND status = ?
                """, arguments: [MessageStatus.sending.rawValue, now.timeIntervalSince1970, now.timeIntervalSince1970,
                                 messageId, MessageStatus.failed.rawValue])
            return conn.changesCount > 0
        }
    }
}
