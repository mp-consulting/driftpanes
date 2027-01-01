import CoreGraphics
import Foundation

/// A window on the remote Mac. `frame` is in global points, origin top-left.
public struct RemoteWindow: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt32
    public var app: String
    public var title: String
    public var frame: CGRect
    /// False while minimized or on another Space.
    public var isOnScreen: Bool

    /// A whole screen is listed like a window. The window server numbers real ones from 1, so these IDs are never theirs.
    private static let firstScreenID = UInt32.max - 255
    public static func screenID(_ index: Int) -> UInt32 { firstScreenID + UInt32(clamping: min(max(index, 0), 255)) }
    public static func isScreen(_ id: UInt32) -> Bool { id >= firstScreenID }
    public var isScreen: Bool { Self.isScreen(id) }

    /// The two ends of the menu bar: the icons, whose video starts like a window's, and the Apple menu, which only takes clicks.
    public static let menuBarID = firstScreenID - 1
    public static let appleMenuID = firstScreenID - 2
    public static func isMenuBar(_ id: UInt32) -> Bool { id == menuBarID || id == appleMenuID }

    public init(id: UInt32, app: String, title: String, frame: CGRect, isOnScreen: Bool = true) {
        self.isOnScreen = isOnScreen
        self.id = id
        self.app = app
        self.title = title
        self.frame = frame
    }
}

/// A menu, sheet, alert or tooltip, shown attached to the window it belongs to.
public struct Popup: Codable, Sendable, Hashable, Identifiable {
    public var id: UInt32
    public var parentID: UInt32
    public var frame: CGRect
    /// Position relative to the parent, in points, origin top-left.
    public var offset: CGPoint
    /// Menus close when the user clicks elsewhere. Sheets and alerts don't.
    public var isMenu: Bool
    /// The invisible rim of its window on every side, in points. In the picture too, but not to be shown.
    public var margin: Double

    public init(id: UInt32, parentID: UInt32, frame: CGRect, offset: CGPoint, isMenu: Bool = false, margin: Double = 0) {
        self.isMenu = isMenu
        self.margin = margin
        self.id = id
        self.parentID = parentID
        self.frame = frame
        self.offset = offset
    }
}

extension Popup {
    /// Without the rim.
    public var visibleFrame: CGRect { WindowRules.trimmed(frame, by: margin) }
    public var visibleOffset: CGPoint { CGPoint(x: offset.x + (visibleFrame.minX - frame.minX), y: offset.y + (visibleFrame.minY - frame.minY)) }
}

/// An app the launcher can open. `id` is its bundle identifier.
public struct InstalledApp: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// How many days it was used on that Mac, and how often it was started. `nil` for never.
    public var daysUsed: Int?
    public var launches: Int?
    public var lastUsed: Date?
    public var isRunning: Bool
    /// `nil` from an older agent.
    public var isInDock: Bool?
    /// `nil` if it isn't kept there.
    public var dockPosition: Int?

    public init(id: String, name: String, daysUsed: Int? = nil, launches: Int? = nil, lastUsed: Date? = nil, isRunning: Bool = false, isInDock: Bool? = nil, dockPosition: Int? = nil) {
        self.id = id
        self.name = name
        self.daysUsed = daysUsed
        self.launches = launches
        self.lastUsed = lastUsed
        self.isRunning = isRunning
        self.isInDock = isInDock
        self.dockPosition = dockPosition
    }
}

/// One entry of a remote menu. An entry with an empty title is a separator.
public struct MenuEntry: Codable, Sendable, Equatable {
    public var title: String
    public var isEnabled: Bool
    public var isChecked: Bool
    public var shortcut: String
    /// `NSEvent.ModifierFlags` raw value.
    public var shortcutModifiers: UInt
    /// `nil` for plain items, a list (possibly empty) for submenus.
    public var children: [MenuEntry]?

