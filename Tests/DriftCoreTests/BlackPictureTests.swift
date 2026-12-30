import DriftCore
import Testing

struct BlackPictureTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    @Test func looksOnlyAtAPictureThatStaysBlack() {
        var black = BlackPicture(wait: .seconds(1))
        func expect(_ looks: Bool, isBlack: Bool?, at time: Double) {
            let result = black.looks(isBlack: isBlack, at: at(time))
            #expect(result == looks, "at \(time)")
        }
        expect(false, isBlack: nil, at: 0)
        expect(false, isBlack: true, at: 0)
        expect(false, isBlack: true, at: 0.5)
        // It showed something in between: a window that opens is black for a moment.
        expect(false, isBlack: false, at: 0.8)
        expect(false, isBlack: true, at: 1)
        expect(false, isBlack: true, at: 1.9)
        expect(true, isBlack: true, at: 2)
        // A window that is black itself isn't looked at all the time.
        expect(false, isBlack: true, at: 3)
        expect(false, isBlack: true, at: 9.9)
        expect(true, isBlack: true, at: 10)
    }

    @Test func givesUpAfterAFewNewCaptures() {
        var black = BlackPicture(wait: .seconds(1))
        var time = 0.0, looks = 0
        for _ in 0..<200 {
            if black.looks(isBlack: true, at: at(time)) {
                looks += 1
                black.restarted(at: at(time))
                // The new capture gets its time too.
                let isSoon = black.looks(isBlack: true, at: at(time + 0.9))
                #expect(!isSoon)
            }
            time += 0.5
        }
        #expect(looks == BlackPicture.mostRestarts)
        // Once it has shown something, it's tried again.
        let results = [black.looks(isBlack: false, at: at(time)), black.looks(isBlack: true, at: at(time + 1)), black.looks(isBlack: true, at: at(time + 2))]
        #expect(results == [false, false, true])
    }
}
