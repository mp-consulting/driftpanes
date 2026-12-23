<p align="center">
  <img src="docs/icon-client.png" width="128" alt="Driftpanes icon">
</p>

<h1 align="center">Driftpanes</h1>

<p align="center">Windows from another Mac, floating among your own.</p>

---

Screen Sharing shows another Mac's whole screen in one window. Driftpanes shows only the windows you pick, each as a window of its own on your desktop,
with its Dock icon, menus and sound.

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/desktop-dark.png"><img src="docs/screenshots/desktop.png" width="800" alt="A desktop with four windows. Two glow blue and one orange, the colors of two other Macs. The one without a glow is this Mac's. At the bottom is the Dock of the Mac called Studio Mac"></picture><br>
  <sub>The windows that glow come from two other Macs. The plain one is local.</sub>
</p>

It takes two apps:

<table>
  <tr>
    <td align="center"><img src="docs/icon-client.png" width="72" alt="Driftpanes icon"><br><b>Driftpanes</b><br>on the Mac in front of you</td>
    <td align="center"><img src="docs/icon-agent.png" width="72" alt="Driftpanes Agent icon"><br><b>Driftpanes Agent</b><br>on the other Mac</td>
  </tr>
</table>

> **Status: early.** It works between two Macs, but few apps have been tried.