    public init(title: String, isEnabled: Bool = true, isChecked: Bool = false, shortcut: String = "",
                shortcutModifiers: UInt = 0, children: [MenuEntry]? = nil) {
        self.title = title
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.shortcut = shortcut
        self.shortcutModifiers = shortcutModifiers
        self.children = children
    }
}

public struct AgentStatus: Codable, Sendable, Equatable {
    public var name: String
    public var canCapture: Bool
    public var canControl: Bool
    /// Windows can still be seen then, but everything typed or clicked would go to the lock screen.
    public var isLocked: Bool?
    public var lockedSince: Date?
    /// The full name of the user whose windows these are, as the lock screen shows it.
    public var user: String?
    /// `nil` from agents older than this field.
    public var version: Int?
    /// Of the agent app, such as "0.1.3". `nil` from agents older than this field, and in tests.
    public var appVersion: String?
    /// Hardware addresses that wake it, never to be logged. `nil` from agents older than this field.
    public var wakeAddresses: [String]?
    /// The full names of everyone the lock screen lets in, while it's locked and fast user switching is on. `nil` otherwise, and from
    /// agents older than this field. Never to be logged.
    public var logins: [String]?
    /// Everyone with an account there, each with an agent of their own. `nil` from agents older than this field.
    public var users: [MacUser]?

    /// Raise it whenever a message changes: client and agent only understand their own version.
    public static let currentVersion = 25

    public init(name: String, canCapture: Bool, canControl: Bool, isLocked: Bool? = false, lockedSince: Date? = nil, user: String? = nil, version: Int? = currentVersion, appVersion: String? = nil) {
        self.name = name
        self.canCapture = canCapture
        self.canControl = canControl
        self.isLocked = isLocked
        self.lockedSince = lockedSince
        self.user = user
        self.version = version
        self.appVersion = appVersion
    }
}

/// Someone with an account on the other Mac.
public struct MacUser: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32
    /// Never to be logged.
    public var name: String
    /// Where their agent listens. `nil` while it isn't running, as when they aren't logged in.
    public var port: UInt16?
    /// What it's called on the local network. `nil` like the port.
    public var service: String?
    /// Whose agent says this.
    public var isCurrent: Bool

    public init(id: UInt32, name: String, port: UInt16?, service: String? = nil, isCurrent: Bool = false) {
        (self.id, self.name, self.port, self.service, self.isCurrent) = (id, name, port, service, isCurrent)
    }
}

public enum UnlockProblem: String, Codable, Sendable {
    case stillLocked, notAllowed
    case noSuchUser
    /// The lock screen didn't show that user's password field, so nothing was typed.
    case notFound
    /// Someone else there has the same name but for an emoji, and it wasn't clear whose field it was. Nothing was typed.
    case unclear
    /// The Mac shows that user's session now. This one stays locked.
    case otherSession
    /// macOS there didn't switch to that user. Nothing was typed.
    case switchRefused
}
/// What becomes of the client's microphone.
public enum MicrophoneState: Codable, Sendable, Equatable {
    case playing(device: String)
    /// Apps can only record from a device, and there is none to play into.
    case noDevice
    /// It was on until now.
    case deviceGone
    case failed
}
public enum CurtainEnd: String, Codable, Sendable { case escape, notAllowed }

/// Why a click did nothing.
public enum ClickProblem: String, Codable, Sendable {
    case locked, notAllowed, covered, windowGone
}

public struct MouseInput: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case move, down, drag, up }

    public var windowID: UInt32
    public var phase: Phase
    public var button: Int
    /// Position inside the window, 0...1 on each axis, origin top-left.
    public var position: CGPoint
    public var clickCount: Int
    public var modifiers: UInt64

    public init(windowID: UInt32, phase: Phase, button: Int, position: CGPoint, clickCount: Int, modifiers: UInt64) {
        self.windowID = windowID
        self.phase = phase
        self.button = button
        self.position = position
        self.clickCount = clickCount
        self.modifiers = modifiers
    }
}

