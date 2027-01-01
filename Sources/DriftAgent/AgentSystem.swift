import AppKit
import DriftCore
import IOKit.pwr_mgt
import ScreenCaptureKit

/// What a session needs of the Mac it runs on. Tests replace it, because they can't capture or post input.
struct AgentSystem {
    struct State {
        var canCapture: Bool
        var canControl: Bool
        var isLocked = false
        var lockedSince: Date?
        var user = ""
    }

    var state: () -> State = {
        State(canCapture: Permissions.canCapture, canControl: Permissions.canControl, isLocked: Permissions.isLocked,
              lockedSince: Permissions.lockedSince, user: Users.current)
    }
    /// Who can log in on the lock screen. `nil` without fast user switching.
    var logins: () -> [String]? = { Users.logins }
    /// The agents of everyone with an account. `nil` in tests that aren't about them.
    var registry: AgentRegistry?
    var mainDisplay: () -> CGDirectDisplayID = { CGMainDisplayID() }
    /// Returns at once. A big screen takes seconds to come on.
    var wakeScreen: () -> Void = {
        var assertion = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Driftpanes unlock" as CFString, kIOPMUserActiveLocal, &assertion)
    }
    /// Of this Mac's network interfaces, for waking it later.
    var wakeAddresses: () -> [String] = { WakeAddresses.current }
    /// `nil` for the size it had before. False if it can't.
    var fitScreen: (CGDirectDisplayID, CGSize?) -> Bool = { ScreenFitter.shared.fit($0, to: $1) }
    /// False while the displays show another user's session. A display made then goes to that user, not to this session.
    var isOnScreen: () -> Bool = { Permissions.isOnScreen }
    /// A display of that size in points for the whole login session, sharp if asked and possible. False if it can't.
    /// It belongs to the session that asked last.
    var makeRoomyScreen: (CGSize, Bool, AnyObject) async -> Bool = { await RoomyScreen.shared.make($0, isSharp: $1, for: $2) }
    /// How often a refused one is asked for again, and how long after the last time: the window server may have none to give for some minutes.
    var roomyScreenTries: (count: Int, wait: Duration) = (30, .seconds(10))
    /// Only for the session it belongs to. `isLeaving` for one that ended: then it stays a while, for a client that comes back.
    var removeRoomyScreen: (AnyObject, _ isLeaving: Bool) -> Void = { RoomyScreen.shared.remove(for: $0, isLeaving: $1) }
    /// Whether to notice when this Mac's own keyboard and mouse are used: on for as long as a client is connected.
    var watchLocalInput: (Bool) -> Void = { LocalInput.shared.watch($0) }
    /// How long ago that was. `nil` if nobody was seen.
    var sinceLocalInput: () -> Duration? = { LocalInput.shared.sinceLast }
    var loadCatalog: (_ floating: Set<CGWindowID>, _ attached: Set<CGWindowID>) async throws -> WindowCatalog = {
        try await WindowCatalog.load(floating: $0, attached: $1)
    }
    /// From front to back.
    var onScreen: () -> [WindowInfo] = { WindowInfo.onScreenWithMargins() }
    var frame: (CGWindowID) -> CGRect? = { WindowInfo.frame(of: $0) }
    /// `nil` while it's too early to tell.
    var isSheet: (WindowInfo) -> Bool? = { window in
        // Sheets have no title. The best there is when Accessibility shows no windows.
        Accessibility.showsWindows(pid: window.pid) ? Accessibility.isSheet(pid: window.pid, frame: window.frame) : window.title.isEmpty
    }
    var menuBarIcons: (_ apps: [pid_t]?) async -> [pid_t: [CGRect]] = { await MenuBarIcons.frames(of: $0) }
    var frontmostApp: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var loadLibrary: () async -> AppLibrary = { await AppLibrary.load() }
    /// By bundle identifier.
    var runningApp: (String) -> pid_t? = { id in
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first { !$0.isTerminated }?.processIdentifier
    }
    var activateApp: (pid_t) async -> Void = { await WindowServer.activate($0) }
    /// The polite way: it may ask to save first.
    var quitApp: (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.terminate() }
    var readMenus: (pid_t) async -> [MenuEntry] = { await MenuBridge.read(pid: $0) }
    var pressMenuItem: (_ app: pid_t, _ path: [Int], _ title: String) async -> Bool = { await MenuBridge.perform(pid: $0, path: $1, title: $2) }
    /// How long an app that was asked for a new window may take.
    var newWindowTime = Duration.seconds(10)
    /// The process that draws the banners of notifications, what it shows, and the bundle ID of a running app by its name.
    var notificationCenter: () -> pid_t? = { NotificationBanners.pid }
    var banners: (pid_t) async -> [BannerElement] = { await NotificationBanners.read(pid: $0) }
    var appID: (String) -> String? = { NotificationBanners.appID($0) }
    /// The process that shows macOS's password prompts, what is in the one it shows, and the answer to it.
    var promptAgent: () -> pid_t? = { SystemPrompts.pid }
    var readPrompt: (pid_t) async -> [SystemPrompt.Element] = { await SystemPrompts.read(pid: $0) }
    var answerPrompt: (pid_t, SystemPrompt, _ values: [String], _ button: Int) async -> Bool = { await SystemPrompts.answer(pid: $0, prompt: $1, values: $2, button: $3) }
    /// How long macOS may take to accept an answer.
    var promptPatience = Duration.seconds(4)
    var audioDevices: () -> [AudioDevice] = { AudioObject.devices() }
    var makeMicrophonePlayer: (AudioDevice) -> any MicrophonePlaying = { SoundPlayer(microphone: $0.id) }
    var makeControl: () -> any InputControl = { RemoteControl() }
    var makeClipboard: () -> Clipboard = { Clipboard() }
    var makeStream: (_ id: CGWindowID, _ window: SCWindow?, StreamQuality, PeerConnection, _ onStop: @escaping @Sendable (String) -> Void) -> any WindowStreaming = {
        WindowStream(id: $0, window: $1, quality: $2, peer: $3, onStop: $4)
    }
    /// The first pause after macOS refused a capture that is allowed.
    var capturePause = Duration.seconds(5)
    /// How long a window's picture is black all over before it's compared with the window by itself.
    var blackPictureWait = Duration.milliseconds(1500)
    /// Drops files at a global point, with `mouse` for the left button.
    var drop: @MainActor (_ files: [URL], _ point: CGPoint, _ mouse: @MainActor (MouseInput.Phase, CGPoint) -> Void) async -> Bool = {
        await FileDrop.drop($0, at: $1, mouse: $2)
    }
    /// Apps may keep using a dropped file where it is, so it stays for a while after the drop.
    var droppedFolder = URL.applicationSupportDirectory.appending(path: "Driftpane/Dropped", directoryHint: .isDirectory)
}
