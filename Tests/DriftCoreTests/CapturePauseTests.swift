import DriftCore
import Testing

struct CapturePauseTests {
    private let start = ContinuousClock.now

    @Test func getsLongerWhileItGoesOn() {
        var pause = CapturePause(), now = start
        #expect(pause.left(at: now) == nil)
        for seconds in [5, 10, 20, 30, 30] {
            let begins = pause.refused(at: now)
            #expect(begins)
            #expect(pause.left(at: now) == .seconds(seconds))
            now += .seconds(seconds)
            #expect(pause.left(at: now) == nil)
            // Others went through meanwhile.
            now += .seconds(40)
        }
    }

    @Test func startsAgainAfterAMinuteWithout() {
        var pause = CapturePause()
        pause.refused(at: start)
        pause.refused(at: start + .seconds(5))
        // The second pause ended at 15.
        let later = start + .seconds(75)
        pause.refused(at: later)
        #expect(pause.left(at: later) == .seconds(5))
    }

    @Test func refusalsTogetherCountOnce() {
        var pause = CapturePause()
        let begins = [pause.refused(at: start), pause.refused(at: start + .seconds(1))]
        #expect(begins == [true, false])
        #expect(pause.left(at: start + .seconds(1)) == .seconds(4))
        pause.refused(at: start + .seconds(5))
        #expect(pause.left(at: start + .seconds(5)) == .seconds(10))
    }
}
