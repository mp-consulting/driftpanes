import CoreGraphics
import Testing
@testable import DriftCore

struct DockMenuTests {
    private let chess = InstalledApp(id: "chess", name: "Chess")
    private func window(_ id: UInt32, _ title: String, app: String = "Chess") -> RemoteWindow { RemoteWindow(id: id, app: app, title: title, frame: .zero) }

    @Test func offersWhatTheAppCanDoNow() {
        func titles(_ app: InstalledApp, _ windows: [RemoteWindow] = [], takesCommands: Bool = true) -> [[String]] {
            DockMenu.sections(for: app, windows: windows, here: [2], takesCommands: takesCommands).map { $0.map(\.title) }
        }
        var open = chess
        open.isRunning = true
        #expect(titles(chess) == [["Open"]])
        #expect(titles(open) == [["New Window"], ["Quit"]])
        // The app was opened after the list was made.
        #expect(titles(chess, [window(1, "Game")]) == [["Game"], ["New Window"], ["Quit"]])
        let two = [window(1, "Game"), window(3, "Notes", app: "Editor"), window(2, "")]
        #expect(titles(open, two) == [["Game", "Chess"], ["Show All Windows", "New Window"], ["Quit"]])
        #expect(titles(open, two, takesCommands: false) == [["Game", "Chess"], ["Show All Windows"]])
        #expect(titles(open, takesCommands: false) == [])
        #expect(DockMenu.sections(for: open, windows: two, here: [2])[0].map(\.isChecked) == [false, true])
    }

    @Test func longTitlesKeepBothEnds() {
        #expect(DockMenu.shortened(String(repeating: "a", count: 60), or: "") == String(repeating: "a", count: 60))
        let long = DockMenu.shortened("Start" + String(repeating: "x", count: 200) + "End", or: "")
        #expect(long.count == 60 && long.hasPrefix("Start") && long.hasSuffix("End") && long.contains("…"))
    }

    private func item(_ title: String, _ modifiers: UInt = 1, key: String = "n", isEnabled: Bool = true) -> MenuEntry {
        MenuEntry(title: title, isEnabled: isEnabled, shortcut: key, shortcutModifiers: modifiers)
    }

    @Test func findsTheItemForANewWindow() {
        func find(_ items: [MenuEntry]) -> String? {
            MenuEntry.newWindowItem(in: [MenuEntry(title: "Apple", children: [item("Not the app's")]), MenuEntry(title: "File", children: items)], command: 1).map { "\($0.title) \($0.path)" }
        }
        #expect(find([item("Private", 3), item("Open", key: "o"), item("New")]) == "New [1, 2]")
        #expect(find([item("New", isEnabled: false)]) == nil && find([]) == nil)
        let submenu = MenuEntry(title: "New", children: [MenuEntry(title: ""), item("Window")])
        #expect(find([submenu]) == "Window [1, 0, 1]")
        #expect(find([submenu, item("Document")]) == "Document [1, 1]")
        #expect(MenuEntry.newWindowItem(in: [], command: 1) == nil)
    }
}
