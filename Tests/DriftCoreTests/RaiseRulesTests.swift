import DriftCore
import Testing

struct RaiseRulesTests {
    private func next(_ milliseconds: Int, isOnTop: Bool = false, isReachable: Bool = false, hasAskedAgain: Bool = false) -> RaiseRules.Step {
        RaiseRules.next(isOnTop: isOnTop, isReachable: isReachable, waited: .milliseconds(milliseconds), hasAskedAgain: hasAskedAgain)
    }

    @Test func `A click goes through as soon as the window is on top`() {
        #expect(next(0, isOnTop: true, isReachable: true) == .done)
        #expect(next(1700, isOnTop: true, isReachable: true, hasAskedAgain: true) == .done)
        #expect(next(5000, isOnTop: true, isReachable: true) == .done)
    }

    @Test func `A slow app gets time, and is asked once more`() {
        #expect(next(180) == .wait)
        #expect(next(500) == .askAgain)
        #expect(next(900, hasAskedAgain: true) == .wait)
        #expect(next(1800, hasAskedAgain: true) == .giveUp)
    }

    @Test func `A dialog above its own window takes only a moment`() {
        #expect(next(100, isReachable: true) == .wait)
        #expect(next(250, isReachable: true) == .done)
    }
}
