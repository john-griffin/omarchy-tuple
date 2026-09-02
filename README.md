# Tuple for Omarchy

An [Omarchy](https://omarchy.org) shell bar widget for [Tuple](https://tuple.app)'s Linux client.

![In-call view](docs/in-call.png)

## Features

- **Contacts panel** — favorites and contacts with live presence, search (`/`), click a contact (or its Call button) to ring them, or use the screen button to call & share in one step
- **Your personal room** — enter your room and copy its link in one click, plus a copy button once the link is known
- **Rooms** — pin team rooms as join rows via the `rooms` setting (see below)
- **Join from clipboard** — a join row appears automatically when a `tuple.app/c/…` link is on your clipboard
- **Busy on another device** — if you start a call while another Tuple session of yours (e.g. a Mac) is already on one, the daemon silently drops the request; the widget detects this, cancels the phantom join it leaves behind, and shows a "You're already in a call on another device" banner (the CLI has no way to hang up the other machine)
- **In-call controls** — mute/unmute, share/unshare screen, copy the call link, leave
- **Incoming call ring** — plays Tuple's ringtone (looped, stops on answer/decline/timeout) and fires a critical notification; the bar icon blinks urgent
- **Call sounds** — Tuple's connected/disconnected tones on call start/end, join/leave chimes for peers, and best-effort playback of teammates' sound reactions (airhorn & friends) from the daemon log
- **Sound check** — a speaker-test button in the panel header (also `omarchy-shell <id> soundcheck`)
- **Presence-aware bar icon** — dimmed when the daemon is off, accent while in a call
- Full keyboard navigation: arrows/hjkl + Enter, `Esc` closes, `r` refresh, `n` new call, `e` end, `m` mute, `s` share

## Requirements

- Omarchy 4+ (the Quickshell-based shell)
- The [Tuple Linux CLI](https://tuple.app/linux) (v2026_08_31.0 or later for screen sharing on xdg-desktop-portal 1.22+), logged in
- `wl-clipboard` (ships with Omarchy) for the copy/join-link features

## Install

```bash
omarchy plugin add https://github.com/john-griffin/omarchy-tuple --enable
```

Or manually: clone into `~/.config/omarchy/plugins/john.tuple/`, then
`omarchy plugin enable john.tuple right`.

Bind a key if you like: `omarchy-shell john.tuple toggle`.

## Settings

Set inline on the widget's entry in `~/.config/omarchy/shell.json` (or via the bar's widget settings UI):

| Key | Default | Meaning |
|-----|---------|---------|
| `refreshIntervalSec` | `15` | Contact list refresh interval |
| `ringtonePath` | `""` (bundled Tuple ringtone) | Sound looped on incoming calls |
| `eventSounds` | `On` | Connected/disconnected tones, join/leave chimes, reaction sounds |
| `ringTimeoutSec` | `45` | Stop ringing after this many seconds |
| `notifyOnIncoming` | `On` | Desktop notification on incoming calls |
| `rooms` | `[]` | Pinned rooms, e.g. `[{"name": "Lounge", "url": "https://tuple.app/c/xxxx"}]` |
| `iconPath` | `""` | Optional template PNG (shape in the alpha channel) used as the bar/panel icon, recolored to the theme. Empty uses the bundled Tuple mark. |

## Testing without bothering teammates

Tuple has no echo bot, but it allows **same-user multi-client calls**: join
your own personal room from two of your devices (e.g. `tuple join <your room
url>` here while your other machine is already in it). Only one session is
*active* at a time, though — the other client parks itself behind a
"you're already using Tuple on your other machine" screen and renders no
media — so this is useful for exercising the call lifecycle (join/leave,
participants, controls), not for hearing audio or viewing shares. Media
testing needs a real second participant. Note that old personal-room links
stay valid alongside regenerated ones; any of them reaches the same room.

## How it works (and caveats)

- Contact presence comes from polling `tuple ls`. The poll checks the daemon is already running first, so `tuple off` is respected — the widget never restarts the daemon behind your back.
- Incoming calls are detected by tailing the Tuple daemon log (`$XDG_DATA_HOME/tuple/0/log.txt`). Answering happens in Tuple's own popup — this widget only rings and notifies.
- The Tuple CLI's `tuple call` takes no target argument; it rings online **favorites**. To call one specific contact the widget performs a short *favorite dance*: it temporarily makes the clicked contact your only online favorite, calls, then restores your favorites a couple of seconds later (crash-safe — a restore file is replayed on shell restart if anything dies mid-dance). Favorites are private to your account, so nobody else sees the shuffle.
- Audio devices follow your system default sink/source; there is no per-app picker in Tuple's Linux client yet.

## License

MIT. The Tuple name, logo, and sounds (`assets/`) belong to Tuple, LLC —
used here to identify and integrate with their service; not covered by the
MIT license.
