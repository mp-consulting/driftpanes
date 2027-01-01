# Driftpanes

Shows windows of a remote Mac as separate local windows. Two Swift apps, macOS 14+, one dependency (menubar-kit, the menu bar icon shared with the other MP Consulting apps):
an agent on the remote Mac and a client on the user's. `README.md` is only the front page. The documentation is in `docs/`, after [Diátaxis](https://diataxis.fr): `get-started.md` (a tutorial), `how-to.md` (one task each), `reference.md` (tables) and `about.md` (why). Put new things under the kind they are, not in a feature list.

## Layout

| Target | What it is |
|---|---|
| `DriftCore` | Shared: messages (`Message.swift`), framing (`Wire`), TLS and pairing (`Pairing`, `PeerConnection`), HEVC (`Video`), sound (`Sound`, and `SoundPlayer` for both apps), clipboard, keyboard layouts, file transfers (`FileTransfer`), what macOS says when it keeps an app from the local network (`LocalNetwork`), what to say when a Mac is there but no agent answers (`NoAgent`), and the pure decisions (`Input`, `WindowRules`); also `FileInbox`, which writes arriving files off the main thread, `AppOnDisk` (version and signature of an app that may be replaced while it runs, and opening it again), `ActivityLog` with its window, and `SettingsWindow`, the same in both apps |
| `DriftAgent` | Menu bar app. `AgentServer` listens and keeps the paired clients; one `Session` per client passes on its messages to the parts: `FloatedWindows` (streams, what to capture, who may get input), `PopupTracker`, `FloatedMenuBar` (the menu bar icons and what opens from them), `WindowResizer`, `FittedScreens` (the size of a display, with `LocalInput` for whether someone is at this Mac), `WindowPictures`, `AppLauncher`, `FloatedSound`, `AgentFiles`, `NotificationWatcher` (reads banners, while asked to), `PromptWatcher` (macOS's password prompts, shown by `PromptPanel` in the client); `InputLane` keeps input in order; `AgentRegistry` finds the agents of the others logged in there, and `AgentReplacement` starts an agent again when someone replaced the app they share; `AgentSystem` is all they need of the real Mac, and what tests replace; `WindowStream` captures and encodes; `RemoteControl` replays input; `MenuBridge` reads and presses menus; `FileDrop` starts file drags; `AppLibrary` lists apps for the launcher; `AppSound` taps the sound of floated apps; `ClientMicrophone` plays the client's microphone into a virtual device; `RoomyScreen` gives the session a display as big as the client's screen; `Accessibility` wraps the C API |
| `DriftClient` | AppKit app with SwiftUI views. `Macs` holds the connected Macs and what they share (menu bar, Dock icons, keyboard, window list); `ClientModel` is the state of one, with `AgentLink` (the way there, stalls), `ConnectionSettings` (what is saved) and `FloatingWindows` (its windows here); `ConnectionStore` is the saved list; `WindowSets` are windows saved under a name, with their menu (`DriftCore/WindowPlace.swift` decides which window goes where); `SavedConnection` and `SSHTunnel` get to the agent; `AgentInstaller` puts it on another Mac over SSH (`bundle.sh` packs its zip into the client); `RemoteWindowController` and `RemoteView` are a floating window, `WindowHalo` the glow around it (an attached window of its own); `FileTransfers` moves dragged and copied files; `SharedClipboard` is copy and paste with one Mac; `LauncherView` opens remote apps, at the Dock icon with `DockPlace`, and `MacSwitcher` picks the Mac there; `OpeningSign` says that an app is being opened (`DriftCore/OpeningApps.swift` knows until when); `Microphone` turns this Mac's on and off for one Mac, and `MicrophoneCapture` records; `Notifier` posts the other Mac's notifications (never touch it in tests: it crashes without a bundle); `ScreenSharing` opens macOS's own; `WindowOverview` is App Exposé for a remote app; `WindowSwitcher` is ⌘Tab for the windows of all Macs (`SwitcherRow` has the kinds of rows, `HotKey` the shortcut, `WindowSearch` in `DriftCore` the search); `MenuMirror` swaps the menu bar; `MenuBarStrip` is another Mac's menu bar icons and Apple menu, and `DockStrip` its Dock, drawn from the launcher's list of apps; both are let out by `StripEdge` at the edge of the screen; `Updater` installs new releases (`DriftCore/Update.swift` reads them, kept like the other MP Consulting apps'); `DockIcons` runs a helper app per remote app and Mac for its Dock icon, with the badge in the color of the connection |
| `Resources/` | The icons, drawn by `scripts/make-icon.swift` |

