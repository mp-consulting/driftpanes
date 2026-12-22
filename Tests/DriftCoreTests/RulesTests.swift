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

    @Test func sharingControlIsAnOverlay() {
        let window = CGRect(x: 364, y: 155, width: 1200, height: 800)
        #expect(WindowRules.isOverlay(CGRect(x: 373, y: 164, width: 66, height: 20), on: window))
        // A dialog, and a small window beside it.
        #expect(!WindowRules.isOverlay(CGRect(x: 600, y: 300, width: 300, height: 200), on: window))
        #expect(!WindowRules.isOverlay(CGRect(x: 340, y: 164, width: 66, height: 20), on: window))
    }

    @Test func holdsTheBottomRightCorner() throws {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let grip = try #require(WindowRules.CornerGrip(frame: CGRect(x: 100, y: 100, width: 800, height: 600), screen: screen))
        #expect(grip.handle == CGPoint(x: 896, y: 696))
        #expect(grip.target(for: CGSize(width: 900, height: 550)) == CGPoint(x: 996, y: 646))
        // Stops at the edge of the screen.
        #expect(grip.target(for: CGSize(width: 5000, height: 600)).x == 1919)
        #expect(WindowRules.CornerGrip(frame: CGRect(x: 1500, y: 100, width: 500, height: 300), screen: screen) == nil)
    }

    @Test func resizesByDraggingEdgesThatHaveRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let frame = CGRect(x: 1000, y: 100, width: 800, height: 600)
        #expect(WindowRules.edgeDrags(from: frame, to: CGSize(width: 700, height: 650), screen: screen) == [
            .init(edge: .right, offset: CGVector(dx: -100, dy: 0)), .init(edge: .bottom, offset: CGVector(dx: 0, dy: 50))])
        // 120 points fit on the right, the other 180 go to the left.
        #expect(WindowRules.edgeDrags(from: frame, to: CGSize(width: 1100, height: 600), screen: screen) == [
            .init(edge: .right, offset: CGVector(dx: 120, dy: 0)), .init(edge: .left, offset: CGVector(dx: -180, dy: 0))])
        #expect(WindowRules.edgeDrags(from: frame, to: frame.size, screen: screen).isEmpty)
        // The left edge is off the screen, so only the right one can move.
        let hanging = CGRect(x: -100, y: 100, width: 800, height: 600)
        #expect(WindowRules.edgeDrags(from: hanging, to: CGSize(width: 500, height: 600), screen: screen)
            == [.init(edge: .right, offset: CGVector(dx: -300, dy: 0))])
    }

    @Test func makesRoomBeforeGrowing() {
        let screen = CGRect(x: 0, y: 30, width: 1920, height: 969), frame = CGRect(x: 500, y: 164, width: 920, height: 436)
        #expect(WindowRules.origin(of: frame, for: CGSize(width: 1000, height: 500), screen: screen) == frame.origin)
        #expect(WindowRules.origin(of: frame, for: CGSize(width: 1440, height: 811), screen: screen) == CGPoint(x: 480, y: 164))
        #expect(WindowRules.origin(of: frame, for: CGSize(width: 2500, height: 1200), screen: screen) == CGPoint(x: 0, y: 30))
        // Partly off the screen on the left: that's where the user put it.
        #expect(WindowRules.origin(of: frame.offsetBy(dx: -700, dy: 0), for: frame.size, screen: screen) == CGPoint(x: -200, y: 164))
    }

    @Test func seesHowFarAnEdgeStillHasToGo() {
        let start = CGRect(x: 100, y: 100, width: 800, height: 600)
        let right = WindowRules.EdgeDrag(edge: .right, offset: CGVector(dx: 50, dy: 0))
        #expect(right.correction(from: start, now: CGRect(x: 100, y: 100, width: 844, height: 600)) == CGVector(dx: 6, dy: 0))
        let top = WindowRules.EdgeDrag(edge: .top, offset: CGVector(dx: 0, dy: -50))
        // Six points short of 650, so further up.
        #expect(top.correction(from: start, now: CGRect(x: 100, y: 56, width: 800, height: 644)) == CGVector(dx: 0, dy: -6))
    }

    @Test func tilesUseTheRoom() {
        let size = CGSize(width: 1320, height: 700)
        #expect(WindowRules.tiles(1, in: size, spacing: 32, caption: 28) == (1, 640))
        let four = WindowRules.tiles(4, in: size, spacing: 32, caption: 28)
        #expect(four.columns == 2 && four.width > 480)
        for count in 1...40 {
            let tiles = WindowRules.tiles(count, in: size, spacing: 32, caption: 28)
            let rows = CGFloat((count + tiles.columns - 1) / tiles.columns)
            #expect(CGFloat(tiles.columns) * (tiles.width + 32) - 32 <= size.width + 1)
            #expect(rows * (tiles.width * ThumbnailSize.ratio + 28 + 32) - 32 <= size.height + 1)
        }
    }

    @Test func fitsAScreenInTheMiddle() {
        let fitted = WindowRules.fitting(CGSize(width: 1920, height: 1080), in: CGRect(x: 0, y: 0, width: 960, height: 700))
        #expect(fitted == CGRect(x: 0, y: 80, width: 960, height: 540))
        #expect(RemoteWindow.isScreen(RemoteWindow.screenID(0)) && RemoteWindow.isScreen(RemoteWindow.screenID(900)))
        #expect(!RemoteWindow.isScreen(4_000_000))
    }

    @Test func findsWhereTheWindowEndsInThePicture() {
        #expect(WindowRules.edge(from: 700, to: 760) { $0 < 731 } == 731)
        #expect(WindowRules.edge(from: 700, to: 760) { _ in false } == 700)
        #expect(WindowRules.edge(from: 700, to: 700) { _ in true } == 700)
    }

    @Test func contentFillsTheViewAndTheRestLiesOutside() {
        let placed = WindowRules.placement(of: CGSize(width: 1400, height: 900), showing: CGSize(width: 700, height: 600), in: CGSize(width: 770, height: 600))
        #expect(placed == CGRect(x: 0, y: 0, width: 1540, height: 900))
    }

    @Test func whatWillNotShrinkTakesTheShapeOfItsSpace() {
        let space = CGSize(width: 411, height: 799)
        #expect(WindowRules.size(shapedLike: space, for: CGSize(width: 600, height: 804)) == CGSize(width: 600, height: 1166))
        #expect(WindowRules.size(shapedLike: space, for: CGSize(width: 411, height: 804)) == nil)
        #expect(WindowRules.size(shapedLike: space, for: CGSize(width: 300, height: 200)) == nil)
        // It fills the space then.
        #expect(abs(WindowRules.scale(for: CGSize(width: 600, height: 1166), in: space, full: 1) * 1166 - space.height) < 1)
    }

    @Test func shrinksOnlyWhatDoesNotFit() {
        let space = CGSize(width: 1440, height: 806)
        #expect(WindowRules.scale(for: CGSize(width: 1440, height: 806), in: space, full: 1) == 1)
        #expect(WindowRules.scale(for: CGSize(width: 1434, height: 834), in: space, full: 1) == CGFloat(806) / 834)
        #expect(WindowRules.scale(for: CGSize(width: 1920, height: 969), in: space, full: 0.75) == 0.75)
        #expect(WindowRules.scale(for: .zero, in: space, full: 1) == 1)
    }

    @Test func movingIsNotResizing() {
        let start = CGRect(x: 10, y: 10, width: 300, height: 200)
        #expect(WindowRules.isMoved(from: start, to: start.offsetBy(dx: 0, dy: 3)))
        #expect(!WindowRules.isMoved(from: start, to: start))
        #expect(!WindowRules.isMoved(from: start, to: CGRect(x: 5, y: 10, width: 305, height: 200)))
    }

    @Test func cornersOnBlack() {
        #expect(WindowRules.alpha(ofRowOnBlack: [0, 0, 6, 30, 40, 40, 40, 30, 6, 0]) == [0, 0, 38, 191, 255, 255, 255, 191, 38, 0])
        // A black window has no corners to see.
        #expect(WindowRules.cornerRadius(topRowAlpha: WindowRules.alpha(ofRowOnBlack: [0, 0, 4, 4, 0])) == 0)
        #expect(WindowRules.alpha(ofRowOnBlack: []).isEmpty)
    }

    @Test func cornerRadiusFromAlpha() {
        #expect(WindowRules.cornerRadius(topRowAlpha: [0, 0, 40, 200, 255, 255, 255, 255, 255, 0]) == 5)
        #expect(WindowRules.cornerRadius(topRowAlpha: [255, 255]) == 0)
        #expect(WindowRules.cornerRadius(topRowAlpha: [0, 0, 0, 0]) == 0)
    }

    @Test @MainActor func shortcutsFollowTheLetterNotTheKey() throws {
        let french = try #require(KeyboardLayout.named("com.apple.keylayout.French"))
        let us = try #require(KeyboardLayout.named("com.apple.keylayout.US"))
        #expect(us.stroke(for: "A") == .init(keyCode: 0, modifiers: .maskShift) && us.stroke(for: " ")?.keyCode == 49)
        #expect(french.stroke(for: "1") == .init(keyCode: 18, modifiers: .maskShift) && french.stroke(for: "a")?.keyCode == 12)
        #expect(us.stroke(for: "👍") == nil)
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
        #expect(clipboard.change() == nil)
        let item = NSPasteboardItem()
        item.setString("bold", forType: .string)
        item.setData(Data([1, 2]), forType: .png)
        board.clearContents()
        board.writeObjects([item])
        #expect(clipboard.change() == .content(ClipboardContent(items: [["public.utf8-plain-text": Data("bold".utf8), "public.png": Data([1, 2])]])))
        clipboard.write(ClipboardContent(text: "x"))
        #expect(board.string(forType: .string) == "x")
        #expect(clipboard.change() == nil)
    }

    @Test func skipsPasswords() {
        let clipboard = Clipboard(pasteboard: board)
        board.clearContents()
        board.setString("hunter2", forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #expect(clipboard.change() == .notShared)
    }

    @Test func tellsFilesFromText() {
        let clipboard = Clipboard(pasteboard: board)
        let file = URL(filePath: "/System/Library/CoreServices/SystemVersion.plist"), folder = URL(filePath: "/System/Library", directoryHint: .isDirectory)
        board.clearContents()
        board.writeObjects([file, folder] as [NSURL])
        #expect(clipboard.change() == .files([file, folder]))
        let written = clipboard.write([file])
        #expect(clipboard.change() == nil && clipboard.isUnchanged(since: written))
        board.clearContents()
        #expect(!clipboard.isUnchanged(since: written))
    }
}

