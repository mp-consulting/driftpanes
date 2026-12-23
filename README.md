<p align="center">
  <img src="docs/icon-client.png" width="128" alt="Driftpanes icon">
</p>

<h1 align="center">Driftpanes</h1>

<p align="center">Windows from another Mac, floating among your own.<br>
One window per app window, instead of a whole remote desktop in a box.</p>

---

Screen Sharing shows the other Mac's entire screen in one window. Driftpanes shows only the windows you pick, each as
its own window on your desktop, with its menus in your menu bar.

> **Status: early.** It works between two Macs, but few apps have been tried. See [Development](#development) for what
> the tests cover.

<table>
  <tr>
    <td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/connections-dark.png"><img src="docs/screenshots/connections.png" width="400" alt="The connection list: Studio Mac on the local network, Build Server over SSH, Lab Mac mini by address, and one Mac found on the network"></picture></td>
    <td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/windows-dark.png"><img src="docs/screenshots/windows.png" width="400" alt="The window list of a connected Mac: its apps in a sidebar, and next to it live pictures of their windows, with two selected to float"></picture></td>
  </tr>
</table>

## Features

- **One local window per remote window.** Move, resize, minimize and layer it like any other, also with
  window managers. Each remote app gets its own Dock icon, marked with a small screen. There is no extra title
  bar: you drag the window by its own, and it isn't confined to the remote screen.
- **Sound.** You hear the apps whose windows you have open, and the other Mac stays quiet meanwhile. **Options**
  under the window list turns it off.
- **Your microphone in apps there,** for calls and voice messages. Turn on **Microphone** in **Options**. It's off for every new connection, only one
  Mac gets it at a time, and the window list says while it's on. The other Mac needs a virtual audio device for it: see [Microphone](#microphone).
- **Pick by sight.** The sidebar lists the remote apps with open windows. Pick one to see a live picture of each of its
  windows, or "All Windows" for everything; a slider sets the size. Click windows one by one, or tick an app or "All windows".
- **Fill the screen.** Double-click an empty part of a remote title bar, and again to go back.
- **All windows of an app at once.** ⌃⌥↓ spreads out the windows of the remote app you're in, like App Exposé, including
  the ones you haven't opened here.
- **Switch windows from the keyboard.** ⌃⌥Tab works in any app while a Mac is connected. It lists the windows of all connected Macs, last used first;
  press it again or use the arrow keys, and Return. Type to search, which also finds apps to open there.
- **The whole screen.** It's in the list too, and opens in a window of its own. Screen Sharing under **Options**, or ⇧⌘S in the window list,
  opens macOS's Screen Sharing instead, through an SSH tunnel if that's how you connect. Quitting Driftpanes closes that tunnel.
- **A wide display on a smaller screen.** **Zoom** in the title bar of a whole screen shows its left, center or right in the
  shape of your screen, or gives that Mac's display the shape of yours until you close the window. Windows there may move then.
- **You see what is live.** A window that is still loading is blurred and says so. When the network stalls for a few seconds,
  every window says that too, until it catches up.
- **You see what a click does.** The window says so when a click takes long or didn't get through, and why. While the other Mac is
  locked its windows can only be watched. **Unlock…** asks for the
  password and types it on that Mac's lock screen; neither app saves it. Change the user to unlock another account: that Mac then
  shows that account's session, and the windows of the first one may stay locked. Screen Sharing is there as the other way.
- **Black screen**: the other Mac's own displays are black while you're connected. **Options** under the window list, or the connection's settings, turns
  that off. Esc on that Mac shows them again; you are told, and can make them black again. It isn't a lock: mouse and keyboard there still work.
- **Windows at the Dock.** The popup at Driftpanes' Dock icon has a second tab with the windows open on the other Mac.
  Pick one to bring it here.
- **Comes back by itself.** When the connection is lost, Driftpanes tries again for ten minutes and opens the same windows in the same places. It
  does so too when you connect again later, and at launch for the Macs you were connected to; **Settings…** turns that off. When another Mac takes over, it stays away.
- **Window sets.** Save the windows you have open, from all connected Macs, under a name: **Window Sets** in the Driftpanes menu or at its Dock icon.
  Opening a set connects to its Macs, opens apps that have no window, and puts everything back in its place.
- **Sort and filter.** The app list shows what is in the other Mac's Dock, starting with the apps used most there. Its menu sorts by last
  use or name, and shows only open apps or all of them. A search always goes through all.
- **Launcher.** Click Driftpanes' Dock icon, or "Open App…". It lists the apps on the other Mac and opens one
  there, with its window here. Quit in a remote app's Dock menu quits it on the other Mac; "Stop Mirroring" only closes its windows here.
- **Drag files both ways.** Drop files or folders on a remote window, or drag them out of one to the Finder or an app.
- **Menus, dropdowns, sheets and alerts** open attached to their window. New windows of an app that is already floating
  float too.
- **Remote menus in your menu bar.** The focused app's menus are rebuilt as native menus.
- **The other Mac's menu bar icons.** Turn on "Menu bar at the top of the screen" for a connection, or Menu Bar in **Options** under the
  window list. Rest the pointer at the top edge, and a strip in the connection's color slides out with that Mac's Apple menu and menu bar
  icons. What they open appears below it. It goes away when the pointer leaves, or with a click elsewhere.
- **The other Mac's Dock.** Turn on "Dock next to this Mac's Dock" for a connection, or Dock in **Options** under the window list. Rest the
  pointer at the edge where your Dock is, and the other Mac's slides out next to it. A click brings an app's windows forward, or opens
  it there. Right-click an app for its windows by name, a new window, or to quit it there. Folders, minimized windows and the Trash aren't in it.
- **The other Mac's notifications.** Turn on Notifications for a connection, or in **Options** under the window list. What pops up there shows
  up here, with the name of that Mac, and a click brings the app's windows forward or opens it there. On the other Mac, open System Settings → Notifications
  and allow them when mirroring or sharing the display: otherwise macOS holds them back while its windows are shown here.
- **Your keyboard layout.** Text arrives as you typed it, accents, emoji and input methods included, and ⌘A is ⌘A even
  when one Mac is AZERTY and the other QWERTY.
- **Clipboard** for text, rich text, links, images and PDFs. Yours is sent only when you move into a remote window.
  Items that password managers mark as private are never sent.
- **Copy and paste files both ways.** Copy in the Finder on one Mac, press ⌘V on the other. Files up to 20 MB go along when you
  move into a remote window; larger ones are copied when you press ⌘V there, and pasted once they have arrived. Files copied on
  the other Mac come here right away, up to 200 MB and 2000 files.
- **Updates.** Checks GitHub once a day for a new release and installs it when you say so. The agent comes with it: when the one on the
  other Mac is older, **Update Agent** replaces it over SSH.
- **Activity log** on both Macs: who connected and when, which apps' windows were shown, files copied, and what went wrong. Choose
  **Activity…** in the Driftpanes menu, or in the agent's. Search it, filter by kind, time or Mac, and drag across its chart to see only that time. It never has codes, typed text, or the names of windows and files.
- **Settings** in both apps with ⌘,: opening at login, updates and the shared menu bar icon here; the pairing code, port, paired Macs and permissions in the
  agent. While a remote window has the keyboard, ⌘, opens the remote app's settings instead. **Settings…** in the Driftpanes menu always opens these.
- **Connection list** with Macs on the local network, by address, or over SSH.
- **Several Macs at once.** The window list shows each connected Mac with its apps, which you can fold away. The launcher at the Dock icon has a tab
  for each, or press ⌘1, ⌘2 and so on. Every connection has a color, which marks its
  apps' icons in the Dock. Copy on one Mac and paste on another, or drag files from one to the other.
  Its windows have a soft halo in that color. A slider in the connection's settings makes it a thin border, a smaller or larger glow, or turns it off. Where a window touches the menu bar
  or the edge of the screen, a thin line inside it takes the halo's place.
- **Wakes the other Mac.** Connect to a sleeping Mac, and Driftpanes wakes it over the network and keeps trying for about 45 seconds. See [Limits](#limits).
- **Encrypted.** You type a pairing code once. After that each Mac has a key of its own, which you can take away again. Without one, nobody gets past the handshake.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/launcher-dark.png"><img src="docs/screenshots/launcher.png" width="320" alt="The launcher: a search field above the apps of the other Mac"></picture>

## Install

Both Macs need macOS 14 or later.

1. Download the disk image from the [latest release](https://github.com/mp-consulting/driftpanes/releases/latest) and drag Driftpanes
   to Applications. Or build it: `scripts/bundle.sh` puts both apps in `~/Library/Caches/Driftpane/dist/`.
2. Open Driftpanes on your own Mac and add the other Mac. With an SSH destination, **Install or Update…** puts the agent there,
   opens it and fills in the pairing code. Otherwise download `Driftpanes-Agent-<version>.zip` there, unzip it and open the app.
3. On the other Mac, from the agent's menu bar icon, allow **Screen Recording** and **Accessibility**, then quit and reopen it. Give it
   full Accessibility access: access to selected apps only isn't enough for clicks and typing.
   To drag files, also choose **Allow Desktop, Documents and Downloads…**, so macOS doesn't ask in the middle of a drag.
   If other MP Consulting menu bar apps are running, look under their shared MP icon.
   Turn on **Open at Login** in its **Settings…**, so it's back after a restart, once its user has logged in.
4. Save the connection, with the pairing code from the agent's menu if it isn't filled in, and connect. A code pairs one Mac, then the
   agent shows a new one for the next. Other connections on this Mac with the same code are
   paired along with it.
5. Click a window. If other MP Consulting menu bar apps are running, their shared MP icon also brings up the window list.

## Connections

| Connect by | Use it for | You enter |
|---|---|---|
| Local network | A Mac on the same network, found by itself | Pairing code |
| Address | A fixed address, or a VPN such as Tailscale | IP or host name, port if not 47800 |
| SSH | A Mac you can already reach with `ssh` | `user@host` or an alias from `~/.ssh/config`, agent port if not 47800 |

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/editor-dark.png"><img src="docs/screenshots/editor.png" width="440" alt="Editing an SSH connection"></picture>

**Performance** is per connection, as in Screen Sharing. Standard works on most networks: 30 pictures a second and at most
8 Mbit/s per window. High Performance is smoother and sharper with 60 pictures a second, and needs a fast network. **Options**
below the window list switches while you're connected.

SSH connections run `/usr/bin/ssh`, so your keys, config and known hosts apply. The key must work without typing a
password, and you need to have connected to the host once in Terminal to accept its host key.

## Microphone

Apps can only record from an audio device, so the other Mac needs a virtual one. Driftpanes doesn't install it, and doesn't change the sound settings there.

1. On the other Mac, install [BlackHole](https://existential.audio/blackhole/), or run `brew install blackhole-2ch`. Loopback, Soundflower and VB-Cable
   work too, if the device has kept its name. With several, BlackHole 2ch is used.
2. Choose **Options** → **Microphone** under the window list. The first time, macOS asks whether Driftpanes may use the microphone.
3. In the app on the other Mac, or in System Settings → Sound → Input there, choose BlackHole as the microphone.

It turns off when you disconnect, when the other Mac locks or stops answering, and when you unplug the microphone. Choose another input on this Mac, and it follows.

## Security

- The pairing code is a 100-bit secret used as the TLS pre-shared key. **Anyone who has it can see and control the Mac
  running the agent.** The first connection exchanges it for a 256-bit key for that Mac only, and the code changes. **New** next to the code
  in the agent's settings changes it at once and disconnects whoever is connected; paired Macs can come back.
- **Paired Macs** in the agent's settings lists the Macs with a key. Remove one and it can't connect any more.
- Every connection also has fresh encryption keys, so someone who records it can't read it later, even with the key. Only versions
  before this one connect without them.
- The agent listens on TCP port 47800 on all interfaces; its settings change the port. Don't forward that port to the internet: use SSH or a VPN.
- Video and sound go straight from one Mac to the other over UDP where the network allows it, encrypted with new keys for every
  connection. Everything else, and video when that fails, stays on the main connection. Over SSH, or for an address on the internet,
  both Macs ask a public STUN server (Cloudflare or Google) for their own address to do this. It sees that address, and nothing else.
- Codes, keys and the activity log are stored in `~/Library/Application Support/Driftpane/`, in files only your account can read.
- The microphone is only opened while **Microphone** is on. Its sound is encrypted like everything else and never saved, but any app on the other Mac that may use
  the microphone there can record it from the virtual device.
- Input only reaches windows you have floated, and their pop-ups. Floating the whole screen opens up all of it.
  Showing the menu bar opens up the Apple menu, the icons and what opens from them.

## Limits

- When the remote session isn't on that Mac's physical screen, windows are resized by dragging their edges, so they
  can't grow beyond the remote screen, and sheets are recognized by having no title.
- Waking a Mac works only from the same local network, and once this version has connected to it. "Wake for network access" must be on there,
  in System Settings → Energy, or Battery → Options. Wi-Fi is less reliable than Ethernet, and a MacBook on battery with its lid closed doesn't wake.
- Clicks use the remote Mac's real pointer and focus. macOS has one of each, so someone sitting at it sees them move.
- The remote Mac must be logged in and unlocked, and needs a display, real or virtual. The agent keeps it awake while
  you're connected.
- Only drags of real files can leave a remote window, not pictures from a web page, for example.
- Files copied on the other Mac that are over 200 MB or 2000 files in all can't be pasted here: drag them out instead. For more than 20 MB or 2000 files the other way, use ⌘V:
  Paste in a menu there doesn't know about them yet.
- Files dropped on or pasted into a remote window are stored in `~/Library/Application Support/Driftpane/Dropped` on that Mac, since the
  app may keep using them there. They are removed a week after they were last changed.
  Files copied there wait in `~/Library/Caches/Driftpane/Copied` on this Mac, just as long.
- While a window hangs off the edge of the remote screen, macOS shows a sharing symbol instead of its red, yellow and green
  buttons.
- Both Macs need the same version of Driftpanes. With another one they still connect, so that you can update, but some things may not work.
- Sound needs macOS 14.2 on the other Mac. It is sent as AAC, up to 160 kbit/s. On an uneven network it lags a little more, up to
  1.5 s, instead of breaking up.
- With the microphone on, use headphones: what the other Mac plays through your speakers would go back into the call. It isn't filtered out.
- Password prompts may show up blank, because macOS can keep them out of recordings. Answer them on the other Mac, or through
  Screen Sharing under Options. Screen Sharing has to be turned on there, in System Settings → General → Sharing.
- A double-click only fills the screen when the remote app treats it as one on its title bar. On the title text it may not.
- When an app won't take the size a window manager asks for, its picture is shrunk to fit.
- Notifications are read off the screen of the other Mac, since macOS has no other way. So those that a Focus or its settings keep from popping up
  don't come, nor any while it's locked. Their buttons and replies stay there. The ones shown here stay in this Mac's Notification Center.
- One client at a time. A new one replaces the old one, which is told and doesn't come back by itself.

## Development

```sh
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
```

The tests run the real client against a fake agent, and the real agent on a fake Mac, over real encrypted connections, SSH tunnel included,
and encode and decode video. GitHub runs them on every push. Screen capture and replayed input need permissions no test can grant itself, so check those by hand on two
Macs. [CLAUDE.md](CLAUDE.md) has the layout, the rules and what we learned about macOS.