## Commands

```sh
# Files in iCloud folders carry Finder metadata that codesign rejects: build outside the repo.
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
DRIFTPANES_LIVE=1 swift test --scratch-path ~/Library/Caches/Driftpane/build --filter LiveTests   # read-only, needs Accessibility

scripts/bundle.sh                          # signed universal apps and zips in ~/Library/Caches/Driftpane/dist
DRIFTPANES_CONNECT="<name>" swift test --scratch-path ~/Library/Caches/Driftpane/build --filter connectsToARealAgent   # a saved connection; replaces the client using it
NOTARY_PROFILE=<profile> scripts/bundle.sh # also notarized
swift scripts/make-icon.swift client Resources/client.icns   # and agent; a .png path gives docs/icon-*.png
DRIFTPANES_SCREENSHOTS=$PWD/docs/screenshots swift test --scratch-path ~/Library/Caches/Driftpane/build --filter Screenshots
```

## Rules

- **No Claude attribution in git.** Commit messages and pull request descriptions carry no `Co-Authored-By: Claude`
  trailer and no "Generated with Claude Code" line.
- **The agent gives full control of a Mac.** Never accept a connection without the pairing code or a paired Mac's key, never log codes, typed
  text, clipboard content, notifications or window titles (these also not in `WindowPlace`, which is saved; nor keys or file names, also not in `ActivityLog`), and let input reach only floated windows and their pop-ups (`FloatedWindows.target`).
  macOS's own password prompts can be answered while a window is floated, only as a whole, and only while they still ask the same (`PromptWatcher`, `SystemPrompt.asksTheSame`): their texts and what is entered are never logged or kept.
  A floated whole screen is the exception: its input goes to whatever is there. The menu bar takes the mouse only on its icons and the Apple
  menu, only while it's really there, and keys only while something of it is open (`FloatedMenuBar`).
  Without a floated window, a running app from `AppLibrary`'s list can only be asked to quit or for a new window: the enabled menu item with ⌘N, nothing else (`AppLauncher`).
- **Permission prompts only from the agent's menu and settings, on a click.** Everything else uses the checks that don't prompt (`Permissions`).
- **Drop frames before encoding, never after.** Each frame depends on the one before. `WindowStream` keeps the newest
  frame and retries, because a window that stops changing sends no more.
- **IDs belong to one Mac.** Window, drag and transfer IDs and app names repeat on another one: never use them across `ClientModel`s
  (`DockIcons.Key`, `RemoteView.performDragOperation`). An agent serves one client at a time.
- **One Mac never takes the keyboard from another.** A window the agent opens by itself stays behind unless the user asked for the app or is already
  using that Mac (`ClientModel`, `windowOpened`): they may be typing a password.
- **One agent per login session, and none passes on for another.** macOS lets no app see or control another session. The agents tell the client each other's ports
  (`AgentStatus.users`), and it connects to each directly, with a key of its own (`Macs.open`, `SavedConnection.mac`). So one user's agent never sees another's traffic. Believe
  a file in `/Users/Shared` only if it belongs to the user it names (`AgentRegistry.entry`). An agent's port and its name on the local network ("Studio", "Studio (2)") stay
  its own, also while it isn't running: saved connections go by them, and only that agent knows the key. Only one that has never listened may pick another
  port when its own is in use (`AgentPorts.next`).
