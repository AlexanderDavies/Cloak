import Foundation
import Testing
@testable import Cloak

@Suite @MainActor struct MessageEventsTests {
    @MainActor
    private final class Listener {
        private(set) var heard: [MessageEvent] = []

        func listen(to events: MessageEvents) {
            events.observe(self) { [weak self] in self?.heard.append($0) }
        }
    }

    private let events = MessageEvents()

    @Test func everyListener_hearsEachEventOnce() {
        let (first, second) = (Listener(), Listener())
        first.listen(to: events)
        second.listen(to: events)

        events.post(.unopened(peerSub: "bob"))
        events.post(.keysChanged(peerSub: "bob"))

        #expect(first.heard == [.unopened(peerSub: "bob"), .keysChanged(peerSub: "bob")])
        #expect(second.heard == first.heard)
    }

    @Test func listeningAgain_replacesTheFirstTime() {
        let listener = Listener()
        listener.listen(to: events)
        listener.listen(to: events)

        events.post(.unopened(peerSub: "bob"))

        #expect(listener.heard.count == 1)
    }

    @Test func listenerThatIsGone_isNotKept_andHearsNothing() {
        var heard = 0
        var listener: Listener? = Listener()
        weak let gone = listener
        listener.map { events.observe($0) { _ in heard += 1 } }

        listener = nil
        events.post(.unopened(peerSub: "bob"))

        #expect(gone == nil)
        #expect(heard == 0)
    }

    /// An observer can lead to another one, as an opened chat does.
    @Test func listenerAddedWhileAnEventIsTold_hearsTheNextOne() {
        let (first, second) = (Listener(), Listener())
        events.observe(first) { [events] _ in second.listen(to: events) }

        events.post(.unopened(peerSub: "bob"))
        #expect(second.heard.isEmpty)
        events.post(.keysChanged(peerSub: "bob"))
        #expect(second.heard == [.keysChanged(peerSub: "bob")])
    }
}
