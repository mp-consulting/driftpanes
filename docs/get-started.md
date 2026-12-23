[← Driftpanes](../README.md)

# Get started

We'll bring one window from another Mac to yours. You need two Macs with macOS 14 or later on the same network, and a few minutes at each.

**1. Start the agent on the other Mac.** From the [latest release](https://github.com/mp-consulting/driftpanes/releases/latest), download
`Driftpanes-Agent-<version>.zip` there. Unzip it, move the app to Applications and open it. Its icon appears in the menu bar. If other MP Consulting
apps are running, look under the MP icon they share.

**2. Allow it to show and control windows.** In the agent's menu, choose **Allow Screen Recording…** and **Allow Accessibility…**, and turn the agent on
in the System Settings page that opens each time. Then quit the agent and open it again. In its **Settings…** both now say Allowed.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/agent-dark.png"><img src="screenshots/agent.png" width="360" alt="The settings of the agent: the pairing code, the port, and Screen Recording and Accessibility, both allowed"></picture>

**3. Install Driftpanes on your Mac.** Download the disk image from the same release, drag Driftpanes to Applications and open it. The connection list
appears, with the other Mac under "Found on this network".

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/connections-dark.png"><img src="screenshots/connections.png" width="360" alt="The connection list: three saved Macs, each with a color, and one found on this network"></picture>

**4. Connect.** Add the other Mac, type the pairing code from the agent's menu, save, and click **Connect**. You now see that Mac's apps on the left, and
live pictures of their windows on the right.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/windows-dark.png"><img src="screenshots/windows.png" width="640" alt="The window list of a connected Mac: its apps in a sidebar, live pictures of their windows next to it, and the Options menu at the bottom right"></picture>

**5. Click a window.** It opens on your desktop, blurred until its first picture arrives. Move it, type in it, and look at the menu bar: those
are the app's own menus. Its icon is in your Dock, marked with a small screen.

That's all it takes. Next time you only click **Connect**: the code was needed once.

Next: the [how-to guides](how-to.md) for single tasks.
