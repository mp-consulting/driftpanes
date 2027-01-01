import Testing
@testable import DriftCore

struct PresenceTests {
    @Test func someoneIsThereForAWhileAfterTheirLastInput() {
        #expect(!Presence.isThere(sinceInput: nil))
        #expect(Presence.isThere(sinceInput: .zero))
        #expect(Presence.isThere(sinceInput: .seconds(59)))
        #expect(!Presence.isThere(sinceInput: .seconds(60)))
    }

    @Test func whatFollowsAChangeOfTheDisplayIsNotSomeone() {
        // The pointer moved a moment after the display changed.
        #expect(!Presence.isThere(sinceInput: .milliseconds(200), sinceChange: .milliseconds(500)))
        // They were there before it.
        #expect(Presence.isThere(sinceInput: .seconds(3), sinceChange: .seconds(1)))
        // Or came later.
        #expect(Presence.isThere(sinceInput: .seconds(1), sinceChange: .seconds(10)))
    }

    @Test func aDisplayNeverChangesUnderTheEyesOfSomeoneThere() {
        #expect(ScreenWish.step(at: .asked, isFitted: false, isSomeoneThere: true) == .keep)
        // They sat down while it had the client's size.
        #expect(ScreenWish.step(at: .look, isFitted: true, isSomeoneThere: true) == .keep)
        // The client was told once.
        #expect(ScreenWish.step(at: .look, isFitted: false, isSomeoneThere: true) == .wait)
        #expect(ScreenWish.step(at: .pointerMoved, isFitted: false, isSomeoneThere: true) == .wait)
    }

    @Test func onceTheyLeftOnlyTheClientBringsItsSize() {
        #expect(ScreenWish.step(at: .look, isFitted: false, isSomeoneThere: false) == .wait)
        #expect(ScreenWish.step(at: .pointerMoved, isFitted: false, isSomeoneThere: false) == .fit)
        #expect(ScreenWish.step(at: .pointerMoved, isFitted: true, isSomeoneThere: false) == .wait)
        // Also another size than it has.
        #expect(ScreenWish.step(at: .asked, isFitted: true, isSomeoneThere: false) == .fit)
    }
}