- **A code belongs to an account, not to a Mac.** Installing over SSH gives the code of whoever signed in there. Fill it in only where `SavedConnection.isFor` says so.
- **Two clients never fight over an agent.** The newest one wins, unless it came back by itself (`usesKey`, `isReturning`): then it only follows its own
  old session. Otherwise `replaced` tells the other, which closes by itself: TCP drops
  what was sent last when the agent closes with input unread. To an agent that can't say it (before
  version 18), a client doesn't connect again by itself, unless it gave up on a silent connection (`ClientModel.mayReconnect`, `Reconnect`).
- **A display changes its size only while nobody is at that Mac.** `LocalInput` keeps when its own keyboard or mouse were last used (only the time, and not
  what the agent replayed), `Presence` decides. `ScreenWish` what follows. Nor is a big screen made then, or kept (`Session.holdRoomyScreen`, `roomyScreenHeld`). A size the client asked for waits (`FittedScreens`, `screenKept`) until the client's pointer moves over a window again: a click was aimed at the old picture.
- **A click can lead to another app.** `AppHandoff` decides which app came forward because of a click, Return or a menu command in a floating window, and
  `appCameForward` has the client open its front window. Not when the clicked app has just quit or hidden, and not for a floated whole screen.
- **Trust a local port only if our own `ssh` listens there** (`SSHTunnel.listens`). Screen Sharing sends a password through it.
  For a Mac found by name it opens only where the agent answered with the right key, now or the last time (`SavedConnection.address`): never look it up by name, which anyone on the network can answer to.
- **Input stays in order, and holds up nothing else.** `AgentServer.serve` handles one message at a time and never waits. What ends in a
  click, a key, the clipboard or a window that moves goes through `InputLane` (`Session.replay`); the rest is done at once. Don't start a task per message.
- **A pairing code works once.** The client exchanges it for a key (`pair`, `paired`), saves that, and says so (`usesKey`); only then does the agent
  change the code, so neither side can lose the other halfway. Pairing asks for the code again, or a client could give itself a second key
  that outlives its removal. macOS doesn't tell which key a connection used, so `usesKey` is only what the client says: fine for a name in the log, never for a decision.
- Tests against real agents set `pairs = false`, or they use up the code of the real app.
- **Whoever takes a `.file` packet calls `PeerConnection.handled`** once it's written or not needed. Until then the other side counts it as under way.
- Tests never post input, touch the real clipboard or write to Application Support: pass a `SecretFile` directory and a
  unique pasteboard. Client tests talk to `FakeAgent`, agent tests use `FakeMac`.
- Client and agent must speak the same version. Messages the other side doesn't know are skipped. `Message.swift` has one enum per direction,
  but the names are shared on the wire, so don't use one twice. Raise
  `AgentStatus.currentVersion` whenever a message changes: the client warns when the agent's differs.
- **Files from the other side are untrusted.** `FileReceiver` refuses paths and links that leave its folder, also one through another: what arrives can be sent on to the next Mac. The client asks
  for dragged files by drag ID and index, for copied ones by copy ID, and opens apps by an ID from the agent's list, never by path.
- The app was called Driftpane. Its bundle IDs, its folders in Application Support and Caches, the pairing salt and the Bonjour type
  keep that name: changing them loses permissions, saved connections or the connection to the other Mac.
- Build trial versions with `VERSION=<latest release>.1 DIST=~/Library/Caches/Driftpane/trial scripts/bundle.sh`, such as 0.1.4.1: people run the apps in
  `dist`, and with the default version `Updater` would offer the last release over it, which is older.
- The app targets are main-actor by default. Code called on capture or network queues is marked `nonisolated`.
- **An update is only as safe as `Updater`'s signature checks.** Downloads get no quarantine flag, so Gatekeeper never looks. Releases come from
  `.github/workflows/release.yml`; the disk image must be called `Driftpanes-<version>.dmg`.
