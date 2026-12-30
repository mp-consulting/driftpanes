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

    @Test func whatWillNotGrowTakesTheShapeOfItsSpaceToo() {
        // A cell of a grid here, taller than the other Mac's screen.
        let space = CGSize(width: 1463, height: 1320), stopped = CGSize(width: 1463, height: 971)
        let shaped = WindowRules.size(shapedLike: space, within: stopped)
        #expect(shaped == CGSize(width: 1076, height: 971))
        #expect(WindowRules.size(shapedLike: space, within: space) == nil && WindowRules.size(shapedLike: space, within: CGSize(width: 1450, height: 1500)) == nil)
        #expect(WindowRules.size(shapedLike: space, within: .zero) == nil)
        // Enlarged, it fills the space. Not before it has that shape, and never unasked.
        let scale = WindowRules.scale(for: shaped!, in: space, full: 1, enlarges: true)
        #expect(abs(scale * 1076 - 1463) < 2 && abs(scale * 971 - 1320) < 1)
        #expect(WindowRules.scale(for: stopped, in: space, full: 1, enlarges: true) == 1)
        #expect(WindowRules.scale(for: shaped!, in: space, full: 1) == 1)
        #expect(WindowRules.scale(for: CGSize(width: 1434, height: 1400), in: space, full: 1, enlarges: true) == CGFloat(1320) / 1400)
    }

    @Test func anOddSizeIsNeverStretchedIntoAnEvenPicture() {
        let display = CGRect(x: 0, y: 0, width: 5120, height: 1440)
        // A pixel more of the screen, and exactly as many points as pixels.
        let odd = WindowRules.evenCapture(of: CGRect(x: 0, y: 30, width: 1463, height: 1319), scale: 1, on: display)
        #expect(odd.width == 1464 && odd.height == 1320 && odd.area == CGRect(x: 0, y: 30, width: 1464, height: 1320))
        // At the display's edge there is none, so one less.
        let atEdge = WindowRules.evenCapture(of: CGRect(x: 3657, y: 121, width: 1463, height: 1319), scale: 1, on: display)
        #expect(atEdge.width == 1462 && atEdge.height == 1318 && atEdge.area.maxX == 5119 && atEdge.area.maxY == 1439)
        let even = CGRect(x: 10, y: 10, width: 800, height: 600)
        #expect(WindowRules.evenCapture(of: even, scale: 1, on: display).area == even)
        // Twice the pixels are always even.
        let sharp = WindowRules.evenCapture(of: CGRect(x: 0, y: 0, width: 1463, height: 823), scale: 2, on: display)
        #expect(sharp.width == 2926 && sharp.area.size == CGSize(width: 1463, height: 823))

        // The client shows those as they are, and only those.
        let view = CGSize(width: 1463, height: 1319)
        #expect(WindowRules.keepsSize(CGSize(width: 1464, height: 1320), in: view, pixel: 1))
        #expect(WindowRules.keepsSize(CGSize(width: 1462, height: 1318), in: view, pixel: 1))
        #expect(!WindowRules.keepsSize(view, in: view, pixel: 1))
        #expect(!WindowRules.keepsSize(CGSize(width: 1465, height: 1320), in: view, pixel: 1))
        #expect(!WindowRules.keepsSize(CGSize(width: 1464, height: 1320), in: view, pixel: 0.5))
    }

    @Test func aMadeUpDisplayStaysWithinWhatAMacCanHold() {
        let wide = ScreenMode.roomy(CGSize(width: 5120, height: 1440), isSharp: true)
        #expect(wide?.size == CGSize(width: 5120, height: 1440) && wide?.isSharp == true)
        #expect(ScreenMode.roomy(CGSize(width: 1512.4, height: 982), isSharp: false)?.size == CGSize(width: 1512, height: 982))
        // Too many pixels to be sharp, but a display all the same.
        #expect(ScreenMode.roomy(CGSize(width: 8192, height: 4320), isSharp: true)?.isSharp == false)
        for size in [CGSize(width: 20_000, height: 20_000), CGSize(width: 10, height: 10), CGSize(width: 1440, height: 100), CGSize(width: CGFloat.nan, height: 900),
                     CGSize(width: CGFloat.infinity, height: 900), CGSize(width: -1440, height: 900)] {
            #expect(ScreenMode.roomy(size, isSharp: true) == nil)
        }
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

    @Test func aPanelsOwnShadowIsNoPartOfIt() {
        // A card of glass 20 in from every side, on a shadow that is stronger below, with an arrow in the middle of the top.
        func panel(_ x: Int, _ y: Int, solid: UInt8 = 190) -> UInt8 {
            if (20..<180).contains(x), (20..<140).contains(y) || y >= 8 && (95..<105).contains(x) && y < 20 { return solid }
            return y > 140 ? 60 : 30
        }
        #expect(WindowRules.seeThroughRim(width: 200, height: 160) { panel($0, $1) } == 20)
        #expect(WindowRules.seeThroughRim(width: 200, height: 160) { _, _ in 255 } == 0)
        // Just opening, and too faint to tell.
        #expect(WindowRules.seeThroughRim(width: 200, height: 160) { panel($0, $1, solid: 70) } == 0)
    }

    @Test func somethingInTheRimOfAMenuIsNotTheMenu() {
        func menu(_ x: Int, _ y: Int) -> UInt8 { (20..<180).contains(x) && (20..<140).contains(y) ? 255 : 40 }
        #expect(!WindowRules.isRimDrawn(width: 200, height: 160, rim: 20) { menu($0, $1) })
        // Its window reaches beyond it on the left only.
        #expect(WindowRules.isRimDrawn(width: 200, height: 160, rim: 20) { x, _ in x < 150 ? 255 : 0 })
        #expect(!WindowRules.isRimDrawn(width: 200, height: 160, rim: 0) { _, _ in 255 })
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

    @Test func anEscHoldsForSomeHours() {
        #expect(CurtainRules.holds(escapeFor: .seconds(3600)))
        #expect(!CurtainRules.holds(escapeFor: .seconds(4 * 3600)))
        #expect(!CurtainRules.holds(escapeFor: .zero, lasts: .zero))
    }
}

/// The same every time.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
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

    @Test func aFieldWithoutANameIsTheOneThatWasChosen() {
        let prompt = label("Touch ID or Enter Password", 0.9)
        let list = [LockScreen.Label(text: "Cleo Roy", center: CGPoint(x: 0.5, y: 0.8), user: twins[0]), LockScreen.Label(text: "Cleo Roy", center: CGPoint(x: 0.5, y: 0.9), user: twins[1])]
        var way = LockScreenWay(to: twins[1], among: twins)
        // Whose field it is can't be told before.
        #expect([way.next(seeing: [prompt]), way.next(seeing: [prompt]), way.next(seeing: [prompt])] == [.clickBeside, .escape, .clearAndClickBeside])
        #expect(way.next(seeing: list) == .wait && way.next(seeing: list) == .click && way.target.y == 0.9)
        #expect(way.next(seeing: []) == .wait && way.next(seeing: [prompt]) == .wait && way.next(seeing: [prompt]) == .type)
        #expect(!way.wasUnclear)
    }

    @Test func aChoiceCountsOnlyForWhatComesRightAfter() {
        let prompt = label("Enter Password", 0.9)
        func twin(_ user: Int?, _ y: Double) -> LockScreen.Label { .init(text: "Cleo Roy", center: CGPoint(x: 0.5, y: y), user: user.map { twins[$0] }) }
        func chosen() -> LockScreenWay {
            var way = LockScreenWay(to: twins[0], among: twins)
            _ = way.next(seeing: [twin(0, 0.8), twin(1, 0.9)])
            #expect(way.next(seeing: [twin(0, 0.8), twin(1, 0.9)]) == .click)
            return way
        }
        // The other one's name, or one that can't be told, instead of the field.
        var way = chosen()
        #expect(way.next(seeing: [twin(1, 0.9)]) == .escape && way.next(seeing: [prompt]) != .wait)
        way = chosen()
        #expect(way.next(seeing: [twin(nil, 0.9), prompt]) != .wait && way.next(seeing: [prompt]) != .wait && way.wasUnclear)
        // Without a picture in between, it may be another field by now.
        way = chosen()
        #expect(way.next(seeing: [prompt]) == .wait)
        way.missed()
        #expect(way.next(seeing: [prompt]) != .wait && way.next(seeing: [prompt]) != .type)
        // The list was still moving.
        way = LockScreenWay(to: twins[0], among: twins)
        #expect(way.next(seeing: [twin(0, 0.7), twin(1, 0.8)]) == .wait && way.next(seeing: [twin(0, 0.8), twin(1, 0.9)]) == .wait)
        #expect(way.next(seeing: [twin(0, 0.8), twin(1, 0.9)]) == .click)
    }

    /// macOS shows the field of whoever locked it again if it believes another switch is still under way.
    @Test func givesUpWhenMacOSRefusesToSwitch() {
        let list = [label("Ana Diaz", 0.8), label("Ben Nunez", 0.9)], other = [label("Ben Nunez", 0.87), label("Enter Password", 0.9)]
        var way = LockScreenWay(to: "Ana Diaz", among: ["Ana Diaz", "Ben Nunez"])
        // That it's someone else's field at first says nothing.
        #expect(way.next(seeing: other) == .escape && way.next(seeing: other) == .escape && !way.wasRefused)
        #expect(way.next(seeing: list) == .wait && way.next(seeing: list) == .click && way.next(seeing: other) == .escape && !way.wasRefused)
        #expect(way.next(seeing: list) == .wait && way.next(seeing: list) == .click && way.next(seeing: other) == .giveUp && way.wasRefused)
    }

    @Test func nobodyIsOnTheLockScreenTwice() {
        let users = ["Marino Lopes", "Marina Lopes", "Ana"], list = [label("Marina Lopes", 0.8), label("Marina Lopes", 0.85), label("Ana", 0.9)]
        #expect(LockScreen.step(toUnlock: users[1], among: users, seeing: list) == .wake && LockScreen.isUnclear(users[1], among: users, seeing: list))
        #expect(LockScreen.step(toUnlock: "Ana", among: users, seeing: list) == .choose(CGPoint(x: 0.5, y: 0.9)))
    }

    @Test func aNameBesideTheMiddleIsNotAtTheField() {
        let notification = LockScreen.Label(text: "Ana", center: CGPoint(x: 0.42, y: 0.6))
        #expect(LockScreen.step(toUnlock: "Ana", among: ["Ana", "Ben"], seeing: [notification, label("Enter Password", 0.9)]) == .wake)
    }

    @Test func onlyAnEmojiThatWouldBeSeenCanBeMissing() throws {
        let context = try #require(CGContext(data: nil, width: 400, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let empty = try #require(context.makeImage()), box = CGRect(x: 150, y: 25, width: 100, height: 28)
        #expect(EmojiMatch.name(at: box, in: empty, among: ["Cleo Roy", "Cleo Roy 🏠"]) == "Cleo Roy")
        #expect(EmojiMatch.name(at: box, in: empty, among: ["Cleo Roy", "Cleo Roy \u{2764}"]) == nil)
    }

    @Test func aLetterMayBeMisread() {
        func step(_ text: String, _ users: String...) -> LockScreen.Step { LockScreen.step(toUnlock: users[0], among: users, seeing: [label(text, 0.87)]) }
        #expect(step("Marina Dopes", "Marina Lopes") == .type && step("Marima Lopes", "Marina Lopes") == .type && step("Marinai Lopes", "Marina Lopes") == .type)
        #expect(step("Marino Lopes", "Marina Lopes", "Marino Lopes") == .goBack)
        #expect(step("Mariny Lopes", "Marina Lopes", "Marino Lopes") == .wake)
        #expect(step("Marina Gomes", "Marina Lopes") == .wake && step("Anna", "Ana") == .wake)
    }

    private let twins = ["Cleo Roy 🏠", "Cleo Roy 👨‍💻"]

    @Test func typesOnlyWhereItIsClearWhose() {
        func step(_ labels: LockScreen.Label...) -> LockScreen.Step { LockScreen.step(toUnlock: twins[0], among: twins + ["Ana"], seeing: labels) }
        func twin(_ user: Int?, _ y: Double = 0.87) -> LockScreen.Label { .init(text: "Cleo Roy", center: CGPoint(x: 0.5, y: y), user: user.map { twins[$0] }) }
        #expect(step(twin(0)) == .type && step(twin(1)) == .goBack && step(twin(nil)) == .wake)
        #expect(step(twin(1, 0.76), twin(0)) == .choose(CGPoint(x: 0.5, y: 0.87)))
        #expect(step(twin(nil, 0.76), twin(0)) == .choose(CGPoint(x: 0.5, y: 0.87)))
        #expect(step(twin(nil), label("Ana", 0.76)) == .wake)
        #expect(LockScreen.isUnclear(twins[0], among: twins, seeing: [twin(nil)]) && !LockScreen.isUnclear(twins[0], among: twins, seeing: [twin(1), label("Ana", 0.5)]))
        #expect(!LockScreen.isUnclear("Ana", among: twins + ["Ana"], seeing: [twin(nil)]) && !LockScreen.isUnclear(twins[0], among: twins, seeing: []))
    }

    /// A lock screen as wide as a 49-inch display, at both scales.
    private func picture(_ names: [String], size: CGFloat, scale: CGFloat, width: CGFloat = 5120) throws -> CGImage {
        let height: CGFloat = 1440
        let context = try #require(CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        let colors = [CGColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1), CGColor(red: 0.6, green: 0.3, blue: 0.4, alpha: 1), CGColor(red: 0.2, green: 0.5, blue: 0.4, alpha: 1)]
        let gradient = try #require(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        // As busy as a photo: on a plain background even tiny names are found.
        var random = Seeded(state: 7)
        for _ in 0..<9000 {
            let size = CGFloat.random(in: 4...60, using: &random), place = CGPoint(x: .random(in: 0...width, using: &random), y: .random(in: 0...height * 0.6, using: &random))
            context.setFillColor(CGColor(red: .random(in: 0...0.6, using: &random), green: .random(in: 0...0.5, using: &random), blue: .random(in: 0...0.5, using: &random), alpha: 0.5))
            context.fillEllipse(in: CGRect(origin: place, size: CGSize(width: size * 2, height: size * 0.6)))
        }
        for (index, name) in names.enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): try #require(CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)),
                                                             NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.95)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: attributes))
            context.textPosition = CGPoint(x: (width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2 + 0.3, y: height * 0.13 + CGFloat(index) * 80)
            CTLineDraw(line, context)
        }
        return try #require(context.makeImage())
    }

    @Test(arguments: [(13.0, 1.0), (15, 1), (18, 1), (13, 2), (17, 2)])
    func tellsTwinsApartByTheirEmoji(size: Double, scale: Double) async throws {
        let users = twins + ["Ana"]
        for user in twins {
            let other = twins.first { $0 != user }!
            let alone = await LockScreen.read(try picture([user], size: size, scale: scale), users: users)
            // Some versions of macOS also read something into the background. That must be nobody's name.
            #expect(alone.compactMap(\.user) == [user] && !LockScreen.isUnclear(user, among: users, seeing: alone), "\(alone)")
            #expect(LockScreen.step(toUnlock: user, among: users, seeing: alone) == .type)
            #expect(LockScreen.step(toUnlock: other, among: users, seeing: alone) == .goBack)
            let both = await LockScreen.read(try picture(twins, size: size, scale: scale), users: users)
            guard case .choose(let point) = LockScreen.step(toUnlock: user, among: users, seeing: both) else { Issue.record("Not found: \(both)"); continue }
            #expect(abs(point.y - (0.87 - (user == twins[0] ? 0 : 80.0 / 1440))) < 0.02)
        }
        // Neither of them.
        #expect(await LockScreen.read(try picture(["Cleo Roy 🚗"], size: size, scale: scale), users: users).allSatisfy { $0.user == nil })
        #expect(await LockScreen.read(try picture(["Cleo Roy"], size: size, scale: scale), users: users).allSatisfy { $0.user == nil })
    }
}

