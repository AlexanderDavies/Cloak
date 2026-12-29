import Foundation
import Testing
@testable import Cloak

/// What the compose bar lets the user send.
@Suite @MainActor struct ComposerTests {
    private let composer = Composer()

    /// A text of `unit`s that makes a payload of exactly `size` bytes.
    private func text(of unit: String = "a", size: Int = MessageContent.maximumSize) throws -> String {
        try MessageLengthTests.text(of: unit, size: size)
    }

    @Test(arguments: ["", "   ", " \n "])
    func blankText_cannotBeSent_andSaysNothing(draft: String) {
        composer.draft = draft

        #expect(!composer.canSend)
        #expect(composer.notice == nil)
    }

    @Test(arguments: MessageLengthTests.units)
    func textAtTheLimit_canBeSent_andOneByteMoreCannot(unit: String) throws {
        composer.draft = try text(of: unit)
        #expect(composer.canSend)
        #expect(composer.notice == nil)

        composer.draft += "a"

        #expect(!composer.canSend)
    }

    @Test("spec:messaging/too-long-a-text-cannot-be-sent")
    func textOverTheLimit_disablesSend_andSaysWhy() throws {
        composer.draft = try text() + "a"
        var saved: [String] = []

        composer.send {
            saved.append($0)
            return true
        }

        #expect(!composer.canSend)
        #expect(composer.notice.map { String(localized: $0) } == "This message is too long. Shorten it to send.")
        #expect(saved.isEmpty)
        #expect(!composer.draft.isEmpty)
    }

    @Test("spec:messaging/shortened-text-can-be-sent")
    func shortenedText_enablesSend() throws {
        composer.draft = try text() + "a"

        composer.draft.removeLast()

        #expect(composer.canSend)
        #expect(composer.notice == nil)
    }

    /// What is sent is the text without the space around it, so that is what is measured.
    @Test func spaceAroundTheText_isNeitherCountedNorSent() throws {
        let longest = try text()
        composer.draft = "  \(longest)\n"
        var saved: [String] = []
        #expect(composer.canSend)

        composer.send {
            saved.append($0)
            return true
        }

        #expect(saved == [longest])
        #expect(composer.draft.isEmpty)
    }

    @Test func textThatCannotBeSaved_staysInTheField() {
        composer.draft = "hi"

        composer.send { _ in false }

        #expect(composer.draft == "hi")
        #expect(composer.canSend)
    }
}
