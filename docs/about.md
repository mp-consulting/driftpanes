[← Driftpanes](../README.md)

# About Driftpanes

This is background reading. For steps, see the [how-to guides](how-to.md), for exact values the [reference](reference.md).

- [Windows instead of a screen](#windows-instead-of-a-screen)
- [One pointer, one keyboard](#one-pointer-one-keyboard)
- [Old pictures say so](#old-pictures-say-so)
- [Notifications and the microphone](#notifications-and-the-microphone)
- [Security](#security)

## Windows instead of a screen

A remote desktop is a second desk inside a window: two Docks, two menu bars, and you switch between two worlds. Driftpanes leaves the arranging to your Mac. A remote window is a real local window, so
Mission Control, your Dock and your window manager treat it like any other. The colored halo and the badge on the Dock icon are there because it otherwise would be hard to tell which Mac you are typing on.

## One pointer, one keyboard

The app still runs on the other Mac, and macOS has a single pointer and a single focused window there. Your clicks and keys use them, so someone sitting at that Mac sees them move.
That's also why the agent takes only one Mac at a time, and why it makes the display black by default: what you do shouldn't be on show to whoever walks past.
A black screen isn't a lock, though. Mouse and keyboard there still work, and Esc brings the picture back.

Text travels as what you typed rather than as key positions, so accents, emoji and input methods arrive intact, even if one Mac is AZERTY and the other QWERTY.

## Old pictures say so

A window that doesn't change looks the same as one whose connection has died. Clicking on an old picture is how things go wrong, so windows are blurred until they are live, say so when the other Mac stops answering,
and tell you when a click didn't get through.

## Notifications and the microphone

macOS offers no way to read another app's notifications, or to record from a microphone on another Mac. Driftpanes reads notifications off the other Mac's screen, and plays your voice into a virtual audio device there.
Both work with what the system allows, and explain the extra step each of them needs.

## Security

The agent gives control of a whole Mac, so the first question is who gets in.

The pairing code is a 100-bit secret, and **anyone who has it can see and control the Mac running the agent.** So it works only once. The first connection exchanges it for a 256-bit key for that Mac alone, and the agent
shows a new code. You can take one Mac's key away without touching the others. Without a code or a key, nobody gets past the TLS handshake. Each connection also has fresh encryption keys, so a recording of it can't be
read later, not even with the key.

When several people are logged in on one Mac, each has an agent of their own and lets your Mac in separately. Your Mac connects to each of them directly, so no agent sees what is meant for another, and the key to one account
opens no other. They do share the app, and an administrator there can replace it.

Once you're in, input reaches only the windows you have opened, and what pops up from them. Opening the whole screen gives up that limit, and showing the menu bar opens up its icons and the Apple menu.

Video and sound go straight from Mac to Mac over UDP where the network allows it, encrypted with keys of their own, because waiting for lost packets would make them stutter. Over SSH or for an address on the internet, both
Macs ask a public STUN server, from Cloudflare or Google, for their own address to do this. It sees that address and nothing else. The agent listens on all network interfaces, which is fine at home and a bad idea
on the open internet: SSH or a VPN adds a door in front.

The password you enter to unlock a Mac is typed there and not kept by either app. The activity log has no codes, typed text, or names of windows and files. Your microphone is never recorded, but apps on the
other Mac that may use a microphone there can record it from the virtual device while it's on.