struct MenuBarTests {
    private let bar = CGRect(x: 0, y: 0, width: 1440, height: 30)

    @Test func theBarIsNotJustAnyWindowUpThere() {
        #expect(MenuBarRules.isBar(layer: 24, frame: bar, on: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        #expect(!MenuBarRules.isBar(layer: 24, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), on: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        #expect(!MenuBarRules.isBar(layer: 25, frame: bar, on: CGRect(x: 0, y: 0, width: 1440, height: 900)))
    }

    @Test func iconsStartAtTheFirstOneThatShows() {
        let hidden = CGRect(x: -3000, y: 0, width: 24, height: 30), below = CGRect(x: 100, y: 900, width: 24, height: 30)
        #expect(MenuBarRules.icons([CGRect(x: 1307, y: 0, width: 113, height: 30), CGRect(x: 805, y: 3, width: 30, height: 24), hidden, below], in: bar)
            == CGRect(x: 799, y: 0, width: 641, height: 30))
        #expect(MenuBarRules.icons([], in: bar) == CGRect(x: 840, y: 0, width: 600, height: 30))
        #expect(MenuBarRules.icons([CGRect(x: 2, y: 0, width: 24, height: 30)], in: bar).minX == MenuBarRules.appleMenu(in: bar).maxX)
    }

    @Test func menusHangFromTheirIcon() {
        #expect(MenuBarRules.hangs(CGRect(x: 1100, y: 30, width: 300, height: 400), from: bar, at: 1420))
        #expect(!MenuBarRules.hangs(CGRect(x: 1100, y: 30, width: 300, height: 400), from: bar, at: 900))
        // As measured on macOS 27.3: the window of a menu starts above the bar it hangs from.
        let menu = CGRect(x: 670, y: -44, width: 258, height: 208), twin = CGRect(x: 745, y: 31, width: 108, height: 58)
        let older = CGRect(x: 745, y: 31, width: 114, height: 298)
        #expect(WindowRules.menuMargin(of: menu, twins: [older, twin]) == 75 && WindowRules.menuMargin(of: menu, twins: [older]) == 0)
        #expect(WindowRules.menuMargin(of: twin, twins: [twin]) == 0)
        #expect(!MenuBarRules.hangs(menu, from: bar, at: 773) && MenuBarRules.hangs(WindowRules.trimmed(menu, by: 75), from: bar, at: 773))
        let grid = CGRect(x: 500, y: 300, width: 300, height: 200)
        #expect(MenuBarRules.shift(of: grid, to: bar, at: 1000) == CGVector(dx: 350, dy: bar.maxY + 4 - 300))
        #expect(WindowRules.trimmed(menu, by: 75) == twin && WindowRules.trimmed(menu, by: 500) == menu)
        #expect(!MenuBarRules.hangs(CGRect(x: 1100, y: 200, width: 300, height: 400), from: bar, at: 1200))
    }

    @Test func inputStaysInTheBarOrGoesIntoTheMenu() {
        let area = CGRect(x: 1000, y: 0, width: 400, height: 30), menu = CGRect(x: 1000, y: 30, width: 200, height: 300)
        #expect(MenuBarRules.limited(CGPoint(x: 0.1, y: 5), in: area, open: [menu]) == CGPoint(x: 0.1, y: 5))
        #expect(MenuBarRules.limited(CGPoint(x: 0.1, y: 5), in: area, open: []) == CGPoint(x: 0.1, y: 0.95))
        #expect(MenuBarRules.limited(CGPoint(x: -2, y: Double.nan), in: area, open: [menu]) == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func theEdgeWaitsForThePointerToRest() {
        var edge = EdgeReveal()
        func update(_ time: Double, touches: Bool = false, inside: Bool = false, pressed: Bool = false, holds: Bool = false) -> Bool {
            edge.update(at: time, touchesEdge: touches, isInside: inside, isPressed: pressed, holds: holds)
            return edge.isOut
        }
        #expect(!update(0, touches: true) && !update(0.1, touches: true) && !update(0.2) && !update(0.3, touches: true))
        #expect(update(0.6, touches: true) && update(1, inside: true) && update(2) && update(2.3) && !update(2.5))
        // Out again, and held by a menu.
        #expect(!update(3, touches: true) && update(3.3, touches: true) && update(9, holds: true) && update(9.1))
        edge.putAway()
        #expect(!update(9.2, touches: true) && !update(20, touches: true) && !update(21) && !update(22, touches: true) && update(23, touches: true))
        edge.putAway(touchesEdge: false)
        // Someone opens a menu of this Mac.
        #expect(!update(24, touches: true, pressed: true) && !update(25, touches: true))
    }
}
