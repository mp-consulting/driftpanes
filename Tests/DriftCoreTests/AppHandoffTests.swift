import DriftCore
import Testing

struct AppHandoffTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    @Test func theAppThatComesForwardIsOpened() {
        var handoff = AppHandoff(source: 1, front: 1, at: start)
        #expect(handoff.next(front: 1, isSourceVisible: true, window: 10, at: at(100)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 20, at: at(200)) == .wait)
        // The browser opened a new window after all.
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 21, at: at(400)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 21, at: at(600)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 21, at: at(700)) == .open(21))
    }

    @Test func anAppThatStartsSlowlyGetsTime() {
        var handoff = AppHandoff(source: 1, front: 1, at: start)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: nil, at: at(5000)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 20, at: at(15000)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 20, at: at(15300)) == .open(20))
        var stuck = AppHandoff(source: 1, front: 1, at: start)
        #expect(stuck.next(front: 2, isSourceVisible: true, window: nil, at: at(1000)) == .wait)
        #expect(stuck.next(front: 2, isSourceVisible: true, window: nil, at: at(16100)) == .giveUp)
    }

    /// Quitting, hiding, or closing the only window of some apps brings up the one from before.
    @Test func anAppThatOnlyTakesItsPlaceIsNot() {
        var handoff = AppHandoff(source: 1, front: 1, at: start)
        #expect(handoff.next(front: 2, isSourceVisible: true, window: 20, at: at(100)) == .wait)
        #expect(handoff.next(front: 2, isSourceVisible: false, window: 20, at: at(200)) == .giveUp)
    }

    @Test func whatWasInFrontOrComesMuchLaterIsNot() {
        var handoff = AppHandoff(source: 1, front: 3, at: start)
        #expect(handoff.next(front: 3, isSourceVisible: true, window: 30, at: at(1000)) == .wait)
        #expect(handoff.next(front: 1, isSourceVisible: true, window: 10, at: at(6100)) == .giveUp)
        var late = AppHandoff(source: 1, front: 1, at: start)
        #expect(late.next(front: 2, isSourceVisible: true, window: 20, at: at(6100)) == .giveUp)
    }
}