| | |
|---|---|
| **[Get started](#get-started)** | New here? Bring your first window over. |
| **[How-to guides](#how-to-guides)** | Steps for one task, such as connecting over SSH or using your microphone. |
| **[Reference](#reference)** | Requirements, options, shortcuts, limits and files. |
| **[About Driftpanes](#about-driftpanes)** | How it works, why it works that way, and what that means for security. |

## Get started

We'll bring one window from another Mac to yours. You need two Macs with macOS 14 or later on the same network, and a few minutes at each.

**1. Start the agent on the other Mac.** From the [latest release](https://github.com/mp-consulting/driftpanes/releases/latest), download
`Driftpanes-Agent-<version>.zip` there. Unzip it, move the app to Applications and open it. Its icon appears in the menu bar. If other MP Consulting
apps are running, look under the MP icon they share.

**2. Allow it to show and control windows.** In the agent's menu, choose **Allow Screen Recording…** and **Allow Accessibility…**, and turn the agent on
in the System Settings page that opens each time. Then quit the agent and open it again. In its **Settings…** both now say Allowed.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/agent-dark.png"><img src="docs/screenshots/agent.png" width="360" alt="The settings of the agent: the pairing code, the port, and Screen Recording and Accessibility, both allowed"></picture>

**3. Install Driftpanes on your Mac.** Download the disk image from the same release, drag Driftpanes to Applications and open it. The connection list
appears, with the other Mac under "Found on this network".

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/connections-dark.png"><img src="docs/screenshots/connections.png" width="360" alt="The connection list: three saved Macs, each with a color, and one found on this network"></picture>

**4. Connect.** Add the other Mac, type the pairing code from the agent's menu, save, and click **Connect**. You now see that Mac's apps on the left, and
live pictures of their windows on the right.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/windows-dark.png"><img src="docs/screenshots/windows.png" width="640" alt="The window list of a connected Mac: its apps in a sidebar, live pictures of their windows next to it, and the Options menu at the bottom right"></picture>

**5. Click a window.** It opens on your desktop, blurred until its first picture arrives. Move it, type in it, and look at the menu bar: those
are the app's own menus. Its icon is in your Dock, marked with a small screen.

That's all it takes. Next time you only click **Connect**: the code was needed once.

## How-to guides

### How to connect over SSH

Use this for a Mac you already reach with `ssh`. Remote Login has to be on there.

1. In Terminal, connect to it once with `ssh`, to accept its host key. The key you use must work without typing a password.
2. In Driftpanes, add a connection and set **Connect by** to SSH. Enter `user@host`, or an alias from `~/.ssh/config`.
3. If the agent isn't on that Mac yet, click **Install or Update…**. It is copied there and opened, and the pairing code is filled in.
4. Allow Screen Recording and Accessibility on that Mac, as in [step 2 above](#get-started), then connect.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/editor-dark.png"><img src="docs/screenshots/editor.png" width="440" alt="Editing an SSH connection"></picture>

### How to connect from outside your network

Use SSH, or a VPN such as Tailscale with **Connect by** set to the address. Don't forward the agent's port to the internet.

### How to open an app that has no window yet

Click Driftpanes' Dock icon, or choose **Options** → **Open App…**. Pick an app: it opens on the other Mac, with its window here. If an app isn't listed, search for
it, or choose to show all apps in the menu next to the search field.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/launcher-dark.png"><img src="docs/screenshots/launcher.png" width="320" alt="The launcher: a search field above the apps of the other Mac"></picture>

### How to switch windows from the keyboard

- To go to any window of any connected Mac, press ⌃⌥Tab. Press it again or use the arrow keys, then Return. Type to search. Apps without a window and saved window sets
  come up too.
- To see all windows of the remote app you're in, press ⌃⌥↓.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/switcher-dark.png"><img src="docs/screenshots/switcher.png" width="480" alt="The switcher: a search field above the windows of the connected Macs, last used first"></picture>

### How to save a set of windows

1. Open the windows you want, from one or more Macs, and arrange them.
2. In the Driftpanes menu, choose **Window Sets** → **Save Current Windows…** and name the set.

To bring it back, pick it from the same menu, from the menu of the Dock icon, or, while a Mac is connected, by searching for its name with ⌃⌥Tab. Driftpanes connects to the Macs it needs and opens apps that have no window.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/switcher-search-dark.png"><img src="docs/screenshots/switcher-search.png" width="480" alt="Searching for re in the switcher finds the window set Release day, two apps and a screen"></picture>

### How to move files between the Macs

- To copy or move by hand, drag files onto a remote window, or out of one.
- To use the clipboard, copy in the Finder on one Mac and press ⌘V on the other.

If macOS on the other Mac asks for permission in the middle of a drag, choose **Allow Desktop, Documents and Downloads…** in the agent's menu.

### How to use your microphone in an app there

1. On the other Mac, install [BlackHole](https://existential.audio/blackhole/), or run `brew install blackhole-2ch`.
2. Choose **Options** → **Microphone** under the window list. The first time, macOS asks whether Driftpanes may use the microphone.
3. In the app on the other Mac, choose BlackHole as the microphone.
4. Put on headphones. Otherwise the other people hear themselves through your speakers.

If you connect again, turn it on again: it's off for every new connection.

### How to get the other Mac's notifications

1. Turn on **Notifications** under **Options**, or in the connection's settings.
2. On the other Mac, open System Settings → Notifications and allow notifications when mirroring or sharing the display. Otherwise macOS holds them back.

Click a notification to go to its app.

### How to reach the other Mac's menu bar and Dock

Turn on **Menu Bar** or **Dock** under **Options**. Then rest the pointer at the top edge of your screen, or at the edge where your Dock is, and the other Mac's slides out.
Right-click an app in that Dock for its windows, a new window, or to quit it there.

### How to use the whole screen

- To get it as a window, pick the screen in the window list.
- If that Mac's display is wider than yours, use **Zoom** in the window's title bar to show a part of it, or to give the display the shape of yours
  until you close the window.
- To use macOS's Screen Sharing instead, press ⇧⌘S. It must be turned on there, in System Settings → General → Sharing.

### How to unlock the other Mac

Click **Unlock…** on one of its windows and enter the password. To unlock another account, change the user first. If that doesn't work, use Screen Sharing instead.

### How to wake the other Mac

Connect to it as usual. For this to work:

- "Wake for network access" is on there, in System Settings → Energy, or Battery → Options.
- You are on the same local network, and have connected to it before.

### How to update

Choose **Check for Updates…** in the Driftpanes menu. If the agent on the other Mac is older, **Update Agent** replaces it over SSH. Without SSH, install
the new agent there by hand.

### How to take away a Mac's access

In the agent's **Settings…**, remove the Mac under **Paired Macs**. If someone may have seen the pairing code, click **New** next to it.

### How to find out what happened

Choose **Activity…** in the Driftpanes menu, or in the agent's. Search it, filter it by kind, time or Mac, or drag across the chart to pick a time.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/activity-dark.png"><img src="docs/screenshots/activity.png" width="640" alt="The activity window: kinds of events on the left, a chart by time and the list of events on the right"></picture>

## Reference

### Requirements

| | Your Mac | The other Mac |
|---|---|---|
| App | Driftpanes | Driftpanes Agent, same version |
| macOS | 14 or later | 14 or later, 14.2 for sound |
| Permissions | Microphone, only to use it there | Screen Recording and full Accessibility access. Access to selected apps only isn't enough. |
| State | | Logged in and unlocked, with a real or virtual display |

### Ways to connect

| Connect by | Finds | You enter |
|---|---|---|
| Local network | A Mac on the same network, by itself | Pairing code |
| Address | A fixed address or a VPN | IP address or host name, port if not 47800, pairing code |
| SSH | A Mac you reach with `ssh` | `user@host` or an alias, agent port if not 47800, pairing code |

SSH connections run `/usr/bin/ssh`, with your keys, config and known hosts.

### Connection settings

Those marked * are also under **Options** below the window list while you're connected.

| Setting | Default | What it does |
|---|---|---|
| Color | | Marks the Mac's Dock icons, windows, menu bar and Dock |
| Halo | Medium glow | The edge around its windows: off, a thin border, or a small, medium or large glow |
| Performance * | Standard | Standard: 30 pictures a second, up to 8 Mbit/s per window. High Performance: 60 pictures a second, for fast networks |
| Black screen * | On | The other Mac's displays are black while you're connected. Esc there ends it |
| Menu bar * | Off | Its menu bar icons and Apple menu slide out at the top edge |
| Dock * | Off | Its Dock slides out next to yours, without folders, minimized windows and the Trash |
| Notifications * | Off | Its notifications show up here |

**Options** also has **Sound**, on by default, and **Microphone**, off for every new connection.

### App settings

| App | Settings |
|---|---|
| Driftpanes | Open at login, reconnect to the last Macs at launch, the shared MP menu bar icon, daily update check |
| Driftpanes Agent | Open at login, the shared MP menu bar icon, pairing code, port, paired Macs, permissions |

### Shortcuts

| Keys | Where | What they do |
|---|---|---|
| ⌃⌥Tab | Any app, while a Mac is connected | Switch to a window, app or window set |
| ⌃⌥↓ | A remote window | Show all windows of its app |
| Double-click a title bar | A remote window | Fill your screen, and again to go back |
| ⇧⌘S | Driftpanes | Open Screen Sharing |
| ⌘1, ⌘2 … | Launcher | Go to that Mac |
| ⌘, | Driftpanes and the agent | Open the settings. In a remote window it opens the remote app's |

### Files and clipboard

| What | Limit |
|---|---|
| Clipboard | Text, rich text, links, images, PDFs and files. Items that password managers mark as private are never sent |
| Files copied here | Up to 20 MB and 2000 files go along when you move into a remote window. More are copied when you press ⌘V there; Paste in a menu doesn't know about those |
| Files copied there | Up to 200 MB and 2000 files. Drag out anything larger |
| Dragging out of a window | Files only, not pictures from a web page, for example |

### Reconnecting

After a lost connection Driftpanes tries again for 10 minutes, and opens the same windows in the same places. When another Mac takes over, it doesn't.
Waking a Mac takes up to 45 seconds.

### Virtual microphones

BlackHole, Loopback, Soundflower and VB-Cable work, as long as the device keeps its name. With several, BlackHole 2ch is used. The microphone turns off when you disconnect,
when the other Mac locks or stops answering, and when you unplug it.

### Known limits

- The agent serves one Mac at a time. A new one replaces the one before.
- With different versions the Macs still connect, so that you can update, but some things may not work.
- Password prompts may show up blank. Answer them on the other Mac or through Screen Sharing.
- When a remote app won't take the size a window manager asks for, its picture is shrunk to fit.
- While a window hangs off the edge of the remote screen, macOS shows a sharing symbol in place of its red, yellow and green buttons.
- When the remote session isn't on that Mac's physical screen, windows can't grow beyond the remote screen.
- Notifications that a Focus holds back don't come, nor any while the Mac is locked. Their buttons and replies stay there.
- Wi-Fi is less reliable than Ethernet for waking a Mac. A MacBook on battery with its lid closed doesn't wake.
- With the microphone on, sound from your speakers isn't filtered out.

### Where things are stored

| Folder | What's in it |
|---|---|
| `~/Library/Application Support/Driftpane/` | Connections, codes, keys, window sets and the activity log, readable only by your account |
| `~/Library/Application Support/Driftpane/Dropped` | On the other Mac: files you dropped or pasted, removed a week after their last change |
| `~/Library/Caches/Driftpane/Copied` | On your Mac: files copied there, removed just as late |

## About Driftpanes

### Windows instead of a screen

A remote desktop is a second desk inside a window: two Docks, two menu bars, and you switch between two worlds. Driftpanes leaves the arranging to your Mac. A remote window is a real local window, so
Mission Control, your Dock and your window manager treat it like any other. The colored halo and the badge on the Dock icon are there because it otherwise would be hard to tell which Mac you are typing on.

### One pointer, one keyboard

The app still runs on the other Mac, and macOS has a single pointer and a single focused window there. Your clicks and keys use them, so someone sitting at that Mac sees them move.
That's also why the agent takes only one Mac at a time, and why it makes the display black by default: what you do shouldn't be on show to whoever walks past.
A black screen isn't a lock, though. Mouse and keyboard there still work, and Esc brings the picture back.

Text travels as what you typed rather than as key positions, so accents, emoji and input methods arrive intact, even if one Mac is AZERTY and the other QWERTY.

### Old pictures say so

A window that doesn't change looks the same as one whose connection has died. Clicking on an old picture is how things go wrong, so windows are blurred until they are live, say so when the other Mac stops answering,
and tell you when a click didn't get through.

### Notifications and the microphone

macOS offers no way to read another app's notifications, or to record from a microphone on another Mac. Driftpanes reads notifications off the other Mac's screen, and plays your voice into a virtual audio device there.
Both work with what the system allows, and explain the extra step each of them needs.

### Security

The agent gives control of a whole Mac, so the first question is who gets in.

The pairing code is a 100-bit secret, and **anyone who has it can see and control the Mac running the agent.** So it works only once. The first connection exchanges it for a 256-bit key for that Mac alone, and the agent
shows a new code. You can take one Mac's key away without touching the others. Without a code or a key, nobody gets past the TLS handshake. Each connection also has fresh encryption keys, so a recording of it can't be
read later, not even with the key.

Once you're in, input reaches only the windows you have opened, and what pops up from them. Opening the whole screen gives up that limit, and showing the menu bar opens up its icons and the Apple menu.

Video and sound go straight from Mac to Mac over UDP where the network allows it, encrypted with keys of their own, because waiting for lost packets would make them stutter. Over SSH or for an address on the internet, both
Macs ask a public STUN server, from Cloudflare or Google, for their own address to do this. It sees that address and nothing else. The agent listens on all network interfaces, which is fine at home and a bad idea
on the open internet: SSH or a VPN adds a door in front.

The password you enter to unlock a Mac is typed there and not kept by either app. The activity log has no codes, typed text, or names of windows and files. Your microphone is never recorded, but apps on the
other Mac that may use a microphone there can record it from the virtual device while it's on.

## Contributing

```sh
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
scripts/bundle.sh   # both apps, in ~/Library/Caches/Driftpane/dist
```

The tests run each app against a stand-in for the other over real encrypted connections, and GitHub runs them on every push. They can't capture a screen or replay input, so check that by hand
on two Macs. [CLAUDE.md](CLAUDE.md) has the layout, the rules and what we learned about macOS.
