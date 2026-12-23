import CoreGraphics
import DriftCore
import Foundation
import Testing

@Suite struct WindowPlaceTests {
    private func place(_ app: String, _ id: UInt32, _ width: CGFloat = 400) -> WindowPlace {
        WindowPlace(app: app, windowID: id, size: CGSize(width: width, height: 300), frame: nil)
    }

    private func window(_ app: String, _ id: UInt32, _ width: CGFloat = 400) -> RemoteWindow {
        RemoteWindow(id: id, app: app, title: "", frame: CGRect(x: 0, y: 0, width: width, height: 300))
    }

    private func ids(_ places: [WindowPlace], _ windows: [RemoteWindow]) -> [[UInt32]] {
        WindowPlace.matches(places, in: windows).map { [$0.place.windowID, $0.window.id] }
    }

    @Test func findsTheSameWindowsOrTheMostSimilarOnes() {
        #expect(ids([place("A", 1), place("B", 2)], [window("B", 2), window("A", 1)]) == [[1, 1], [2, 2]])
        // Another app has the number now.
        #expect(ids([place("A", 1)], [window("B", 1), window("A", 7)]) == [[1, 7]])
        // The same one keeps its place, though another place would suit it better.
        #expect(ids([place("A", 9, 500), place("A", 1, 400)], [window("A", 1, 500), window("A", 3, 200)]) == [[9, 3], [1, 1]])
        #expect(ids([place("A", 8, 900), place("A", 9, 500)], [window("A", 3, 510), window("A", 4, 880)]) == [[8, 4], [9, 3]])
        // One window can't be in two places.
        #expect(ids([place("A", 8, 900), place("A", 9, 500)], [window("A", 3, 510)]) == [[9, 3]])
        // Nor does one screen stand in for another.
        #expect(ids([place("S", RemoteWindow.screenID(1))], [window("S", RemoteWindow.screenID(0))]).isEmpty)
        #expect(ids([place("A", 1)], []).isEmpty)
    }

    @Test func aMinimizedWindowIsNotReplaced() {
        var hidden = place("A", 1)
        hidden.isMinimized = true
        func found(_ windows: [RemoteWindow]) -> [UInt32] { WindowPlace.matches([hidden], in: windows, replacesMinimized: false).map(\.window.id) }
        #expect(found([window("A", 7)]).isEmpty && found([window("A", 7), window("A", 1)]) == [1])
        #expect(ids([hidden], [window("A", 7)]) == [[1, 7]])
    }

    @Test func staysOnAScreenThatExists() {
        let main = CGRect(x: 0, y: 0, width: 1600, height: 1000), right = CGRect(x: 1600, y: 0, width: 1000, height: 800)
        func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, on screens: [CGRect]) -> CGRect? {
            WindowPlace(app: "A", windowID: 1, size: .zero, frame: CGRect(x: x, y: y, width: width, height: height)).frame(on: screens)
        }
        #expect(frame(1700, 100, 400, 300, on: [main, right]) == CGRect(x: 1700, y: 100, width: 400, height: 300))
        #expect(frame(1700, 100, 400, 300, on: [main]) == CGRect(x: 1200, y: 100, width: 400, height: 300))
        // Hanging off an edge, or across two screens, is where the user put it.
        #expect(frame(1500, -200, 400, 300, on: [main]) == CGRect(x: 1500, y: -200, width: 400, height: 300))
        #expect(frame(100, 0, 2400, 700, on: [main, right]) == CGRect(x: 100, y: 0, width: 2400, height: 700))
        // Too big now, but with the same shape.
        #expect(frame(3000, 0, 3200, 1000, on: [main]) == CGRect(x: 0, y: 500, width: 1600, height: 500))
        #expect(WindowPlace(app: "A", windowID: 1, size: .zero, frame: nil).frame(on: [main]) == nil)
    }

    @Test func knowsTheScaleOfAPlace() {
        #expect(WindowPlace.scale(of: CGSize(width: 1000, height: 600), shownAs: CGSize(width: 500, height: 300)) == 0.5)
        #expect(WindowPlace.scale(of: CGSize(width: 1000, height: 600), shownAs: CGSize(width: 500, height: 400)) == nil)
        #expect(WindowPlace.scale(of: CGSize(width: 500, height: 300), shownAs: CGSize(width: 1000, height: 600)) == nil)
    }

    @Test func triesLessAndLessOftenAndGivesUp() {
        let start = SuspendingClock.now
        var now = start, plan = Reconnect(at: start), pauses: [Duration] = []
        while let pause = plan.next(at: now), pauses.count < 100 {
            pauses.append(pause)
            now += pause
        }
        #expect(Array(pauses.prefix(7)) == [1, 2, 4, 8, 15, 30, 30].map { .seconds($0) })
        #expect(pauses.count == 24 && now == start + .seconds(600))
    }
}
