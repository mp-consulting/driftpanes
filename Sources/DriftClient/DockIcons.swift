import AppKit

/// A Dock icon for each remote app with a floating window, on each Mac.
///
/// macOS gives an app one Dock icon, so each extra one is a tiny helper app: a copy of this executable
/// in a bundle with the remote app's name, signed on this Mac because macOS won't run it with a signature that doesn't match. It reports clicks on standard output and quits when its input closes,
/// which also happens if this app crashes.
final class DockIcons {
    /// The same app may run on several Macs.
    struct Key: Hashable {
        var mac: UUID
        var app: String
    }

    struct Badge: Equatable {
        var color: ConnectionColor
        var isLocked = false

        /// How the helper is told.
        nonisolated var line: String { isLocked ? "\(color.rawValue) lock" : color.rawValue }

        nonisolated init(color: ConnectionColor, isLocked: Bool = false) { (self.color, self.isLocked) = (color, isLocked) }

        nonisolated init?(line: String) {
            let words = line.split(separator: " ")
            guard let color = words.first.flatMap({ ConnectionColor(rawValue: String($0)) }) else { return nil }
            self.init(color: color, isLocked: words.last == "lock")
        }
    }

    struct Icon {
        var picture: NSImage
        var badge: Badge
        /// The Mac's name, for the icon's menu.
        var mac: String
    }

    private struct Helper {
        let process: Process
        let input: Pipe
        let output: Pipe
        var badge: Badge
    }

    private var helpers: [Key: Helper] = [:]
    private var starting: Set<Key> = []
    private var wanted: [Key: Icon] = [:]
    private let onActivate: (Key) -> Void
    private let onQuit: (Key) -> Void
    private let onStop: (Key) -> Void
    private let folder = URL.cachesDirectory.appending(path: "Driftpane/Dock", directoryHint: .isDirectory)

    private let executable: URL?

    init(executable: URL? = Bundle.main.executableURL, onActivate: @escaping (Key) -> Void, onQuit: @escaping (Key) -> Void,
         onStop: @escaping (Key) -> Void) {
        self.executable = executable
        self.onActivate = onActivate
        self.onQuit = onQuit
        self.onStop = onStop
    }

    func show(_ icons: [Key: Icon]) {
        wanted = icons
        for (key, helper) in helpers {
            if let icon = icons[key] { tell(key, icon.badge) } else {
                helpers[key] = nil
                stop(helper)
            }
        }
        for (key, icon) in icons where helpers[key] == nil && !starting.contains(key) {
            guard let executable, let picture = icon.picture.tiffRepresentation else { continue }
            starting.insert(key)
            Task {
                // Without an icon the windows still work.
                let bundle = try? await Self.makeBundle(named: Self.fileName(for: key.app), of: key.mac, called: icon.mac, in: folder, executable: executable, picture: picture)
                starting.remove(key)
                // The badge may have changed meanwhile.
                if let bundle, let icon = wanted[key] { helpers[key] = try? start(key, bundle: bundle, badge: icon.badge) }
            }
        }
    }

    private func tell(_ key: Key, _ badge: Badge) {
        guard let helper = helpers[key], helper.badge != badge else { return }
        helpers[key]?.badge = badge
        try? helper.input.fileHandleForWriting.write(contentsOf: Data("\(badge.line)\n".utf8))
    }

    private func stop(_ helper: Helper) {
        helper.output.fileHandleForReading.readabilityHandler = nil
        try? helper.input.fileHandleForWriting.close()
    }

    private func start(_ key: Key, bundle: URL, badge: Badge) throws -> Helper {
        let helper = Helper(process: Process(), input: Pipe(), output: Pipe(), badge: badge)
        helper.process.executableURL = bundle.appending(path: "Contents/MacOS/DriftClient")
        helper.process.arguments = ["-\(DockIconApp.pictureKey)", bundle.appending(path: "Contents/Resources/icon.tiff").path,
                                    "-\(DockIconApp.badgeKey)", badge.line]
        helper.process.standardInput = helper.input
        helper.process.standardOutput = helper.output
        helper.output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            Task { @MainActor in lines.forEach { self?.handle($0, from: key) } }
        }
        // Writing to a helper that has crashed must not end this app.
        _ = fcntl(helper.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try helper.process.run()
        return helper
    }

    private func handle(_ line: String, from key: Key) {
        switch DockIconApp.Event(rawValue: line) {
        case .activate: onActivate(key)
        case .quit: onQuit(key)
        case .stop:
            helpers.removeValue(forKey: key).map(stop)
            onStop(key)
        case nil: break
        }
    }