public struct ScrollInput: Codable, Sendable, Equatable {
    public var windowID: UInt32
    public var position: CGPoint
    public var deltaX: Double
    public var deltaY: Double
    public var modifiers: UInt64

    public init(windowID: UInt32, position: CGPoint, deltaX: Double, deltaY: Double, modifiers: UInt64) {
        self.windowID = windowID
        self.position = position
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.modifiers = modifiers
    }
}

public struct KeyInput: Codable, Sendable, Equatable {
    public var windowID: UInt32
    public var keyCode: UInt16
    public var isDown: Bool
    public var modifiers: UInt64
    /// What the key means in the client's keyboard layout: the text to type,
    /// or the shortcut letter when Command or Control is held.
    public var characters: String?

    public init(windowID: UInt32, keyCode: UInt16, isDown: Bool, modifiers: UInt64, characters: String? = nil) {
        self.characters = characters
        self.windowID = windowID
        self.keyCode = keyCode
        self.isDown = isDown
        self.modifiers = modifiers
    }
}

/// What only the agent sends.
public enum AgentMessage: Codable, Sendable, Equatable {
    case status(AgentStatus)
    case windows([RemoteWindow])
    /// Sent once per app and connection. `app` matches `RemoteWindow.app`.
    case appIcon(app: String, png: Data)
    /// Sent when the picture changed, while the client is watching.
    case thumbnail(windowID: UInt32, jpeg: Data)
    case streamFailed(windowID: UInt32, reason: String)
    /// Codec setup, always sent before the keyframe that needs it.
    case videoFormat(windowID: UInt32, parameterSets: [Data], pixelsPerPoint: Double)
    /// A double-click made the app zoom its window. The client fills its own screen instead, or goes back to the size before.
    case windowZoomed(windowID: UInt32)
    case cornerRadius(windowID: UInt32, points: Double)
    /// Every pop-up currently open. Their streams start without being asked for.
    case popups([Popup])
    /// An app with a floating window opened another window.
    case windowOpened(windowID: UInt32)
    /// What the user did in a floating window brought up another app, such as a link that opens in the browser. This is that app's front window.
    case appCameForward(windowID: UInt32)
    /// The user is dragging the window by its title bar: the client moves its own window from here on.
    case windowDragStarted(windowID: UInt32)
    case menu(windowID: UInt32, entries: [MenuEntry])
    /// The size of the menu bar's end with the icons, after `startStream` for it and when it changes. `nil` while there is no menu bar,
    /// such as when an app fills the screen.
    case menuBar(icons: CGSize?)
    /// Answers every press of a mouse button, once it was passed on or not.
    case clicked(windowID: UInt32, problem: ClickProblem?)
    /// Answers `unlock`. Success shows in the status.
    case unlockFailed(UnlockProblem)
    /// macOS asks for something there. Again when it changes, `nil` once it's gone. Its texts are never to be logged.
    case systemPrompt(SystemPrompt?)
    /// The screen of the agent's Mac shows again, though the client wanted it black.
    case curtainEnded(CurtainEnd)
    case apps([InstalledApp])
    case launcherIcon(appID: String, png: Data)
    case appFailed(name: String, reason: String)
    /// The user is dragging files inside a floating window. Only these can be asked for.
    case fileDragStarted(id: UInt32, windowID: UInt32, files: [DraggedFile])
    /// Files are on the clipboard there. Only these can be asked for. No `size` if it can't be told.
    case filesCopied(id: UInt32, names: [String], size: Int64?)
    /// Something was copied there that stays there, such as a password.
    case copiedPrivately
    /// Answers `fitScreen`. False if that display has no size like it.
    case screenFitted(windowID: UInt32, isFitted: Bool)
    /// Answers `roomyScreen`. False if this Mac can't make such a display.
    case roomyScreenMade(Bool)
    /// Instead of `roomyScreenMade`, or after it: someone is using that Mac, so it has its own displays until the client's pointer moves there again.
    case roomyScreenHeld
    /// Instead of `screenFitted`, or after it: someone is using that Mac, so its display has its own size until the client's pointer moves there again.
    case screenKept(windowID: UInt32)
    /// Answers `microphone(true)`, and says when it ends by itself.
    case microphoneState(MicrophoneState)
    /// Answers `dropFiles`, `dropDraggedFiles` and `copyFiles`.
    case filesDropped(transferID: UInt32, problem: String?)
    /// A banner popped up there, while the client watches for them. It's content: never log it.
    case notification(RemoteNotification)
    /// Answers `pair`: the key that connects this client from now on. Kept secret like the pairing code.
    case paired(key: Data)
    /// Another client has connected and takes over. Sent right before the end, so this one doesn't come back and take it away again.
    case replaced
}