- Anything decidable without the system goes in `DriftCore`, with a test.
- **Nothing big may pile up on the way.** Sound and answers to clicks arrive after the video already sent. An SSH tunnel
  buffers megabytes, so `PeerConnection` has the other side confirm what arrived, and `unsentBytes` counts the rest.
  The limits are in `StreamQuality.swift`.
- **Video and sound may skip the main connection.** `DirectLink` finds a UDP path (offers travel over the paired connection, keys are
  new each time), `DirectChannel` repairs losses and sets the speed, `VideoOrder` drops frames that can't be decoded. `PeerConnection`
  hides all of it: send a keyframe and its format with one `sendMedia`, and one after every change of `mediaWay`. Anything that must
  arrive never goes there.
- **The microphone is off until the user turns it on,** for each connection anew and for one Mac at a time. Never save that, and never record, keep or log what it
  hears. The agent ignores sound until `microphone(true)`, plays it only into a device from `AudioDevice.loopback`, and checks before each packet that the
  engine still does (`SoundPlayer.isAimed`): never into the speakers. It never taps itself (`AudioObject.processes`), or the sound would go back.
- **Say when a picture is old.** A still window sends nothing, so `PeerConnection` pings, and `WaitingOverlay` covers windows
  that have no live picture yet or whose Mac has gone silent.
- Capture, replayed input and Accessibility changes can't be tested automatically. Check them on two Macs, and say so
  when you couldn't.

## macOS facts this code depends on (checked on macOS 27)

- On a locked Mac capture goes on, but apps can't be activated and clicks go to the lock screen. `Permissions.isLocked` reads that from
  the session; no input is replayed then, except to a floated whole screen.
- A screen that is asleep isn't in ScreenCaptureKit's list, so `Session` wakes it and waits before unlocking. A big one takes seconds.
- Replayed keys do reach the lock screen. It may show only a picture, a list of users or one user's password field, so `LockScreen` reads
  the names from a capture, and `RemoteControl.unlock` types only once the right user's field shows. A click brings up the names, Esc goes
  back to the list. The password is never logged or kept.
- Two people's names there may differ only by an emoji, which text recognition doesn't read, so `EmojiMatch` looks for it in the picture. If it
  isn't clear whose field it is, nothing is typed.
- With several users logged in, a password field shows no name (macOS 27.3): Esc leads from it to the list, a click on a name there to that user's
  field, again without one. So `LockScreenWay` types into a field without a name only right after its own click on the right one, forgets that click
  when a picture is missing, and has to see everything twice.
- `loginwindow` can believe for hours that a switch between users is still under way (27.3: `switchToUser called with mSwitchInProgress already` in its log).
  A click on another user's name then leads back to the field of whoever locked the screen. `LockScreenWay` gives up after two of those (`wasRefused`).
- On a wide screen, text recognition misses names that small on a busy wallpaper, so `LockScreen.read` also gives it the middle in enlarged pieces.
  Test it on a busy background: on a plain one everything is found. The agent's log has every step on the lock screen, without the names.
- Text recognition blocks its thread while it waits for Swift's own threads, which are as few as the cores, so `LockScreen.read` runs it on a queue of its own.
  On GitHub's Macs the tests hung on that. `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test` shows such hangs here: it leaves Swift one thread.
- A display's size is changed `.forAppOnly` (`ScreenFitter`), so macOS takes it back when the agent ends, also after a crash. Displays may be missing
  from the list for a moment then, which must not close their windows (`Session.screensSettle`).
- Apps under a window that covers them completely stop drawing; at an alpha of 0.999 they don't, so `Curtain` uses that,
  and captures leave the agent out. macOS lists the agent as an app only once it has a window, so `Session.setCurtain` waits for that before other windows open. Its event tap tells a local Esc from a replayed one by `CurtainRules.replayedTag`; without
  the tap there is no black screen. Taps see no keys during secure input, so it also polls the keyboard then.
