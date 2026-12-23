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

## Install

1. Download both apps from the [latest release](https://github.com/mp-consulting/driftpanes/releases/latest): the disk image for your Mac, and `Driftpanes-Agent-<version>.zip` for the other one.
2. Follow [Get started](docs/get-started.md). It takes a few minutes at each Mac, with macOS 14 or later.

> **The pairing code gives full control of the other Mac.** Read [how access works](docs/about.md#security) before you use Driftpanes outside your own network.

## Documentation

| | |
|---|---|
| **[Get started](docs/get-started.md)** | New here? Bring your first window over. |
| **[How-to guides](docs/how-to.md)** | Steps for one task, such as connecting over SSH or using your microphone. |
| **[Reference](docs/reference.md)** | Requirements, options, shortcuts, limits and files. |
| **[About Driftpanes](docs/about.md)** | How it works, why it works that way, and what that means for security. |

## Contributing

```sh
swift build --scratch-path ~/Library/Caches/Driftpane/build
swift test  --scratch-path ~/Library/Caches/Driftpane/build
scripts/bundle.sh   # both apps, in ~/Library/Caches/Driftpane/dist
```

The tests run each app against a stand-in for the other over real encrypted connections, and GitHub runs them on every push. They can't capture a screen or replay input, so check that by hand
on two Macs. [CLAUDE.md](CLAUDE.md) has the layout, the rules and what we learned about macOS.
