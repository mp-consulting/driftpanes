[← Driftpanes](../README.md)

# Reference

For steps, see the [how-to guides](how-to.md). For the reasons, see [About Driftpanes](about.md).

- [Requirements](#requirements)
- [Ways to connect](#ways-to-connect)
- [Connection settings](#connection-settings)
- [App settings](#app-settings)
- [Window list](#window-list)
- [Shortcuts](#shortcuts)
- [Files and clipboard](#files-and-clipboard)
- [Reconnecting](#reconnecting)
- [Virtual microphones](#virtual-microphones)
- [Known limits](#known-limits)
- [Where things are stored](#where-things-are-stored)

## Requirements

| | Your Mac | The other Mac |
|---|---|---|
| App | Driftpanes | Driftpanes Agent, same version |
| macOS | 14 or later | 14 or later, 14.2 for sound |
| Permissions | Microphone, only to use it there | Screen Recording and full Accessibility access. Access to selected apps only isn't enough. |
| State | | Logged in and unlocked, with a real or virtual display. [Nobody logged in?](how-to.md#how-to-log-in-on-a-mac-where-nobody-is-logged-in) |

## Ways to connect

| Connect by | Finds | You enter |
|---|---|---|
| Local network | A Mac on the same network, by itself | Pairing code |
| Address | A fixed address or a VPN | IP address or host name, port if not 47800, pairing code |
| SSH | A Mac you reach with `ssh` | `user@host` or an alias, agent port if not 47800, pairing code |

With several people on one Mac, the first agent listens on port 47800 and each other one on the next free port, which stays theirs. On the local network the first one has the name of the Mac, and the others have a number after it, such as Studio (2). Without SSH, your Mac has to reach those ports, too.

SSH connections run `/usr/bin/ssh`, with your keys, config and known hosts.

## Connection settings

Those marked * are also under **Options** below the window list while you're connected.

| Setting | Default | What it does |
|---|---|---|
| Color | | Marks the Mac's Dock icons, windows, menu bar and Dock |
| Halo | Medium glow | The edge around its windows: off, a thin border, or a small, medium or large glow |
| Performance * | Standard | Standard: 30 pictures a second, up to 8 Mbit/s per window. High Performance: 60 pictures a second, for fast networks |
| Black screen * | On | The other Mac's displays are black while you're connected. Esc there ends it, also for the next four hours if the connection comes back by itself. Connecting again makes them black |
| Menu bar * | Off | Its menu bar icons and Apple menu slide out at the top edge |
| Dock * | Off | Its Dock slides out next to yours, without folders, minimized windows and the Trash |
| Notifications * | Off | Its notifications show up here |
| Screen as big as this Mac's | Off | While you're connected, the other Mac works with a display the size of your biggest screen, so its windows can get as big as here. Its own displays show the same picture meanwhile. It stays for half a minute after the connection ends, for when it only dropped. Apple doesn't document how this is done, so a macOS update there may end it. Right after the other Mac's agent was updated, it can take a few minutes to appear. Not for an account there whose session isn't on that Mac's own screen, as after another user logged in: macOS gives a new display to whoever has the screen. And not while someone is using that Mac's own keyboard or mouse: it comes when you next move the pointer over one of its windows here, once they have been away for a minute. |
| Enlarge windows to fill their space | On | When a window manager gives a window more room than the other Mac's screen has, the picture is enlarged to fill it, and less sharp. Off: the window keeps its real size |

To change them while connected, choose **Options** → **Settings…**. A new address, with its name, or pairing code is used from the next connection on, the rest at once.

**Options** also has **Sound**, on by default, and **Microphone**, off for every new connection.

## App settings

| App | Settings |
|---|---|
| Driftpanes | Open at login, reconnect to the last Macs at launch, group windows by app in the window list, daily update check |
| Driftpanes Agent | Open at login, pairing code, port, paired Macs, permissions |

## Window list

The buttons above the windows change how they are shown. Driftpanes remembers it.

| Button | What it does |
|---|---|
| Group by app | With a heading for each app, or all windows together with their app's icon |
| Grid | Pictures of one size |
| List | One window per row |
| Masonry | Every picture has the shape of its window. Read it column by column: windows of one app stay together |
| Slider | The size of the pictures, in the grid and in masonry. Hidden while the window is too narrow for it |

## Shortcuts

| Keys | Where | What they do |
|---|---|---|
| ⌃⌥Tab | Any app, while a Mac is connected | Switch to a window, app or window set |
| ⌃⌥↓ | A remote window | Show all windows of its app |
| Double-click a title bar | A remote window | Fill your screen, and again to go back |
| ⇧⌘S | Driftpanes | Open Screen Sharing |
| ⌘1, ⌘2 … | Launcher | Go to that Mac |
| ⌘, | Driftpanes and the agent | Open the settings. In a remote window it opens the remote app's |

## Files and clipboard

| What | Limit |
|---|---|
| Clipboard | Text, rich text, links, images, PDFs and files. Items that password managers mark as private are never sent |
| Files copied here | Up to 20 MB and 2000 files go along when you move into a remote window. More are copied when you press ⌘V there; Paste in a menu doesn't know about those |
| Files copied there | Up to 200 MB and 2000 files. Drag out anything larger |
| Dragging out of a window | Files only, not pictures from a web page, for example |

## Reconnecting

After a lost connection Driftpanes tries again for 10 minutes, and opens the same windows in the same places. When another Mac takes over, it doesn't.
Minimized windows don't come back, and a Mac that went to sleep isn't woken.
Waking a Mac takes up to 45 seconds.

## Virtual microphones

BlackHole, Loopback, Soundflower and VB-Cable work, as long as the device keeps its name. With several, BlackHole 2ch is used. The microphone turns off when you disconnect,
when the other Mac locks or stops answering, and when you unplug it.

## Known limits

- The agent serves one Mac at a time. A new one replaces the one before. Each person logged in there has an agent of their own.
- With different versions the Macs still connect, so that you can update, but some things may not work.
- macOS's own password prompts can't be captured, so Driftpanes shows them as a form of its own while a window of that Mac is open here. Touch ID can't be used for them. In a session that isn't on that Mac's
  physical screen they may not be readable, and have to be answered there.
- When a remote app won't take the size a window manager asks for, its picture is shrunk to fit.
- While a window hangs off the edge of the remote screen, macOS shows a sharing symbol in place of its red, yellow and green buttons.
- When the remote session isn't on that Mac's physical screen, windows can't grow beyond the remote screen.
- Notifications that a Focus holds back don't come, nor any while the Mac is locked. Their buttons and replies stay there.
- Wi-Fi is less reliable than Ethernet for waking a Mac. A MacBook on battery with its lid closed doesn't wake.
- With the microphone on, sound from your speakers isn't filtered out.

## Where things are stored

| Folder | What's in it |
|---|---|
| `~/Library/Application Support/Driftpane/` | Connections, codes, keys, window sets and the activity log, readable only by your account |
| `~/Library/Application Support/Driftpane/Dropped` | On the other Mac: files you dropped or pasted, removed a week after their last change |
| `/Users/Shared/.driftpanes-agent-<user ID>.json` | On the other Mac: the port of that user's agent. Everyone there can read it |
| `~/Library/Caches/Driftpane/Copied` | On your Mac: files copied there, removed just as late |