- An app can have its main window on layer 8, like Keynote's welcome screen: whatever looks for the topmost window has to count the floated one on
  any layer (`WindowInfo.top`).
- Context menus are windows on layer 101 and alerts on 8, owned by the app. Sheets and open panels are on layer 0 like
  ordinary windows, also owned by the app; an open panel takes over 2 s to appear the first time. `Accessibility.isSheet`
  tells sheets apart: they aren't in the app's `AXWindows`.
- Accessibility can be granted for certain apps only (macOS 27: `kTCCServiceAccessibilityPerTarget` allowed,
  `kTCCServiceAccessibility` denied). `AXIsProcessTrusted()` is true then, `CGPreflightPostEventAccess()` false, and
  replayed input vanishes without an error, so `Permissions.canControl` checks both.
- In a login session that isn't on the physical screen (fast user switching, Screen Sharing as another user), events
  posted to `.cghidEventTap` don't even move the pointer; `.cgSessionEventTap` does. `Driftpanes Agent.app --args -inputTest <file>`
  tries every route on a window of its own and writes what arrived.
- In such a session Accessibility shows no windows: each app lists itself as its only window. Menu bars and the Dock still
  work, so `WindowServer` raises windows by activating the app and pressing the title in its Window menu, restores them from
  the Dock, and `RemoteControl.resize` drags the edges. `-inputTestWindow <title>` checks all of it on a scratch document.
- A click lands on whatever window is on top, so `RemoteControl` puts the window on top first, waits until it really is
  (`RaiseRules`: a busy app takes a second after macOS calls it active), and drops the click otherwise. Look at `Permissions.isLocked` again after any such wait.
- Any capture filter that names a window (`desktopIndependentWindow`, `including:`) makes macOS replace the window's red, yellow
  and green buttons with a sharing control, a 66×20 window of the same app. Capturing the display minus all apps, with the
  window as the exception, doesn't, and leaves black around the window (`WindowStream.Aim`).
- Captured by itself (`desktopIndependentWindow`), a sheet comes with the whole window it is attached to, squeezed into the sheet's size. So sheets are
  cut out of the display like windows, and followed when they move; only menus and alerts go by themselves.
  An open panel exists, hidden, before it's shown, so an old `WindowCatalog` may say that it isn't on screen: believe `PopupTracker`, which has just seen it.
  Slack attaches its menus to its window, too. That shows as something in the menu's invisible rim (`WindowRules.isRimDrawn`), and from then on
  menus of that app are cut out of the display (`FloatedWindows.cutMenus`), with what is behind them: menus are see-through, and on black they look dark.
- A capture of a window cut out of the display stayed black for good, though the window was on top, drawn, and shown by its thumbnail and by a picture of the whole screen (27.3, once: Slack,
  floated while a window of the same frame had covered it for hours and the display had been made anew meanwhile). A changed filter didn't help, a new capture did. Not reproduced: a browser window
  covered for seconds is captured fine. So `FloatedWindows.restartBlack` compares a picture that stays black with the window by itself and captures anew (`BlackPicture`); that it cures this case isn't checked.
  `Driftpanes Agent.app --args -captureTest <file>` takes a still of every window each way and writes how much of it isn't black. It needs the app's own Screen Recording permission, so a build with another signature tells nothing.
- `SCStreamConfiguration.backgroundColor` doesn't retain its color, nor do the copies a stream keeps, and the agent then crashes now and then. Use `setBackground`.
- Restarting the encoder for every size makes resizing stutter. While the client resizes, capture covers the whole area
  the window may grow into, and every `VideoFrame` says how much of it the window fills. That is read from the picture's own
  pixels: the window server's answer is newer than the picture, which left black or clipped edges.
- `RemoteView` decodes video itself. `AVSampleBufferDisplayLayer` shows a picture some time after it gets it, so the picture
  and the layer's frame didn't change together.