/// What only the client sends.
public enum ClientMessage: Codable, Sendable, Equatable {
    /// Asks for a key of its own, with the pairing code as proof: a client that has a key can't get another one.
    /// `id` stays the same for a connection, so pairing again replaces the old key.
    case pair(id: UUID, name: String, code: String)
    /// Sent once the key is saved, and at the start of every connection with it. `isReturning` when the client came back by itself:
    /// then it doesn't take the agent from another one.
    case usesKey(id: UUID, isReturning: Bool? = nil)
    /// While the window list is visible.
    /// How wide the window pictures should be, in pixels. `nil` stops them.
    case watchThumbnails(width: Int?, app: String? = nil)
    /// For all windows, from now on. Standard until asked for.
    case quality(StreamQuality)
    /// Types the password on the lock screen. Neither side keeps or logs it.
    case unlock(user: String, password: String)
    /// Presses a button of that prompt, after filling in its fields if it's the one that agrees. Neither side keeps or logs the values.
    case answerPrompt(id: UInt32, values: [String], button: Int)
    /// Whether to send the notifications that pop up there. Off until asked for.
    case watchNotifications(Bool)
    /// Black on the agent's own displays, or not.
    case curtain(Bool)
    /// Gives the display of a floated whole screen about this size, until its stream stops. `nil` for its own.
    case fitScreen(windowID: UInt32, size: CGSize?)
    /// Gives the login session a display of this size in points, so its windows can get as big as on the client's screen, until the
    /// connection ends. `nil` for its own displays. `isSharp` for twice the pixels, which only a client with such a screen can show.
    case roomyScreen(size: CGSize?, isSharp: Bool)
    case startStream(windowID: UInt32)
    case stopStream(windowID: UInt32)
    case requestKeyframe(windowID: UInt32)
    case focus(windowID: UInt32)
    /// `fills` when the window was given a space: if the app won't get that small, it should at least have the same shape.
    case resize(windowID: UInt32, size: CGSize, fills: Bool)
    case requestApps
    /// Whether to send what the floating windows' apps play. Off until asked for. Clients up to version 5 ask with another
    /// message, and couldn't read this sound.
    case streamSound(Bool)
    /// Whether sound from the client is for apps to record. Off until asked for, and the sound is ignored then.
    case microphone(Bool)
    /// Answered with `windowOpened` once the app has a window.
    case openApp(id: String)
    /// Quits the app the window belongs to, the polite way: it may ask to save first.
    case quitApp(windowID: UInt32)
    /// The same for an app from the list, which may have no window here.
    case quitRunningApp(appID: String)
    /// Chooses what has ⌘N in the menus of a running app from the list. Answered with `windowOpened` or `appFailed`.
    case newWindow(appID: String)
    /// The size so far while the user is still dragging. `resize` follows at the end.
    case resizing(windowID: UInt32, size: CGSize)
    case mouse(MouseInput)
    case scroll(ScrollInput)
    case key(KeyInput)
    case releaseAllInput
    /// Closes what is open from the menu bar.
    case closeMenus
    case requestMenu(windowID: UInt32)
    /// `path` holds indexes into the menu tree. `title` guards against the menu having changed.
    case performMenuItem(windowID: UInt32, path: [Int], title: String)

