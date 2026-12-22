# Driftpane

Shows windows of a remote Mac as separate local windows. Two Swift apps, no dependencies, macOS 14+:
an agent on the remote Mac and a client on the user's. `README.md` covers features, setup and limits.

## Layout

| Target | What it is |
|---|---|
| `DriftCore` | Shared: messages (`Message.swift`), framing (`Wire`), TLS and pairing (`Pairing`, `PeerConnection`), HEVC (`Video`), clipboard, keyboard layouts, and the pure decisions (`Input`, `WindowRules`) |
| `DriftAgent` | Menu bar app. `AgentServer` listens; one `Session` per client owns the streams, window list and pop-ups; `WindowStream` captures and encodes; `RemoteControl` replays input; `MenuBridge` reads and presses menus; `Accessibility` wraps the C API |
| `DriftClient` | AppKit app with SwiftUI views. `ClientModel` is the state; `SavedConnection` and `SSHTunnel` get to the agent; `RemoteWindowController` and `RemoteView` are a floating window; `MenuMirror` swaps the menu bar |
| `Resources/` | The icons, drawn by `scripts/make-icon.swift` |

## Commands

```sh
# Files in iCloud folders carry Finder metadata that codesign rejects: build outside the repo.
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
DRIFTPANE_LIVE=1 swift test --scratch-path ~/Library/Caches/Driftpane/build --filter LiveTests   # read-only, needs Accessibility

scripts/bundle.sh                          # signed universal apps and zips in ~/Library/Caches/Driftpane/dist
DRIFTPANE_CONNECT="<name>" swift test --scratch-path ~/Library/Caches/Driftpane/build --filter connectsToARealAgent   # a saved connection; replaces the client using it
NOTARY_PROFILE=<profile> scripts/bundle.sh # also notarized
swift scripts/make-icon.swift client Resources/client.icns   # and agent; a .png path gives docs/icon-*.png
DRIFTPANE_SCREENSHOTS=$PWD/docs/screenshots swift test --scratch-path ~/Library/Caches/Driftpane/build --filter Screenshots
```

## Rules

- **No Claude attribution in git.** Commit messages and pull request descriptions carry no `Co-Authored-By: Claude`
  trailer and no "Generated with Claude Code" line.
- **The agent gives full control of a Mac.** Never accept a connection without the pairing code, never log codes, typed
  text, clipboard content or window titles, and let input reach only floated windows and their pop-ups (`Session.target`).
- **Permission prompts only from the agent's menu.** Everything else uses the checks that don't prompt (`Permissions`).
- **Drop frames before encoding, never after.** Each frame depends on the one before. `WindowStream` keeps the newest
  frame and retries, because a window that stops changing sends no more.
- **Input stays in order.** `AgentServer.serve` handles one message at a time. Don't start a task per message.
- Tests never post input, touch the real clipboard or write to Application Support: pass a `SecretFile` directory and a
  unique pasteboard. Client tests talk to `FakeAgent`.
- Client and agent must speak the same version. Messages the other side doesn't know are skipped, but nothing negotiates versions.
- The app targets are main-actor by default. Code called on capture or network queues is marked `nonisolated`.
- Anything decidable without the system goes in `DriftCore`, with a test.
- Capture, replayed input and Accessibility changes can't be tested automatically. Check them on two Macs, and say so
  when you couldn't.

## macOS facts this code depends on (checked on macOS 27)

- Context menus are windows on layer 101 and alerts on 8, owned by the app. Sheets and open panels are on layer 0 like
  ordinary windows, also owned by the app; an open panel takes over 2 s to appear the first time. `Accessibility.isSheet`
  tells sheets apart: they aren't in the app's `AXWindows`.
- Accessibility can be granted for certain apps only (macOS 27: `kTCCServiceAccessibilityPerTarget` allowed,
  `kTCCServiceAccessibility` denied). `AXIsProcessTrusted()` is true then, `CGPreflightPostEventAccess()` false, and
  replayed input vanishes without an error, so `Permissions.canControl` checks both.
- In a login session that isn't on the physical screen (fast user switching, Screen Sharing as another user), events
  posted to `.cghidEventTap` don't even move the pointer; `.cgSessionEventTap` does. `Driftpane Agent.app --args -inputTest <file>`
  tries every route on a window of its own and writes what arrived.
- Accessibility has no public window ID: windows are matched by frame, then title.
- Reading Finder's whole menu bar (365 items) takes about 0.17 s with `AXUIElementCopyMultipleAttributeValues`.
- `CGEvent` and `AXPosition` use global points from the top-left; AppKit counts from the bottom-left.
- Dragging a title bar: the agent sees its window move, releases the button, puts the window back, and sends
  `windowDragStarted`; from there the client moves its own window. `PointerMapper` freezes the frame during a drag,
  otherwise the moving window would move the pointer that moves it.
- AppKit never delivers key-up while Command is held, so the client sends it itself.
- Shortcuts travel as letters and are looked up in the agent's layout: key 12 is A on AZERTY and Q on QWERTY.
- SwiftUI's app lifecycle puts its own menu bar back, hence the `NSApplicationDelegate` in `ClientApp.swift`.
- TLS with an external pre-shared key works only up to TLS 1.2 in Network.framework.
- Screen Recording and Accessibility grants follow the signature: changing the signing identity asks again.