- An edge drag loses its first few points, and apps under load lose more. `RemoteControl.dragEdge` starts inwards, then looks
  and corrects before letting go. Edges behind the Dock can't be grabbed.
- A window manager's size may not be possible for the remote app. `RemoteWindowController` then scales the picture into the
  space given, instead of growing over the Dock. It asks for exactly the local size, never for a scaled-up one: the remote screen may be
  a wide one that has far less height to give. Only if the app won't get that small does the agent ask again (`WindowResizer`, `fills`), for
  the smallest size in the same shape, or the picture would fill only part of the space.
- ScreenCaptureKit's sound is silent in a session off the physical screen, and an `including:` filter costs the window
  buttons. Core Audio process taps work there without another permission. Browsers play through helper processes, matched
  with `responsibility_get_pid_responsible_for_pid`.
- `Driftpanes Agent.app --args -soundTest <file>` tries the ways of tapping sound in the session it runs in and writes how loud it was. With `-soundTestSeconds <n>`
  it only listens to the apps that play. If an app's peak stays 0 while it plays, the app itself is silent (seen with an app that had run for hours).
- macOS has no public way to make a display. `CGVirtualDisplay` and its descriptor, settings and mode classes are there without headers (27.3), and `VirtualDisplay` finds them by name.
  `RoomyScreen` makes one as big as the client's screen while a client asks for it (`roomyScreen`), so windows aren't held to the size of the real screen. Next to a real display it is
  only one more, so the real ones are set to show the same, `.forAppOnly`, once the black screen covers it. It belongs to the session that asked last and stays 30 s after that ends: without it macOS makes the windows small again, and they don't grow back. `ScreenMode.roomy` says which sizes a client may ask for. A Mac without a display loses the 1920 × 1080 one it has instead while the new one is there, and gets it back about 1.5 s after.
  After one went away with its agent, as in an update, the window server had none to give for almost three minutes (27.3, lid closed: "no displayID available"). So `Session` asks again for five
  before it says no, beside the lane, and the client asks anew on every connection.
  `Driftpanes Agent.app --args -displayTest <file>` does all of that in the session it runs in and writes what worked; `-displayTestSize 5120x1440` for the size, `-displayTestSharp NO` for one without
  twice the pixels, `-displayTestWindow <title>` to move a scratch document there and back. Checked on the physical screen of 27.3 with and without a real display. Not checked
  with a client connected: capture, the black screen and input on it.
  In a session off the physical screen the window server makes the display, but adds it to the displays of whoever has the screen (27.3, a Mac without a display, two users: "Add 9 to the console display set").
  It never shows in the session that asked, and the other user gets one more display each time, so `Session` refuses at once there (`AgentSystem.isOnScreen`).
- Apps can only record from an audio device, and a virtual one takes a HAL driver, an administrator and a restart of coreaudiod. So the user installs BlackHole.
  Zoom and Teams bring virtual devices with input and output too, hence the names in `AudioDevice`.
- Under the hardened runtime the microphone also takes the entitlement `com.apple.security.device.audio-input` (`Resources/client.entitlements`). Without
  `NSMicrophoneUsageDescription` macOS ends the app when it asks, so `swift run` can't use it. Tests replace `MicrophoneSystem`.
- Whole screens are listed as windows with IDs from `RemoteWindow.screenID`, which the window server never gives out. They
  have no menus, sizes or pop-ups of their own, and get a real title bar on the client.
- The menu bar is one window of the window server on layer 24, and gone while an app fills the screen. Its icons aren't windows (macOS 27), but
  each app lists its own in `AXExtrasMenuBar`, the system's in `MenuBarAgent`. Asking every app takes seconds, so mostly those with icons are asked.
  Status menus are on layer 101, popovers often on 25, with any owner, so what opens is told by when and where it appears.