    @concurrent
    private nonisolated static func makeBundle(named name: String, of mac: UUID, called macName: String, in folder: URL, executable: URL, picture: Data) async throws -> URL {
        let bundle = folder.appending(path: "\(mac.uuidString)/\(name).app", directoryHint: .isDirectory)
        let files = FileManager.default
        // Always a fresh copy, so it matches this version of the app.
        if files.fileExists(atPath: bundle.path) { try files.removeItem(at: bundle) }
        for path in ["Contents/MacOS", "Contents/Resources"] {
            try files.createDirectory(at: bundle.appending(path: path), withIntermediateDirectories: true)
        }
        try files.copyItem(at: executable, to: bundle.appending(path: "Contents/MacOS/DriftClient"))
        try picture.write(to: bundle.appending(path: "Contents/Resources/icon.tiff"))
        let info: [String: Any] = [
            "CFBundleExecutable": "DriftClient", "CFBundlePackageType": "APPL", "CFBundleName": name,
            "CFBundleIdentifier": "\(DockIconApp.parentID).dock.\(mac.uuidString).\(name.utf8.map { String(format: "%02x", $0) }.joined())",
            DockIconApp.macKey: macName,
            "LSMinimumSystemVersion": "14.0", "NSHighResolutionCapable": true,
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appending(path: "Contents/Info.plist"))
        let codesign = try Process.run(URL(filePath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", bundle.path])
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
        return bundle
    }

    /// A small screen in the corner tells a remote app from the same one on this Mac.
    /// At the bottom, because apps put their unread counts at the top.
    /// Its color tells which Mac, and a lock replaces the screen while that Mac is locked.
    static func badged(_ icon: NSImage, _ mark: Badge) -> NSImage {
        NSImage(size: NSSize(width: 256, height: 256), flipped: false) { bounds in
            icon.draw(in: bounds)
            let badge = NSRect(x: 154, y: 6, width: 96, height: 96)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: badge).fill()
            NSGraphicsContext.restoreGraphicsState()
            mark.color.nsColor.setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: 6, dy: 6)).fill()
            let style = NSImage.SymbolConfiguration(pointSize: 44, weight: .semibold).applying(.init(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: mark.isLocked ? "lock.fill" : "display", accessibilityDescription: nil)?.withSymbolConfiguration(style) {
                symbol.draw(in: NSRect(x: badge.midX - symbol.size.width / 2, y: badge.midY - symbol.size.height / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            }
            return true
        }
    }

    /// The name comes from the other Mac: nothing in it may lead out of the folder.
    static func fileName(for app: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_+&"))
        let name = String(String.UnicodeScalarView(app.unicodeScalars.filter(allowed.contains))).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Remote App" : String(name.prefix(40))
    }
}

/// The helper behind one Dock icon.
final class DockIconApp: NSObject, NSApplicationDelegate {
    enum Event: String { case activate, quit, stop }

    static let pictureKey = "dockIcon"
    static let badgeKey = "dockBadge"
    nonisolated static let macKey = "DriftpanesMac"
    nonisolated static let parentID = "com.mpconsulting.Driftpane"
    private let picture: String
    private let startedAt = ContinuousClock.now
    private var isParentGone = false

    private init(picture: String) { self.picture = picture }

    /// Returns true after having run as a helper.
    static func runIfRequested() -> Bool {
        guard let picture = UserDefaults.standard.string(forKey: pictureKey) else { return false }
        let delegate = DockIconApp(picture: picture)
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        showIcon(UserDefaults.standard.string(forKey: Self.badgeKey).flatMap(DockIcons.Badge.init(line:)))
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            guard data.isEmpty else {
                guard let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) else { return }
                Task { @MainActor in self.showIcon(DockIcons.Badge(line: line)) }
                return
            }
            handle.readabilityHandler = nil
            Task { @MainActor in
                self.isParentGone = true
                NSApp.terminate(nil)
            }
        }
    }

    private func showIcon(_ badge: DockIcons.Badge?) {
        guard let badge, let icon = NSImage(contentsOfFile: picture) else { return }
        NSApp.applicationIconImage = DockIcons.badged(icon, badge)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Launching isn't a click.
        if ContinuousClock.now - startedAt > .seconds(1) { activateParent() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        activateParent()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isParentGone { return .terminateNow }
        // Logging out or shutting down this Mac gives a reason, and is no request to quit anything on the other one.
        if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil {
            tell(.stop)
            return .terminateNow
        }
        // The icon goes when the remote app has quit.
        tell(.quit)
        return .terminateCancel
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        if let mac = Bundle.main.object(forInfoDictionaryKey: Self.macKey) as? String { menu.addItem(withTitle: "On \(mac)", action: nil, keyEquivalent: "") }
        menu.addItem(withTitle: "Stop Mirroring", action: #selector(stopMirroring), keyEquivalent: "").target = self
        return menu
    }

    @objc private func stopMirroring() { tell(.stop) }

    private func activateParent() {
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: Self.parentID)
        tell(.activate)
    }

    private func tell(_ event: Event) { try? FileHandle.standardOutput.write(contentsOf: Data("\(event.rawValue)\n".utf8)) }
}
