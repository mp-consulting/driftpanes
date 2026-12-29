import AppKit
import DriftCore

/// A display that exists only in this app, so windows can be bigger than the real screen. macOS has no public way to make one:
/// these are the classes its own tools use, found by name, so every step may fail on another version.
final class VirtualDisplay {
    private let display: NSObject
    let id: CGDirectDisplayID

    /// `size` in points. Sharp ones have twice the pixels. `nil` if macOS doesn't have the classes or refuses.
    init?(size: CGSize, isSharp: Bool, name: String = "Driftpanes") {
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else { return nil }
        let width = UInt32(size.width), height = UInt32(size.height), factor: UInt32 = isSharp ? 2 : 1
        let descriptor = descriptorClass.init()
        let setters = ["setName:", "setMaxPixelsWide:", "setMaxPixelsHigh:", "setSizeInMillimeters:", "setProductID:", "setVendorID:", "setSerialNum:", "setQueue:"]
        guard setters.allSatisfy({ descriptor.responds(to: NSSelectorFromString($0)) }) else { return nil }
        descriptor.setValue(name, forKey: "name")
        descriptor.setValue(width * factor, forKey: "maxPixelsWide")
        descriptor.setValue(height * factor, forKey: "maxPixelsHigh")
        // About 110 points to the inch, like a desktop display.
        descriptor.setValue(NSValue(size: CGSize(width: size.width * 25.4 / 110, height: size.height * 25.4 / 110)), forKey: "sizeInMillimeters")
        descriptor.setValue(UInt32(0x4450), forKey: "productID")
        descriptor.setValue(UInt32(0x4D50), forKey: "vendorID")
        descriptor.setValue(UInt32(1), forKey: "serialNum")
        descriptor.setValue(DispatchQueue.main, forKey: "queue")

        let create = NSSelectorFromString("initWithDescriptor:"), makeMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let apply = NSSelectorFromString("applySettings:")
        guard displayClass.instancesRespond(to: create), displayClass.instancesRespond(to: apply), modeClass.instancesRespond(to: makeMode),
              settingsClass.instancesRespond(to: NSSelectorFromString("setModes:")), settingsClass.instancesRespond(to: NSSelectorFromString("setHiDPI:")),
              let allocated = displayClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let display = allocated.perform(create, with: descriptor)?.takeRetainedValue() as? NSObject,
              let modeObject = modeClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let method = class_getInstanceMethod(modeClass, makeMode) else { return nil }
        typealias MakeMode = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> AnyObject?
        let mode = unsafeBitCast(method_getImplementation(method), to: MakeMode.self)(modeObject, makeMode, width, height, 60)
        guard let mode else { return nil }
        let settings = settingsClass.init()
        settings.setValue(isSharp ? UInt32(1) : UInt32(0), forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")
        guard let applyMethod = class_getInstanceMethod(displayClass, apply) else { return nil }
        typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        guard unsafeBitCast(method_getImplementation(applyMethod), to: Apply.self)(display, apply, settings),
              display.responds(to: NSSelectorFromString("displayID")), let id = display.value(forKey: "displayID") as? UInt32, id != 0 else { return nil }
        (self.display, self.id) = (display, id)
    }
}

/// Gives this login session a display as big as the client's screen while it's connected, so windows aren't held to the size of the
/// real one. On a Mac without a display it is the only one. Real displays show the same picture meanwhile, or their windows would stay
/// as small as they are.
///
/// It belongs to the session that asked last. One that ends doesn't take it from the next, and it stays a while after its session:
/// without it macOS makes the windows small again, and a client that lost the connection is back in seconds.
final class RoomyScreen {
    static let shared = RoomyScreen()
    static let stay = Duration.seconds(30)
    /// What was asked for, which may be sharper than what macOS made.
    private var made: (display: VirtualDisplay, size: CGSize, isSharp: Bool)?
    private weak var owner: AnyObject?
    private var leaving: Task<Void, Never>?
    private(set) var mirrored: [CGDirectDisplayID] = []
    var id: CGDirectDisplayID? { made?.display.id }

    static var online: [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    /// False if macOS won't make one. Asked again for the same, it keeps the one it has.
    func make(_ size: CGSize, isSharp: Bool, for owner: AnyObject) async -> Bool {
        leaving?.cancel()
        leaving = nil
        self.owner = owner
        if let made, made.size == size, made.isSharp == isSharp { return true }
        remove()
        guard let display = VirtualDisplay(size: size, isSharp: isSharp) ?? (isSharp ? VirtualDisplay(size: size, isSharp: false) : nil) else { return false }
        made = (display, size, isSharp)
        // macOS lists it a moment later. Not before AppKit has it, and the black screen with it: the real displays are about to show what is on it.
        for _ in 0..<30 where !NSScreen.screens.contains(where: { $0.displayID == display.id }) { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(50))
        guard made?.display === display else { return false }
        guard Self.online.contains(display.id) else {
            remove()
            return false
        }
        let others = Self.online.filter { $0 != display.id && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        if !others.isEmpty, ScreenFitter.change({ change in others.allSatisfy { CGConfigureDisplayMirrorOfDisplay(change, $0, display.id) == .success } }) { mirrored = others }
        return true
    }

    /// Takes it away for the session it belongs to: at once if the client asked, after a while if the session only ended.
    func remove(for owner: AnyObject, isLeaving: Bool) {
        guard self.owner === owner, made != nil else { return }
        guard isLeaving else { return remove() }
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: Self.stay)
            guard !Task.isCancelled else { return }
            self?.remove()
        }
    }

    /// Back to the displays this Mac has. macOS would do the same when the agent ends, also after a crash.
    func remove() {
        leaving?.cancel()
        leaving = nil
        guard made != nil else { return }
        let others = mirrored.filter { Self.online.contains($0) }
        if !others.isEmpty { _ = ScreenFitter.change { change in others.allSatisfy { CGConfigureDisplayMirrorOfDisplay(change, $0, kCGNullDirectDisplay) == .success } } }
        (made, mirrored, owner) = (nil, [], nil)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}
