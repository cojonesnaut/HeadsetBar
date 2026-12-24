# HeadsetBar

A small native macOS menu bar app for the **Corsair HS80 RGB USB** headset: lighting, microphone, sidetone and a system-wide EQ, without iCUE.

Uses about 50 MB of memory and well under 1% CPU. The installed app, audio driver and helper take under 5 MB on disk.

> Unofficial project, not affiliated with or endorsed by Corsair. "Corsair", "HS80" and "iCUE" are trademarks of their owners.

<p align="center">
  <img src="docs/screenshots/lighting.png" width="260" alt="Lighting tab">
  <img src="docs/screenshots/mic.png" width="260" alt="Mic tab">
  <img src="docs/screenshots/eq.png" width="260" alt="EQ tab">
</p>

## Features

**Lighting**
- Effects: Solid, Breathe, Rainbow, Color Shift, Color Pulse, Gradient, Watercolor, Audio Reactive
- Brightness and speed, custom colors and palettes
- Mute Light: logo turns a chosen color while the mic is muted
- Lights off while the Mac is idle (display asleep, Mac asleep, screen locked)

**Mic**
- Mute (follows the headset's mute button) and mic level
- Mute shortcut: right ⌘M toggles mute from any app (left ⌘M still minimizes; needs Accessibility access)
- A mic icon pops up in the middle of the screen when the shortcut or the headset's button mutes or unmutes
- Mute reminder: a flash on the logo, a soft sound, or both, at a chosen interval
- Sidetone on/off and level (silenced automatically while the mic is muted)
- Menu bar icon turns into a red crossed-out mic while muted

**EQ**
- 10-band EQ (32 Hz – 16 kHz, ±12 dB) with built-in presets and your own saved presets
- Runs through a small audio driver, so it never asks for permission to record system audio

**General**
- Liquid Glass popover on macOS 26
- Open at Login

## Requirements

- macOS 26 or later on Apple silicon
- Corsair HS80 RGB USB headset
- Quit iCUE while using HeadsetBar; both try to control the headset

## Install

1. Download `HeadsetBar-1.0.7.dmg` from [Releases](../../releases), open it and drag **HeadsetBar.app** onto **Applications**.

   <img src="docs/screenshots/dmg.png" width="480" alt="HeadsetBar DMG window with an arrow from the app to Applications">

2. The app is not notarized, so macOS blocks it on first launch. Remove the download quarantine in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/HeadsetBar.app
   ```

   Or allow it under **System Settings → Privacy & Security** after the first launch attempt.
3. For the EQ, open the **EQ** tab and click **Install Driver…** (asks for your administrator password). Select **HS80 EQ (HeadsetBar)** as the output, or let HeadsetBar switch to it. While the EQ is on, picking the HS80 itself as the output switches back to the EQ output; picking any other output (speakers, AirPods…) is left alone.

To remove the driver, use **Uninstall Audio Driver…** in the EQ tab's preset menu.

**Updating:** after replacing the app, HeadsetBar notices that the installed audio driver is from the previous version and asks for your administrator password to update it. If you cancel, use **Update Driver…** in the EQ tab later.

Saved presets can be renamed, edited and deleted in **Manage Presets…**:

<p align="center">
  <img src="docs/screenshots/presets.png" width="560" alt="Manage Presets window">
</p>

## Build from source

```bash
./build-app.sh
```

This builds `build/HeadsetBar.app` (with the driver and helper inside) and the `build/hs80ctl` test tool. Requires Xcode 26 command line tools.

To package it as `build/HeadsetBar-<version>.dmg` with the drag-to-Applications window, run `./dmg/make-dmg.sh` afterwards (lets Terminal control Finder to lay out the window).

`hs80ctl` controls the headset from the terminal: `status`, `color R G B`, `rainbow SECONDS`, `release`, `sidetone on|off|0-100`, `mic 0-100|mute|unmute`, `watch SECONDS`.

## How it works

- **Lighting** talks to the headset over HID (vendor usage page `0xFFC5`). `C8 01` takes software control, `CB n (led, level)…` sets the red (`0x1C`), green (`0x16`) and blue (`0x17`) channels at levels 0–`0x54`.
- **Mute button** arrives as input report `0x64` (byte 1, bit `0x02` while held). The headset doesn't mute itself; the app toggles the mic's mute.
- **Mic and sidetone** use the headset's standard USB audio controls through CoreAudio. Sidetone is turned on and off with the play-through level; several quick level changes in a row are audible as a buzz. The play-through mute control is the HS80's sidetone switch with its meaning reversed (1 = sidetone on). macOS writes its own saved value back when the audio system restarts (for example after installing the driver), so HeadsetBar sets the switch again then. If sidetone ever goes silent, turning Sidetone off and on in the Mic tab resets it.
- **EQ**: an AudioServerPlugIn driver exposes the "HS80 EQ (HeadsetBar)" output and writes audio into shared memory. A small helper (a LaunchDaemon running as your user) reads it, applies the EQ and plays it on the headset. The helper only ever plays to the real headset, and the driver drops anything the helper sends to it, so audio can't loop back into itself. Only the driver can get that audio: the helper hands its buffer only to Apple's Core Audio process, and the app gets just a loudness level for Audio Reactive lighting. Clock drift between the Mac and the headset is corrected by resampling very slightly (at most 0.2 %), never by dropping or repeating samples.

`tools/hidlog` holds the small logger that was used to observe iCUE's HID traffic.

## License

[GPL-3.0](LICENSE). The popover's look is adapted from MIT-licensed projects, see [third-party notices](THIRD_PARTY_NOTICES.md).