- Since macOS 27 the window of a menu has an invisible rim of 75 points, so one that hangs from the menu bar begins above it. A hidden twin of the
  same app has the menu's own frame (`WindowRules.menuMargin`); menus that apps draw themselves have neither. The client cuts the rim off (`Popup.margin`).
  Alerts (layer 8) have the same rim and twin. One that is all its app has is listed as a window without it (`WindowCatalog.Window.rim`), and cut out of the display with what is behind: it's glass, too.
- Under heavy load (seen at 400 on 8 cores) macOS refused captures of both agents for some minutes with `userDeclined`, though they were allowed, and then let them through again. `FloatedWindows.begin` tries again.
  It also shows its question for the permission then (seen at 100, refused for less than a second). So after a refusal nothing asks again for a while (`CapturePause`):
  whoever captures checks `FloatedWindows.isPaused` and tells it what failed.
- Panels that draw their own shadow leave a see-through rim for it, which video would show as gray. `WindowStream.shape` measures it in the picture
  (`WindowRules.seeThroughRim`), and it's cut off like that of a menu.
- What is chosen from such a menu may open anywhere, from any app (Panes' grid: layer 101, mid-screen). `FloatedMenuBar` takes what appears within 3 s of the
  choice and moves it under the icon (`shifts`); ordinary windows are announced with `windowOpened`. Close these with Esc: their icon would open the menu again.
- Banners are drawn by `com.apple.notificationcenterui`, in a window as big as the screen on layer 23 that is there only with them; its widgets are far below 0.
  In Accessibility a banner has the subrole `AXNotificationCenterBanner`, a UUID as identifier, "App, Title, Subtitle, Body" as description, and texts with the
  identifiers `title`, `subtitle` and `body` (seen on 27.3 with one banner). In that test the window was gone again after a tenth of a second, so `NotificationWatcher` looks that often.
  Alerts, stacks and an open Notification Center weren't seen: `BannerTracker` takes more than three new ones at once for the latter.
- While a display is captured, macOS holds banners back unless they are allowed when mirroring or sharing the display (reported for other apps, not checked here).
- No app hears of the pointer over the menu bar or the Dock, so `StripEdge` polls for it.
- `NSMenu.popUp` returns only when the menu is closed, and runs the run loop in another mode. Called from a task or the main queue it would hold up
  everything else there, so `DockStrip` and `AgentDelegate` open their menus with `RunLoop.perform`. The agent once hung for good on its own menu:
  opened from afar, only the agent could have passed on the click that closes it.
- A capture includes the window's own minimize and close animations, with black where the window was. `PictureHold` keeps the
  last whole picture. For the red and yellow buttons, found by color (`WindowButtons`), the client hides its window first
  and passes the click on after that; it comes back if the app asks something.
- Starting a capture takes up to 9 s on a busy Mac. The client shows the last thumbnail until then, and the agent doesn't wait
  for it before handling other messages.
- Captures of an app that was killed go on in `replayd`, and may slow down later ones. The agent ends its own on quit and SIGTERM.
- macOS cuts off a size set through Accessibility at the screen's right and bottom edges, so `RemoteControl.resize` moves the
  window first.
- Only the app knows if a double-click hit its title bar or a button in it. So the agent watches whether the window changes
  size, and `windowZoomed` tells the client to fill its own screen. A drag during the app's zoom animation has no effect.
- macOS's App Exposé shows all of Driftpanes' windows together, and ⌃↓ never reaches an app. `Shortcut` has the only
  two shortcuts `RemoteView` keeps from the remote app.
- `RegisterEventHotKey` needs no permission and takes ⌃⌥Tab from every app, so `WindowSwitcher` has it on only while a Mac is connected. Tests never register it.
- A file drag shows up as a new `changeCount` on `NSPasteboard(name: .drag)`, sometimes after the last mouse movement.
  Dropping needs a real drag session, so `FileDrop` starts one from an invisible panel under the pointer.
- The Dock's Quit sends the helper an ordinary quit event. At logout that event has a `kAEQuitReason`.
- macOS kills an app whose bundle doesn't match its signature, so `DockIcons` signs each helper on the spot.
- Accessibility has no public window ID: windows are matched by frame, then title.
- Reading Finder's whole menu bar (365 items) takes about 0.17 s with `AXUIElementCopyMultipleAttributeValues`.
- `CGEvent` and `AXPosition` use global points from the top-left; AppKit counts from the bottom-left.
- Dragging a title bar: the agent sees its window move, releases the button, puts the window back, and sends
  `windowDragStarted`; from there the client moves its own window. `PointerMapper` freezes the frame during a drag,
  otherwise the moving window would move the pointer that moves it.
- AppKit never delivers key-up while Command is held, so the client sends it itself.
- Shortcuts travel as letters and are looked up in the agent's layout: key 12 is A on AZERTY and Q on QWERTY.
- SwiftUI's app lifecycle puts its own menu bar back, hence the `NSApplicationDelegate` in `ClientApp.swift`.
- TLS with an external pre-shared key works only up to TLS 1.2 in Network.framework. Fresh keys per connection work there with suite 0xCCAC
  (ECDHE-PSK), which has no name in the SDK. Leaving the plain PSK suite out of the list doesn't refuse it.
- Once a running app has been replaced and the old one deleted, `SecCodeCopySelf` fails (100002), so `AgentReplacement` reads its own signing requirement at launch.
- macOS's password prompts belong to `com.apple.SecurityAgent`, in a window on layer 1000 that is marked as not to be shared. Accessibility reads their texts, fields and buttons (some buttons
  have only a description), and can fill in the password field (seen on 27.3 with a script that asked for administrator rights).
  The keychain's has no default button, only a cancel button, and "Always Allow" and "Allow" both take the password (`SystemPrompt.agreeing`).
