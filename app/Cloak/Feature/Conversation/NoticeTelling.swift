import Observation
import OSLog

/// What one notice on one screen tells the user, and when that counts as told: after a whole second in the user's
/// sight without a break, because telling can let the server delete its last copy of a message. At worst a notice then
/// shows twice.
@MainActor @Observable
final class NoticeTelling<Item: Hashable> {
    /// What the notice on the screen is about, each once.
    private(set) var shown: [Item] = []

    /// Called each time that nothing is left to tell, or that a whole second was enough.
    @ObservationIgnored var onTold: (() -> Void)?

    /// The items the user has not been told of.
    @ObservationIgnored private let untold: () throws -> [Item]
    @ObservationIgnored private let markTold: ([Item]) throws -> Void
    /// Whether nothing covers the screen. Asked again before anything is shown or marked, because a screen hears of a
    /// change only with its next frame.
    @ObservationIgnored private let canBeSeen: () -> Bool
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let log = Log.logger(category: "conversation")

    @ObservationIgnored private var isInFront = false
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var isFollowing = false
    /// Of those shown, the ones the user was told of.
    @ObservationIgnored private var told: Set<Item> = []
    /// The items whose second runs, by its number.
    @ObservationIgnored private var seconds: [Int: (items: [Item], wait: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastSecond = 0
    @ObservationIgnored private var announcedCount = 0

    init(clock: any Clock<Duration>, canBeSeen: @escaping () -> Bool, untold: @escaping () throws -> [Item],
         markTold: @escaping ([Item]) throws -> Void) {
        self.clock = clock
        self.canBeSeen = canBeSeen
        self.untold = untold
        self.markTold = markTold
    }

    private var isInSight: Bool { isInFront && isVisible && canBeSeen() }

    /// The screen has come to the front or has left it.
    func screenChanged(isInFront: Bool) {
        self.isInFront = isInFront
        guard isInFront else { return breakOff() }
        if !isFollowing {
            isFollowing = true
            followCover()
        }
        look()
    }

    /// The end of the notice has come into the visible part of the screen or has left it.
    func noticeChanged(isVisible: Bool) {
        self.isVisible = isVisible
        guard !isVisible else { return startSecond() }
        // When the notice grows, layout has it out of sight and back again before the next frame. A second that ends
        // in between does not count, because `isVisible` is false at once.
        Task { [weak self] in
            if self?.isVisible == false { self?.breakOff() }
        }
    }

    /// Shows what is untold, if the user can see the screen. Call whenever there may be more, or to try again after a
    /// failure.
    func look() {
        guard isInFront, canBeSeen() else { return }
        do {
            let untold = try untold()
            let new = untold.filter { !shown.contains($0) }
            if !new.isEmpty { shown += new }
            if untold.isEmpty { onTold?() }
        } catch {
            log.error("Notice read failed \(Log.kind(of: error), privacy: .public)")
        }
        startSecond()
    }

    /// The user has gone to another screen, so the notice goes. What was not told shows again wherever they look next.
    func startAfresh() {
        breakOff()
        shown = []
        told = []
        announcedCount = 0
    }

    /// Whether VoiceOver is to say the notice, which has begun to show or tells of more. True once for each time.
    func takeAnnouncement() -> Bool {
        guard canBeSeen(), shown.count > announcedCount else { return false }
        announcedCount = shown.count
        return true
    }

    // MARK: - The second

    /// Each group that joins the notice has a second of its own, so that a steady stream cannot put off the first.
    private func startSecond() {
        guard isInSight else { return }
        let waiting = Set(seconds.values.flatMap(\.items))
        let items = shown.filter { !told.contains($0) && !waiting.contains($0) }
        guard !items.isEmpty else { return }
        lastSecond += 1
        let number = lastSecond
        seconds[number] = (items, Task { [weak self, clock] in
            do { try await clock.sleep(for: .seconds(1)) } catch { return }  // broken off
            // It can be broken off just after it is over.
            if !Task.isCancelled { self?.secondIsOver(number) }
        })
    }

    private func breakOff() {
        seconds.values.forEach { $0.wait.cancel() }
        seconds = [:]
    }

    private func secondIsOver(_ number: Int) {
        guard let items = seconds.removeValue(forKey: number)?.items, isInSight else { return }
        do {
            // One that has been settled in another way meanwhile is left as it is.
            let untold = try untold().filter(items.contains)
            if !untold.isEmpty { try markTold(untold) }
        } catch {
            log.error("Notice not marked told \(Log.kind(of: error), privacy: .public)")
            return
        }
        told.formUnion(items)
        onTold?()
    }

    /// The screen can miss a short cover, as while the app was suspended. A second does not go on across one.
    private func followCover() {
        withObservationTracking {
            _ = canBeSeen()
        } onChange: { [weak self] in
            // Called before the value changes, so look again afterwards.
            Task { @MainActor in self?.coverChanged() }
        }
    }

    private func coverChanged() {
        breakOff()
        followCover()
        look()
    }
}
