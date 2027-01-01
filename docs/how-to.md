[← Driftpanes](../README.md)

# How-to guides

New here? [Get started](get-started.md) first. For every option and limit, see the [reference](reference.md).

- [How to connect over SSH](#how-to-connect-over-ssh)
- [How to connect from outside your network](#how-to-connect-from-outside-your-network)
- [How to open an app that has no window yet](#how-to-open-an-app-that-has-no-window-yet)
- [How to quit an app on the other Mac](#how-to-quit-an-app-on-the-other-mac)
- [How to switch windows from the keyboard](#how-to-switch-windows-from-the-keyboard)
- [How to save a set of windows](#how-to-save-a-set-of-windows)
- [How to move files between the Macs](#how-to-move-files-between-the-macs)
- [How to use your microphone in an app there](#how-to-use-your-microphone-in-an-app-there)
- [How to get the other Mac's notifications](#how-to-get-the-other-macs-notifications)
- [How to reach the other Mac's menu bar and Dock](#how-to-reach-the-other-macs-menu-bar-and-dock)
- [How to use the whole screen](#how-to-use-the-whole-screen)
- [How to unlock the other Mac](#how-to-unlock-the-other-mac)
- [How to log in on a Mac where nobody is logged in](#how-to-log-in-on-a-mac-where-nobody-is-logged-in)
- [How to use the windows of several people on one Mac](#how-to-use-the-windows-of-several-people-on-one-mac)
- [How to wake the other Mac](#how-to-wake-the-other-mac)
- [How to update](#how-to-update)
- [How to take away a Mac's access](#how-to-take-away-a-macs-access)
- [How to find out what happened](#how-to-find-out-what-happened)

## How to connect over SSH

Use this for a Mac you already reach with `ssh`. Remote Login has to be on there.

1. In Terminal, connect to it once with `ssh`, to accept its host key. The key you use must work without typing a password.
2. In Driftpanes, add a connection and set **Connect by** to SSH. Enter `user@host`, or an alias from `~/.ssh/config`.
3. If the agent isn't on that Mac yet, click **Install or Update…**. It is copied there and opened, and the pairing code is filled in.
4. Allow Screen Recording and Accessibility on that Mac, as in [step 2 of Get started](get-started.md), then connect.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/editor-dark.png"><img src="screenshots/editor.png" width="440" alt="Editing an SSH connection"></picture>

## How to connect from outside your network

Use SSH, or a VPN such as Tailscale with **Connect by** set to the address. Don't forward the agent's port to the internet.

## How to open an app that has no window yet

Click Driftpanes' Dock icon, or choose **Options** → **Open App…**. Pick an app: it opens on the other Mac, with its window here. A big app can take a while; a sign says that it's opening until its window is there. If an app isn't listed, search for
it, or choose to show all apps in the menu next to the search field.

When something you click opens another app there, such as a link that opens in Safari, that app's window opens here by itself.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/launcher-dark.png"><img src="screenshots/launcher.png" width="320" alt="The launcher: a search field above the apps of the other Mac"></picture>

## How to quit an app on the other Mac

Right-click the app in the window list, or one of its windows, and choose **Quit**. It may ask to save first, on the other Mac, so show its window here before. The same menu opens a new window, or stops showing the app's windows on this Mac.

## How to switch windows from the keyboard

- To go to any window of any connected Mac, press ⌃⌥Tab. Press it again or use the arrow keys, then Return. Type to search. Apps without a window and saved window sets
  come up too.
- To see all windows of the remote app you're in, press ⌃⌥↓.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/switcher-dark.png"><img src="screenshots/switcher.png" width="480" alt="The switcher: a search field above the windows of the connected Macs, last used first"></picture>

## How to save a set of windows

1. Open the windows you want, from one or more Macs, and arrange them.
2. In the Driftpanes menu, choose **Window Sets** → **Save Current Windows…** and name the set.

To bring it back, pick it from the same menu, from the menu of the Dock icon, or, while a Mac is connected, by searching for its name with ⌃⌥Tab. Driftpanes connects to the Macs it needs and opens apps that have no window.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/switcher-search-dark.png"><img src="screenshots/switcher-search.png" width="480" alt="Searching for re in the switcher finds the window set Release day, two apps and a screen"></picture>

## How to move files between the Macs

- To copy or move by hand, drag files onto a remote window, or out of one.
- To use the clipboard, copy in the Finder on one Mac and press ⌘V on the other.

If macOS on the other Mac asks for permission in the middle of a drag, choose **Allow Desktop, Documents and Downloads…** in the agent's menu.

## How to use your microphone in an app there

1. On the other Mac, install [BlackHole](https://existential.audio/blackhole/), or run `brew install blackhole-2ch`.
2. Choose **Options** → **Microphone** under the window list. The first time, macOS asks whether Driftpanes may use the microphone.
3. In the app on the other Mac, choose BlackHole as the microphone.
4. Put on headphones. Otherwise the other people hear themselves through your speakers.

If you connect again, turn it on again: it's off for every new connection.

## How to get the other Mac's notifications

1. Turn on **Notifications** under **Options**, or in the connection's settings.
2. On the other Mac, open System Settings → Notifications and allow notifications when mirroring or sharing the display. Otherwise macOS holds them back.

Click a notification to go to its app.

## How to reach the other Mac's menu bar and Dock

Turn on **Menu Bar** or **Dock** under **Options**. Then rest the pointer at the top edge of your screen, or at the edge where your Dock is, and the other Mac's slides out. Its menu bar appears at the right end, below your own icons.
Right-click an app in that Dock for its windows, a new window, or to quit it there.

## How to use the whole screen

- To get it as a window, pick the screen in the window list.
- If that Mac's display is wider than yours, use **Zoom** in the window's title bar to show a part of it, or to give the display the shape of yours
  until you close the window.
  While someone is using that Mac's own keyboard or mouse, its display keeps its size. It takes the shape of yours when you next move the pointer
  over a window of that Mac, once they have been away for a minute.
- To use macOS's Screen Sharing instead, press ⇧⌘S. It must be turned on there, in System Settings → General → Sharing.

## How to unlock the other Mac

Click **Unlock…** on one of its windows and enter the password. To unlock another account, choose the user first. The menu has everyone who can log in there; if fast user switching is off on that Mac, or it has only one account, there is a text field instead. If that doesn't work:

- **Show Lock Screen** opens that Mac's screen in a window, where you click and type yourself. The window closes once the Mac is unlocked.
- **Open … Windows** appears when you choose someone else who has Driftpanes Agent open there. It opens that person's windows and leaves the screen locked.

## How to log in on a Mac where nobody is logged in

Driftpanes Agent opens with its user's session, so after a restart nothing answers until someone has logged in there. Driftpanes then says that it couldn't connect. Over SSH it asks that Mac and tells you whether nobody is logged in.

1. Click **Open Screen Sharing** in that message. Screen Sharing must be turned on there, in System Settings → General → Sharing. For a Mac on the local network, the button is there once Driftpanes has connected to it before: it goes to the address where the agent last answered. Otherwise open Screen Sharing from the Finder, with Go → Network.
2. Log in there. The agent opens by itself, unless that was turned off in its settings.
3. Connect again.

To skip this, let that Mac log in by itself: System Settings → Users & Groups → **Automatically log in as**. macOS offers that only with FileVault off. Then unlock it from Driftpanes as usual.

## How to use the windows of several people on one Mac

With fast user switching, several people can be logged in on the other Mac at once. You can use the windows of all of them, whoever is on its screen.

1. On the other Mac, open Driftpanes Agent once in each person's session. From then on it opens when they log in; the agent's settings turn that off.
2. Connect as usual, then pick the person from the menu with the user's name, below the window list.
3. The first time, enter the pairing code from the agent's menu in that person's session.

Someone marked **Connected** has windows open here already, and **…** after a name means that the code is still needed. If someone is marked **Agent Not Open**, they aren't logged in, or the agent isn't running there. In the connection list, the others are below the Mac they belong to.

## How to wake the other Mac

Connect to it as usual. For this to work:

- "Wake for network access" is on there, in System Settings → Energy, or Battery → Options.
- You are on the same local network, and have connected to it before.

## How to update

Choose **Check for Updates…** in the Driftpanes menu. If the agent on the other Mac is older, **Update Agent** replaces it over SSH. Without SSH, install
the new agent there by hand.

If several people on that Mac open the agent from the same Applications folder, updating it once is enough: the others' agents start again by themselves. Only the user who installed it can update it over SSH.

## How to take away a Mac's access

In the agent's **Settings…**, remove the Mac under **Paired Macs**. If someone may have seen the pairing code, click **New** next to it.

## How to connect again when macOS keeps Driftpanes from the local network

Driftpanes says so when that is why it can't connect, mostly right after an update.

1. Click **Open Settings**, or open System Settings → Privacy & Security → Local Network.
2. Turn Driftpanes on. If it's on already, turn it off and on again.

Driftpanes connects by itself while it's still trying. If it happens after every update, and someone else is logged in on your Mac too, turn Driftpanes on in their Local Network list as well.

## How to find out what happened

Choose **Activity…** in the Driftpanes menu, or in the agent's. Search it, filter it by kind, time or Mac, or drag across the chart to pick a time.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/activity-dark.png"><img src="screenshots/activity.png" width="640" alt="The activity window: kinds of events on the left, a chart by time and the list of events on the right"></picture>
