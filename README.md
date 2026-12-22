<p align="center">
  <img src="docs/icon-client.png" width="128" alt="Driftpane icon">
</p>

<h1 align="center">Driftpane</h1>

<p align="center">Windows from another Mac, floating among your own.<br>
One window per app window, instead of a whole remote desktop in a box.</p>

---

Screen Sharing shows the other Mac's entire screen in one window. Driftpane shows only the windows you pick, each as
its own window on your desktop, with its menus in your menu bar.

> **Status: early.** Window capture between two Macs hasn't been tested end to end yet. See [Development](#development)
> for what the tests cover.

<table>
  <tr>
    <td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/connections-dark.png"><img src="docs/screenshots/connections.png" width="400" alt="The connection list: Studio Mac on the local network, Build Server over SSH, Lab Mac mini by address, and one Mac found on the network"></picture></td>
    <td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/windows-dark.png"><img src="docs/screenshots/windows.png" width="400" alt="The window list of a connected Mac, grouped by app with icons and live pictures, with two windows ticked to float"></picture></td>
  </tr>
</table>

## Features

- **One local window per remote window.** Move, resize, minimize and layer it like any other. There is no extra title
  bar: you drag the window by its own, and it isn't confined to the remote screen.
- **Pick by sight.** The window list shows each app's icon and a live picture of every window.
- **Menus, dropdowns, sheets and alerts** open attached to their window. New windows of an app that is already floating
  float too.
- **Remote menus in your menu bar.** The focused app's menus are rebuilt as native menus.
- **Your keyboard layout.** Text arrives as you typed it, accents, emoji and input methods included, and ⌘A is ⌘A even
  when one Mac is AZERTY and the other QWERTY.
- **Clipboard** for text, rich text, links, images and PDFs. Yours is sent only when you move into a remote window.
  Items that password managers mark as private are never sent.
- **Connection list** with Macs on the local network, by address, or over SSH.
- **Encrypted.** A pairing code secures every connection. Without it, nobody gets past the handshake.

## Install

Both Macs need macOS 14 or later.

1. Run `scripts/bundle.sh`. The apps land in `~/Library/Caches/Driftpane/dist/`.
2. Copy `Driftpane Agent.zip` to the Mac you want to see windows from, unzip it and open the app.
3. From its menu bar icon, allow **Screen Recording** and **Accessibility**, then quit and reopen it. Give it
   full Accessibility access: access to selected apps only isn't enough for clicks and typing.
4. Open `Driftpane.app` on your own Mac, add the other Mac with the pairing code from the agent's menu, and connect.
5. Tick a window.

## Connections

| Connect by | Use it for | You enter |
|---|---|---|
| Local network | A Mac on the same network, found by itself | Pairing code |
| Address | A fixed address, or a VPN such as Tailscale | IP or host name, port if not 47800 |
| SSH | A Mac you can already reach with `ssh` | `user@host` or an alias from `~/.ssh/config`, agent port if not 47800 |

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/editor-dark.png"><img src="docs/screenshots/editor.png" width="440" alt="Editing an SSH connection"></picture>

SSH connections run `/usr/bin/ssh`, so your keys, config and known hosts apply. The key must work without typing a
password, and you need to have connected to the host once in Terminal to accept its host key.

## Security

- The pairing code is a 100-bit secret used as the TLS pre-shared key. **Anyone who has it can see and control the Mac
  running the agent.** "New Pairing Code" in the agent's menu revokes it and disconnects whoever is using it.
- The agent listens on TCP port 47800 on all interfaces; its menu changes the port. Don't forward that port to the internet: use SSH or a VPN.
- Codes are stored in `~/Library/Application Support/Driftpane/`, in files only your account can read.
- Input only reaches windows you have floated, and their pop-ups.

## Limits

- Clicks use the remote Mac's real pointer and focus. macOS has one of each, so someone sitting at it sees them move.
- The remote Mac must be logged in and unlocked, and needs a display, real or virtual. The agent keeps it awake while
  you're connected.
- Files can't be copied through the clipboard.
- There is no sound.
- One client at a time. A new one replaces the old one.

## Development

```sh
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
```

The tests run the real client against a fake agent over real encrypted connections, SSH tunnel included, and encode and
decode video. Screen capture and replayed input need permissions no test can grant itself, so check those by hand on two
Macs. [CLAUDE.md](CLAUDE.md) has the layout, the rules and what we learned about macOS.