    /// Lets go of the files where they were: the drag goes on in the client.
    case takeFileDrag(id: UInt32)
    /// One item of a file drag, sent as transfer `transferID`.
    case requestFile(dragID: UInt32, index: Int, transferID: UInt32)
    /// Drops a finished transfer. The position is like `MouseInput`'s.
    case dropFiles(transferID: UInt32, windowID: UInt32, position: CGPoint)
    /// The files of a remote drag were dropped on another remote window.
    case dropDraggedFiles(dragID: UInt32, windowID: UInt32, position: CGPoint)

    /// Puts a finished transfer on the clipboard there.
    case copyFiles(transferID: UInt32)
    /// All of the copied files, as one transfer.
    case requestCopiedFiles(id: UInt32, transferID: UInt32)
}

/// What both send.
public enum SharedMessage: Codable, Sendable, Equatable {
    /// Followed by file packets, entry by entry. The client chooses all transfer IDs.
    case transferStarted(id: UInt32, entries: [FileEntry])
    case transferFinished(id: UInt32, problem: String?)
    case clipboard(ClipboardContent)
}

/// What the two `PeerConnection`s tell each other. Nobody else sees these.
public enum LinkMessage: Codable, Sendable, Equatable {
    /// How many bytes have arrived so far. Only `PeerConnection` sees these.
    case received(bytes: UInt64)
    /// Asks for a `pong`, to notice when nothing gets through any more. `PeerConnection` answers by itself.
    case ping
    case pong
    /// How to reach each other directly, and the answer to that. `PeerConnection` sees to it.
    case direct(DirectOffer)
}

/// On the way it's only the message inside, without its direction. So a name may appear in one of the four lists only.
public enum Message: Codable, Sendable, Equatable {
    case agent(AgentMessage)
    case client(ClientMessage)
    case shared(SharedMessage)
    case link(LinkMessage)

    public init(from decoder: any Decoder) throws {
        // Each list refuses names it doesn't have before it looks any further.
        if let message = try? ClientMessage(from: decoder) { self = .client(message) }
        else if let message = try? AgentMessage(from: decoder) { self = .agent(message) }
        else if let message = try? SharedMessage(from: decoder) { self = .shared(message) }
        else { self = .link(try LinkMessage(from: decoder)) }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .agent(let message): try message.encode(to: encoder)
        case .client(let message): try message.encode(to: encoder)
        case .shared(let message): try message.encode(to: encoder)
        case .link(let message): try message.encode(to: encoder)
        }
    }
}

public struct VideoFrame: Sendable, Equatable {
    /// The part of a picture the window fills, from the top left, in pixels.
    public struct Content: Sendable, Equatable {
        public var width: UInt32
        public var height: UInt32

        public init(width: UInt32, height: UInt32) {
            self.width = width
            self.height = height
        }
    }

    public var windowID: UInt32
    public var isKeyframe: Bool
    /// Set while the picture has room around the window. Travels with the picture, or the two would never match during a resize.
    public var content: Content?
    public var data: Data
    /// Counts the frames of a window. `PeerConnection` sets it, and notices by it when one is missing or old.
    var number: UInt32

    public init(windowID: UInt32, isKeyframe: Bool, content: Content? = nil, data: Data) {
        self.init(windowID: windowID, isKeyframe: isKeyframe, content: content, data: data, number: 0)
    }

    init(windowID: UInt32, isKeyframe: Bool, content: Content?, data: Data, number: UInt32) {
        self.number = number
        self.windowID = windowID
        self.isKeyframe = isKeyframe
        self.content = content
        self.data = data
    }
}

public enum Packet: Sendable, Equatable {
    case message(Message)
    case video(VideoFrame)
    case file(FileChunk)
    case sound(Sound)
}