- Not checked yet on two Macs, for `LocalInput` and `Presence`: that a tap at the end of the session's chain sees replayed events with their tag (`Curtain`'s, at the head, does),
  that `.hidSystemState`'s idle time leaves out what the agent replayed, and whether a display that changes its size moves the pointer by itself (`Presence.echo` assumes so).
  Taps see no keys during secure input: someone who only types a password counts as there for `Presence.stay` after what was last seen.
- WhatsApp's name begins with an invisible mark (U+200E) in some places and not in others, so the agent sends all app names without (`String.appName`).
- A listener restarted on the same port fails with "Address already in use" until the old one says it's cancelled, also with `allowLocalEndpointReuse`.
- Every `en*` interface says it's running, also without a cable, so `WakeOnLAN` takes only those with an IP address. Wi-Fi may use a private hardware
  address, so the agent sends the permanent one (`IOMACAddress`) too. Never log either. Tests set `ClientModel.sendWake`, or real packets go out.
- The Local Network permission is kept per account (`/Library/Preferences/com.apple.networkextension.plist`, one list per user), but its rules go by the build ID of the app and hold for
  the whole Mac. When an app is replaced, macOS installs the rule from every logged-in account's list again, and an account that was never asked counts as a no: right after two of three
  updates the client was kept from the network though its user allowed it (27.3, a second account logged in; the log says "Local network prohibited"). Turning it off and on in the
  user's own list brings it back. Why one update went through, and that the last rule wins, isn't established. A connection then waits with the path's `localNetworkDenied`, or for a
  name on the network with the DNS error `PolicyDenied` (both from Apple's documentation: not checked against a real refusal); `LocalNetwork.isDenied` knows both, and the client says where to turn it on
  while it keeps trying. Through SSH nothing tells it: there `ssh` is refused, not the app.
- While the login window has the screen, `/dev/console` belongs to root (not checked here on a real login window). No agent runs then, so a client that gets through SSH but finds no agent asks for the owner
  (`NoAgent.question`) and offers Screen Sharing. Not checked against a Mac where nobody is logged in.
- Screen Recording and Accessibility grants follow the signature: changing the signing identity asks again.
