import AppKit
import Testing
@testable import DriftCore

struct RulesTests {
    @Test(arguments: [(101, true), (8, true), (3, true), (0, false), (24, false), (25, false), (2001, false), (-1, false)])
    func popupLayers(layer: Int, isPopup: Bool) {
        #expect(WindowRules.isPopupLayer(layer) == isPopup)
    }

    @Test(arguments: [("", 47800), (" 50000 ", 50000), ("80", nil), ("70000", nil), ("abc", nil)] as [(String, UInt16?)])
    func listeningPorts(text: String, port: UInt16?) {
        #expect(Service.listeningPort(from: text) == port)
    }

    @Test func movingIsNotResizing() {
        let start = CGRect(x: 10, y: 10, width: 300, height: 200)
        #expect(WindowRules.isMoved(from: start, to: start.offsetBy(dx: 0, dy: 3)))
        #expect(!WindowRules.isMoved(from: start, to: start))
        #expect(!WindowRules.isMoved(from: start, to: CGRect(x: 5, y: 10, width: 305, height: 200)))
    }

    @Test func cornerRadiusFromAlpha() {
        #expect(WindowRules.cornerRadius(topRowAlpha: [0, 0, 40, 200, 255, 255, 255, 255, 255, 0]) == 3)
        #expect(WindowRules.cornerRadius(topRowAlpha: [255, 255]) == 0)
        #expect(WindowRules.cornerRadius(topRowAlpha: [0, 0, 0, 0]) == 0)
    }

    @Test @MainActor func shortcutsFollowTheLetterNotTheKey() throws {
        let french = try #require(KeyboardLayout.named("com.apple.keylayout.French"))
        let us = try #require(KeyboardLayout.named("com.apple.keylayout.US"))
        #expect(french.keyCode(for: "a") == 12)
        #expect(us.keyCode(for: "a") == 0)
        #expect(us.keyCode(for: "Q") == 12)
        #expect(us.keyCode(for: "\u{F700}") == nil)
    }
}

@MainActor
struct ClipboardTests {
    private let board = NSPasteboard.withUniqueName()

    @Test func copiesRichContentButNotItsOwnWrites() {
        let clipboard = Clipboard(pasteboard: board)
        #expect(clipboard.newContent() == nil)
        let item = NSPasteboardItem()
        item.setString("bold", forType: .string)
        item.setData(Data([1, 2]), forType: .png)
        board.clearContents()
        board.writeObjects([item])
        #expect(clipboard.newContent()?.items == [["public.utf8-plain-text": Data("bold".utf8), "public.png": Data([1, 2])]])
        clipboard.write(ClipboardContent(text: "x"))
        #expect(board.string(forType: .string) == "x")
        #expect(clipboard.newContent() == nil)
    }

    @Test func skipsPasswords() {
        let clipboard = Clipboard(pasteboard: board)
        board.clearContents()
        board.setString("hunter2", forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #expect(clipboard.newContent() == nil)
    }
}