@Suite struct ThumbnailSizeTests {
    @Test(arguments: [(120.0, 256), (128.0, 256), (176.0, 512), (340.0, 768), (900.0, 768)])
    func isSharpEnoughOnARetinaScreen(points: Double, pixels: Int) {
        #expect(ThumbnailSize.pixels(forPoints: points) == pixels)
    }

    @Test func refusesExtremes() {
        #expect(ThumbnailSize.limited(-1) == 256)
        #expect(ThumbnailSize.limited(100_000) == 768)
    }
}

struct CurtainTests {
    @Test func onlyEscOnThatMacEndsIt() {
        #expect(CurtainRules.isWayOut(keyCode: 53, tag: 0))
        #expect(!CurtainRules.isWayOut(keyCode: 53, tag: CurtainRules.replayedTag))
        #expect(!CurtainRules.isWayOut(keyCode: 0, tag: 0))
    }
}

struct LockScreenTests {
    private let users = ["Ana", "Ben Núñez"]
    private func label(_ text: String, _ y: Double) -> LockScreen.Label { .init(text: text, center: CGPoint(x: 0.5, y: y)) }

    @Test func findsTheWayToAUser() {
        func step(_ user: String, _ labels: [LockScreen.Label]) -> LockScreen.Step { LockScreen.step(toUnlock: user, among: users, seeing: labels) }
        #expect(step("Ana", [label("14:41", 0.18)]) == .wake)
        #expect(step("Ana", [label("Ana", 0.02)]) == .wake)
        #expect(step("Ana", [label("Ana", 0.87), label("Enter Password", 0.9)]) == .type)
        #expect(step("Ben Núñez", [label("Ana", 0.87), label("Enter Password", 0.9)]) == .goBack)
        #expect(step("Ben Núñez", [label("Ana", 0.76), label("BEN NUNEZ", 0.82)]) == .choose(CGPoint(x: 0.5, y: 0.82)))
        #expect(LockScreen.step(toUnlock: "Cleo Roy 🏠", among: ["Ana", "Cleo Roy 🏠"], seeing: [label("Cleo Roy", 0.87)]) == .type)
        // The emoji read as a letter, unless that is someone else's name.
        #expect(LockScreen.step(toUnlock: "Cleo Roy 🏠", among: ["Ana", "Cleo Roy 🏠"], seeing: [label("Ana", 0.76), label("Cleo Roy m", 0.87)]) == .choose(CGPoint(x: 0.5, y: 0.87)))
        #expect(LockScreen.step(toUnlock: "Cleo Roy 🏠", among: ["Cleo Roy M", "Cleo Roy 🏠"], seeing: [label("Cleo Roy m", 0.87)]) == .goBack)
        #expect(LockScreen.step(toUnlock: "Cleo Roy 🏠", among: ["Cleo Roy 🚗", "Cleo Roy 🏠"], seeing: [label("Cleo Roy m", 0.87)]) == .wake)
        #expect(LockScreen.step(toUnlock: "Cleo Roy 🏠", among: ["Cleo Roy 🏠"], seeing: [label("Cleo Royston", 0.87)]) == .wake)
        #expect(LockScreen.step(toUnlock: "Eve", among: users + ["Eve"], seeing: [label("Ana", 0.76), label("Ben Nunez", 0.82)]) == .noSuchUser)
    }
}
