import Foundation
@testable import Cloak

extension MessageCrypto {
    /// Decrypts a message in a transaction of its own, without saving it.
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws -> Data {
        try store.exclusively {
            try store.database.write {
                try decrypt(ciphertext, type: type, from: senderSub, deviceId: deviceId, in: $0)
            }
        }
    }
}
