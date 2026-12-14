# Hercules DJ Control MP3 (Mk1) — Native macOS CoreMIDI Driver

[![CI](https://github.com/M0NST3RKILL/hercules-dj-control-mp3-mk1-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/M0NST3RKILL/hercules-dj-control-mp3-mk1-macos/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![macOS 12+](https://img.shields.io/badge/macOS-12%2B%20(arm64%20%2F%20x86__64)-black.svg)](#requirements)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-buy%20me%20a%20coffee-ff5e5b?logo=ko-fi&logoColor=white)](https://ko-fi.com/kukukhgun)

A lightweight, native Universal (`arm64` + `x86_64`) macOS **CoreMIDI Driver Plug-In** (`HerculesDJControlMP3.plugin`) for the original 2005 **Hercules DJ Control MP3 (Mk1)** (`USB VID 0x06F8`, `PID 0xD001` / `0xD000`).

It replaces Hercules's discontinued legacy macOS driver with a clean, user-space CoreMIDI `CFPlugIn` loaded directly by macOS `MIDIServer` — **no kernel extension, no background helper app, and no terminal window to keep open**.

---

## Features

- **Native CoreMIDI Hardware Device**: Appears in Audio MIDI Setup and all macOS DJ/DAW apps as a real hardware MIDI controller (`Hercules` / `DJ Control MP3`, endpoint `DJ Control MP3 Port 1`, `USBVendorProduct` `0x06F8D001`) that automatically transitions **online** when plugged in and **offline** when unplugged.
- **Full 16-LED Support**: Drives all 16 physical LEDs via coalesced, rate-limited USB HID output reports (`>= 8 ms` pacing for USB 1.1 reliability), plus 350 ms software blink support (`CC 0x00` / `0x05`) and a brief plug-in confirmation flash.
- **Ready-to-Use VirtualDJ Integration**: Includes a Device Definition (`force-Hercules DJ Control MP3.xml`) and Default Mapper (`Hercules DJ Control MP3 - Default.xml`) with all controls, per-deck 3-layer modes (FX / Hot Cue / Loop), and full 16-LED feedback.
- **djay Pro Built-In Mapping Compatibility**: Exposes the exact `USBVendorProduct` (`116969473`), CoreMIDI display name (`DJ Control MP3 Port 1`), and Monitor/PFL latch behavior expected by djay Pro's built-in `Hercules DJ Control MP3` profile.
- **Vintage Potentiometer Jitter Filter**: 8-to-7-bit scaling with 1-LSB hysteresis so aging EQ knobs and volume/crossfader sliders stay rock-steady when untouched, plus a center deadzone on the mini-joystick.
- **Control Panel (menu-bar app)**: A small companion app, **Hercules DJ Control Panel**, lets you choose what the mini-joystick and the two LOAD buttons do — **Off** (pass everything to the DJ software), **Mouse** (joystick moves the pointer, **LOAD A = left click, LOAD B = right click**), or **Library** (joystick browses the song library with the arrow keys). Mouse behaviour is never forced on you: leave it on **Off** and the driver behaves exactly as before.
- **Universal Binary**: Supports both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs on macOS 12 Monterey and newer.

---

## Compatibility

| Software | Status | Notes |
| --- | --- | --- |
| **VirtualDJ** | ✅ Verified | Tested on macOS 15 Sequoia (Apple Silicon). Auto-detected via included XMLs with all controls & 16 LEDs. |
| **djay Pro** | ✅ Verified | Works with djay Pro's built-in `Hercules DJ Control MP3` mapping (exact CoreMIDI `USBVendorProduct` and endpoint naming, Monitor/PFL latch). |
| **Mixxx / Logic / Ableton / Other DAWs** | 🧪 Standard CoreMIDI | Exposes standard Channel 1 MIDI CCs (see [docs/PROTOCOL.md](docs/PROTOCOL.md)). |

---

## Requirements

- **Hardware**: Original Hercules DJ Control MP3 (Mk1) — USB `0x06F8:0xD001` (or alt `0x06F8:0xD000`)
- **OS**: macOS 12.0 (Monterey) or newer (Apple Silicon & Intel)
- **Building from source only**: Xcode Command Line Tools (`xcode-select --install`)

---

## Installation

### Option 1: Download a Prebuilt Release (No Xcode Needed)

1. Download the latest `hercules-dj-control-mp3-mk1-macos-v*.zip` from the [**Releases**](https://github.com/M0NST3RKILL/hercules-dj-control-mp3-mk1-macos/releases) page and unzip it.
2. Open Terminal in the unzipped folder and run:

```bash
./install.sh
```

> **Note on macOS Gatekeeper:** Prebuilt releases are ad-hoc signed (not notarized with a paid Apple Developer ID). The included `install.sh` script automatically clears the `com.apple.quarantine` download attribute so macOS `MIDIServer` loads the plugin cleanly.

### Option 2: Build & Install from Source

```bash
git clone https://github.com/M0NST3RKILL/hercules-dj-control-mp3-mk1-macos.git
cd hercules-dj-control-mp3-mk1-macos
./install.sh
```

If you haven't launched VirtualDJ on this Mac yet (so `~/Library/Application Support/VirtualDJ` doesn't exist yet), pass `--with-vdj` to pre-install the VirtualDJ mappings:

```bash
./install.sh --with-vdj
```

### Installed File Locations

- **CoreMIDI Driver**: `~/Library/Audio/MIDI Drivers/HerculesDJControlMP3.plugin`
- **VirtualDJ Device Definition**: `~/Library/Application Support/VirtualDJ/Devices/force-Hercules DJ Control MP3.xml`
- **VirtualDJ Default Mapper**: `~/Library/Application Support/VirtualDJ/Mappers/Hercules DJ Control MP3 - Default.xml`
- **djay Pro Native MIDI Mapping**: `~/Music/djay/MIDI Mappings/Hercules DJ Control MP3.djayMidiMapping`
- **Control Panel app**: `~/Applications/Hercules DJ Control Panel.app`

---

## Usage

### VirtualDJ
1. Plug in your Hercules DJ Control MP3 (Mk1) via USB (all 16 LEDs will flash briefly to confirm connection).
2. Open **VirtualDJ** — it automatically detects **Hercules DJ Control MP3 (Mk1)**.
3. **Mode Select** cycles each deck independently between **FX** (FX 1–3), **Cue** (Hot Cues 1–3), and **Loop** (Loop Half / Toggle / Double) with synchronized FX / Cue / Loop LEDs.
4. **Play, Cue, Sync, Master Tempo (Key Lock), and Monitor (PFL)** all have two-way LED feedback.

### djay Pro
1. Plug in your controller and launch **djay Pro**.
2. Open **Settings → MIDI Devices → Hercules DJ Control MP3** and select the installed **Hercules DJ Control MP3** mapping (installed automatically into `~/Music/djay/MIDI Mappings/` by `./install.sh`).
3. **Mode Select** natively switches each deck independently between **FX** (FX 1–3), **Cue** (Hot Cues 1–3), and **Loop** (Loop Half / On-Off / Double), updating both djay Pro's pad mode panel and the controller's FX / Cue / Loop LEDs — no Control Panel switch required.
4. **Auto Beat LEDs** pulse per deck with the audio peaks (`turntable1.monoMeter` / `turntable2.monoMeter`) via the driver's adaptive peak detector, while pressing **Auto Beat** still triggers BPM Sync.

> **Tip:** Make sure no other HID utility (such as Mixxx's direct HID mode or custom Python HID scripts) is holding the controller at the same time.

---

## Control Panel (Mouse / Library mode)

Open **Hercules DJ Control Panel** from `~/Applications` (it lives in the menu bar, so you can also switch modes from the menu-bar icon without opening the window).

| Mode | Mini-joystick | LOAD A (Deck 1) | LOAD B (Deck 2) |
| --- | --- | --- | --- |
| **Off** *(default)* | Sent to your DJ software as usual | Sent to your DJ software | Sent to your DJ software |
| **Mouse** | Moves the mouse pointer (speed adjustable) | **Left click** (hold to drag, double-click works) | **Right click** |
| **Library** | Up / Down / Left / Right arrow keys with auto-repeat — scroll the song library | Sent to your DJ software (loads the selected track into deck A) | Sent to your DJ software (deck B) |

Notes:

- **Hardware USB Mouse Suppression** — the Hercules DJ Control MP3 (Mk1) also exposes a built-in hardware USB mouse interface on the same mini-joystick and LOAD A/B buttons. With **Accessibility** allowed for **Hercules DJ Control Panel** (under **System Settings → Privacy & Security → Accessibility**), the panel automatically filters out the controller's hardware USB mouse moves and clicks in **Off**, **Library**, and software **Mouse** modes while leaving your Mac's trackpad/mouse untouched. (Because releases are ad-hoc signed, if you already allowed an older build, remove it from Accessibility and re-add the updated app.)
- **Accessibility permission** — **Mouse** mode works out of the box using the controller's built-in hardware USB mouse; granting Accessibility permission under **System Settings → Privacy & Security → Accessibility** switches Mouse mode to smooth software pointer control (enabling **Pointer speed** and **Invert joystick up / down**) and is required for **Library** mode arrow keys. Because releases are ad-hoc signed, macOS may ask you to allow the panel again after you update it (remove the old entry, then re-add it).
- **Library mode** sends arrow keys to whichever app is in front, so click the song library in djay Pro / VirtualDJ once so it has keyboard focus. Use **Invert joystick up / down** if your stick feels backwards.
- While the panel is running in Mouse or Library mode, the driver withholds the joystick (and, in Mouse mode, the LOAD buttons) from the DJ software, so you never get a double action. If you quit the panel (or it crashes) the driver switches back to **Off** automatically within ~3 seconds.
- The panel can also start automatically at login (tick **Start Control Panel at login**, macOS 13+) and remembers your mode and speeds.
- A **Live monitor** in the window shows the joystick position and LOAD buttons, which is handy to check your controller is alive.

Details of how the driver and the panel talk to each other are in [docs/PROTOCOL.md](docs/PROTOCOL.md#control-panel-protocol).

---

## Diagnostics & Troubleshooting

After building from source (or inside the release `tools/` folder), these CLI utilities are available (`./build/monitor_midi` prints every message the controller sends — handy to see which button sends which CC):

```bash
# 1. Inspect CoreMIDI devices, USBVendorProduct, DisplayName, and Online/Offline state
./build/inspect_midi        # (or ./tools/inspect_midi in release zip)

# 2. Cycle all 16 physical LEDs + Play blink test through CoreMIDI
./build/test_leds           # (or ./tools/test_leds in release zip)

# 3. Stream live driver logs from MIDIServer
log stream --info --predicate 'subsystem == "io.github.m0nst3rkill.hercules-djcontrol-mp3"'
```

### Common Issues

- **Device doesn't appear in Audio MIDI Setup**: Restart `MIDIServer` with `killall MIDIServer`, then open **Audio MIDI Setup → Window → Show MIDI Studio**.
- **Plugin doesn't load from a downloaded zip**: Strip quarantine manually and restart CoreMIDI:
  ```bash
  xattr -dr com.apple.quarantine "$HOME/Library/Audio/MIDI Drivers/HerculesDJControlMP3.plugin"
  killall MIDIServer
  ```
- **VirtualDJ shows `SIMPLE_MIDI_0_0` instead of `Hercules DJ Control MP3 (Mk1)`**: Ensure the VirtualDJ XMLs are installed by running `./install.sh --with-vdj` (or `make install-vdj`) and restarting VirtualDJ.
- **Migrating from Hercules's legacy macOS `DJSeries` driver**: Hercules's old `.pkg` installer leaves behind a root-owned `hdjsd` daemon (~217 MB in `/var/hercules`), `/Library/LaunchDaemons/hdjsd.plist`, `/Library/Audio/MIDI Drivers/hdjsMIDI.plugin`, `/Library/Frameworks/{hdjsapi,hosapi}.framework`, and an installer receipt even after deleting `/Applications/DJHERCULESMIX`. Use the included cleanup script to preview and remove all legacy remnants safely (it never touches this open-source driver):
  ```bash
  ./cleanup-legacy-driver.sh --dry-run   # Preview what would be removed
  ./cleanup-legacy-driver.sh             # Remove legacy driver remnants (asks for confirmation + sudo)
  ```

---

## Uninstall

```bash
./uninstall.sh
```

This removes the CoreMIDI `.plugin`, the Control Panel app, the VirtualDJ XML files, and restarts `MIDIServer`.

---

## Hardware & MIDI Protocol Reference

Full USB HID byte offsets, MIDI Control Change mappings, relative encoder encoding, and all 16 physical LED bitmasks are documented in [docs/PROTOCOL.md](docs/PROTOCOL.md).

---

## Contributing

Contributions, bug reports, and testing feedback (especially on Intel Macs, djay Pro, and Mixxx) are very welcome! See [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Support

This driver is free and open source. If it brought your Hercules DJ Control MP3 (Mk1) back to life on modern macOS, you can buy me a coffee:

**[ko-fi.com/kukukhgun](https://ko-fi.com/kukukhgun)**

---

## Disclaimer

This is an independent, community-maintained open-source project. It is **not** affiliated with, endorsed by, or sponsored by Hercules / Guillemot Corporation, Atomix Productions (VirtualDJ), or Algoriddim (djay Pro). All product names and trademarks belong to their respective owners.

## License

Licensed under the [MIT License](LICENSE).
