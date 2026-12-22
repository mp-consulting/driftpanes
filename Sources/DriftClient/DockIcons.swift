import AppKit

/// A Dock icon for each remote app with a floating window.
///
/// macOS gives an app one Dock icon, so each extra one is a tiny helper app: a copy of this executable
/// in a bundle with the remote app's name, signed on this Mac because macOS won't run it with a signature that doesn't match. It reports clicks on standard output and quits when its input closes,
/// which also happens if this app crashes.
final class DockIcons {
    private struct Helper {
        let process: Process
        let input: Pipe
        let output: Pipe
    }

    private var helpers: [String: Helper] = [:]
    private var starting: Set<String> = []
    private var wanted: Set<String> = []
    private let onActivate: (String) -> Void
    private let onQuit: (String) -> Void
    private let onStop: (String) -> Void
    private let folder = URL.cachesDirectory.appending(path: "Driftpane/Dock", directoryHint: .isDirectory)

    private let executable: URL?

    init(executable: URL? = Bundle.main.executableURL, onActivate: @escaping (String) -> Void, onQuit: @escaping (String) -> Void,
         onStop: @escaping (String) -> Void) {
        self.executable = executable
        self.onActivate = onActivate
        self.onQuit = onQuit
        self.onStop = onStop
    }

    func show(_ icons: [String: NSImage]) {
        wanted = Set(icons.keys)
        for (app, helper) in helpers where !wanted.contains(app) {
            helpers[app] = nil
            stop(helper)
        }
        for (app, icon) in icons where helpers[app] == nil && !starting.contains(app) {
            guard let executable, let picture = Self.badged(icon).tiffRepresentation else { continue }
            starting.insert(app)
            Task {
                // Without an icon the windows still work.
                let bundle = try? await Self.makeBundle(named: Self.fileName(for: app), in: folder, executable: executable, picture: picture)
                starting.remove(app)
                if let bundle, wanted.contains(app) { helpers[app] = try? start(app, bundle: bundle) }
            }
        }
    }

    private func stop(_ helper: Helper) {
        helper.output.fileHandleForReading.readabilityHandler = nil
        try? helper.input.fileHandleForWriting.close()
    }

    private func start(_ app: String, bundle: URL) throws -> Helper {
        let helper = Helper(process: Process(), input: Pipe(), output: Pipe())
        helper.process.executableURL = bundle.appending(path: "Contents/MacOS/DriftClient")
        helper.process.arguments = ["-\(DockIconApp.pictureKey)", bundle.appending(path: "Contents/Resources/icon.tiff").path]
        helper.process.standardInput = helper.input
        helper.process.standardOutput = helper.output
        helper.output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            Task { @MainActor in lines.forEach { self?.handle($0, from: app) } }
        }
        try helper.process.run()
        return helper
    }

    private func handle(_ line: String, from app: String) {
        switch DockIconApp.Event(rawValue: line) {
        case .activate: onActivate(app)
        case .quit: onQuit(app)
        case .stop:
            helpers.removeValue(forKey: app).map(stop)
            onStop(app)
        case nil: break
        }
    }

    @concurrent
    private nonisolated static func makeBundle(named name: String, in folder: URL, executable: URL, picture: Data) async throws -> URL {
        let bundle = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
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
            "CFBundleIdentifier": "\(DockIconApp.parentID).dock.\(name.utf8.map { String(format: "%02x", $0) }.joined())",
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
    static func badged(_ icon: NSImage) -> NSImage {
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
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: 6, dy: 6)).fill()
            let style = NSImage.SymbolConfiguration(pointSize: 44, weight: .semibold).applying(.init(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: "display", accessibilityDescription: nil)?.withSymbolConfiguration(style) {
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
        NSApp.applicationIconImage = NSImage(contentsOfFile: picture)
        FileHandle.standardInput.readabilityHandler = { handle in
            guard handle.availableData.isEmpty else { return }
            handle.readabilityHandler = nil
            Task { @MainActor in
                self.isParentGone = true
                NSApp.terminate(nil)
            }
        }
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
