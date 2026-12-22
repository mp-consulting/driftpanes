import DriftCore
import Testing

struct PictureHoldTests {
    private let whole = [true, true, true, true]
    private let partly = [false, true, true, true]
    private let black = [false, false, false, false]

    @Test func keepsTheLastWholePictureWhileMinimizing() {
        var hold = PictureHold()
        func expect(_ holds: Bool, drawn: [Bool], isOnScreen: Bool, at time: Double) {
            let result = hold.holds(drawn: drawn, isOnScreen: isOnScreen, at: time)
            #expect(result == holds, "at \(time)")
        }
        expect(false, drawn: whole, isOnScreen: true, at: 0)
        expect(true, drawn: partly, isOnScreen: true, at: 1)
        expect(true, drawn: black, isOnScreen: true, at: 1.4)
        expect(true, drawn: black, isOnScreen: false, at: 1.6)
        expect(true, drawn: black, isOnScreen: false, at: 600)
        // Out of the Dock again, long after the last picture.
        expect(true, drawn: black, isOnScreen: true, at: 660)
        expect(true, drawn: partly, isOnScreen: true, at: 662)
        expect(false, drawn: whole, isOnScreen: true, at: 662.3)
    }

    @Test func windowsMayTurnBlack() {
        var hold = PictureHold()
        func expect(_ holds: Bool, drawn: [Bool], isOnScreen: Bool, at time: Double) {
            let result = hold.holds(drawn: drawn, isOnScreen: isOnScreen, at: time)
            #expect(result == holds, "at \(time)")
        }
        expect(false, drawn: whole, isOnScreen: true, at: 0)
        // A film between two scenes.
        expect(false, drawn: black, isOnScreen: true, at: 1)
        expect(false, drawn: whole, isOnScreen: true, at: 2)
        // A black sidebar opens and stays.
        expect(true, drawn: partly, isOnScreen: true, at: 3)
        expect(false, drawn: partly, isOnScreen: true, at: 3 + PictureHold.limit)
        expect(false, drawn: partly, isOnScreen: true, at: 5)
    }

    @Test func alwaysBlackPartsHoldNothing() {
        var hold = PictureHold()
        func expect(_ holds: Bool, drawn: [Bool], isOnScreen: Bool, at time: Double) {
            let result = hold.holds(drawn: drawn, isOnScreen: isOnScreen, at: time)
            #expect(result == holds, "at \(time)")
        }
        expect(false, drawn: partly, isOnScreen: true, at: 0)
        expect(false, drawn: partly, isOnScreen: true, at: 1)
    }
}
