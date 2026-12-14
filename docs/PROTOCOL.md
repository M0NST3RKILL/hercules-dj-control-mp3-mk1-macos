# Hercules DJ Control MP3 (Mk1) — USB HID ↔ MIDI Protocol Reference

This document describes the USB HID report layout and official Hercules MIDI Control Change specification implemented by `HerculesMP3Driver.mm`.

## USB & CoreMIDI Identity

- **USB Vendor ID**: `0x06F8` (Guillemot / Hercules)
- **USB Product ID**: `0xD001` (alternate `0xD000`)
- **HID Interface**: Interface 0 — Generic Desktop (`0x0001`) / Joystick (`0x0004`)
- **CoreMIDI Device / Model**: `DJ Control MP3`
- **CoreMIDI Manufacturer**: `Hercules`
- **CoreMIDI Endpoint Name**: `Port 1` (CoreMIDI `DisplayName`: `DJ Control MP3 Port 1`)
- **CoreMIDI `USBVendorProduct`**: `0x06F8D001` (`116969473`)
- **MIDI Channel**: Channel 1 (`0xB0` Control Change; LED output also accepts Note On/Off `0x90`/`0x80` on Channel 1)

---

## Buttons (HID Input Report `0x01` → MIDI CC `0x7F` Press / `0x00` Release)

| Byte | Mask | Deck | Control | MIDI CC (Hex / Dec) | Notes |
| --- | --- | --- | --- | --- | --- |
| 1 | `0x01` | Deck 2 | Mode Select | `0x01` / 1 | Cycles FX / Cue / Loop |
| 1 | `0x02` | Deck 2 | Play / Pause | `0x02` / 2 | |
| 1 | `0x04` | Deck 2 | Cue | `0x03` / 3 | |
| 1 | `0x08` | Deck 2 | Auto Beat / Sync | `0x04` / 4 | |
| 1 | `0x10` | Deck 2 | Track Prev (`<<`) | `0x05` / 5 | |
| 1 | `0x20` | Deck 2 | Track Next (`>>`) | `0x06` / 6 | |
| 1 | `0x40` | Deck 1 | Mode Select | `0x07` / 7 | Cycles FX / Cue / Loop |
| 1 | `0x80` | Deck 1 | Play / Pause | `0x08` / 8 | |
| 2 | `0x01` | Deck 1 | Cue | `0x09` / 9 | |
| 2 | `0x02` | Deck 1 | Auto Beat / Sync | `0x0A` / 10 | |
| 2 | `0x04` | Deck 1 | Track Prev (`<<`) | `0x0B` / 11 | |
| 2 | `0x08` | Deck 1 | Track Next (`>>`) | `0x0C` / 12 | |
| 2 | `0x10` | Deck 1 | Button 3 (Loop) | `0x0D` / 13 | |
| 2 | `0x20` | Deck 1 | Button 2 (Cue) | `0x0E` / 14 | |
| 2 | `0x40` | Deck 1 | Button 1 (FX) | `0x0F` / 15 | |
| 2 | `0x80` | Deck 2 | Button 1 (FX) | `0x10` / 16 | |
| 3 | `0x01` | Deck 2 | Button 2 (Cue) | `0x11` / 17 | |
| 3 | `0x02` | Deck 2 | Button 3 (Loop) | `0x12` / 18 | |
| 3 | `0x04` | Deck 1 | Pitch Bend + | `0x13` / 19 | |
| 3 | `0x08` | Deck 1 | Pitch Bend - | `0x14` / 20 | |
| 3 | `0x10` | Deck 1 | Monitor / PFL | `0x15` / 21 | |
| 3 | `0x20` | Deck 1 | Master Tempo / Beatlock | `0x16` / 22 | |
| 3 | `0x40` | Deck 2 | Pitch Bend + | `0x17` / 23 | |
| 3 | `0x80` | Deck 2 | Pitch Bend - | `0x18` / 24 | |
| 4 | `0x01` | Deck 2 | Monitor / PFL | `0x19` / 25 | |
| 4 | `0x02` | Deck 2 | Master Tempo / Beatlock | `0x1A` / 26 | |
| 4 | `0x04` | Deck 1 | Load / Left Mouse | `0x1B` / 27 | |
| 4 | `0x08` | Deck 2 | Load / Right Mouse | `0x1C` / 28 | |
| 4 | `0x10` | Deck 1 | Source (Aux) | `0x1D` / 29 | |
| 4 | `0x20` | Deck 2 | Source (Aux) | `0x1E` / 30 | |

---

## Continuous Controls & Relative Encoders (HID Input Report `0x01` → MIDI CC)

| Byte | Deck | Control | MIDI CC (Hex / Dec) | Format |
| --- | --- | --- | --- | --- |
| 5 | Deck 2 | EQ Low | `0x2B` / 43 | `0..127` (with 1-LSB hysteresis) |
| 6 | Deck 2 | EQ Mid | `0x2C` / 44 | `0..127` (with 1-LSB hysteresis) |
| 7 | Deck 2 | EQ High | `0x2D` / 45 | `0..127` (with 1-LSB hysteresis) |
| 8 | Deck 1 | EQ Low | `0x2E` / 46 | `0..127` (with 1-LSB hysteresis) |
| 9 | Deck 1 | EQ Mid | `0x2F` / 47 | `0..127` (with 1-LSB hysteresis) |
| 10 | Deck 1 | EQ High | `0x30` / 48 | `0..127` (with 1-LSB hysteresis) |
| 11 | Master | Crossfader | `0x31` / 49 | `0..127` (with 1-LSB hysteresis) |
| 12 | Deck 1 | Volume | `0x32` / 50 | `0..127` (with 1-LSB hysteresis) |
| 13 | Deck 2 | Volume | `0x33` / 51 | `0..127` (with 1-LSB hysteresis) |
| 14 | Deck 1 | Pitch Encoder | `0x34` / 52 | 7-bit 2's complement (`0x01` = +1, `0x7F` = -1) |
| 15 | Deck 2 | Pitch Encoder | `0x35` / 53 | 7-bit 2's complement (`0x01` = +1, `0x7F` = -1) |
| 16 | Deck 1 | Jog Wheel | `0x36` / 54 | 7-bit 2's complement (`0x01` = +1, `0x7F` = -1) |
| 17 | Deck 2 | Jog Wheel | `0x37` / 55 | 7-bit 2's complement (`0x01` = +1, `0x7F` = -1) |
| 18 | Master | Joystick X | `0x38` / 56 | `0..127` (HID Usage `0x37` Dial, deadzone around center 64) |
| 19 | Master | Joystick Y | `0x39` / 57 | `0..127` (HID Usage `0x38` Wheel, deadzone around center 64) |

---

## All 16 Physical LEDs (MIDI CC → HID Output Report `0x01`, 3 Payload Bytes `[b0, b1, b2]`)

| Deck | LED | MIDI CC (Hex / Dec) | Aliases | HID `(byteIdx, mask)` |
| --- | --- | --- | --- | --- |
| Deck 1 | Play | `0x08` / 8 | `0x00` = 350 ms blink | `(2, 0x02)` |
| Deck 1 | Cue | `0x09` / 9 | | `(1, 0x08)` |
| Deck 1 | Auto Beat / Sync | `0x0A` / 10 | | `(1, 0x10)` |
| Deck 1 | Loop Mode | `0x0D` / 13 | | `(1, 0x40)` |
| Deck 1 | Cue Mode | `0x0E` / 14 | | `(0, 0x80)` |
| Deck 1 | FX Mode | `0x0F` / 15 | | `(0, 0x04)` |
| Deck 1 | Master Tempo / Beatlock | `0x16` / 22 | | `(0, 0x01)` |
| Deck 1 | Monitor / PFL | `0x7E` / 126 | `0x15`, `0x21` | `(1, 0x02)` |
| Deck 2 | Play | `0x02` / 2 | `0x05` = 350 ms blink | `(2, 0x01)` |
| Deck 2 | Cue | `0x03` / 3 | | `(0, 0x20)` |
| Deck 2 | Auto Beat / Sync | `0x04` / 4 | | `(1, 0x20)` |
| Deck 2 | FX Mode | `0x10` / 16 | | `(0, 0x08)` |
| Deck 2 | Cue Mode | `0x11` / 17 | | `(0, 0x10)` |
| Deck 2 | Loop Mode | `0x12` / 18 | | `(1, 0x80)` |
| Deck 2 | Master Tempo / Beatlock | `0x1A` / 26 | | `(0, 0x02)` |
| Deck 2 | Monitor / PFL | `0x7D` / 125 | `0x19`, `0x22` | `(1, 0x04)` |
| All | All Off | `0x7F` / 127 (val `0`) | | Clears all LEDs & blinks |

### Monitor / PFL LED Feedback

The driver accepts the official Hercules PFL LED CCs (`0x7E` / `0x7D`, used by VirtualDJ and Mixxx), the physical button CCs (`0x15` / `0x19`, used by `djay/Hercules DJ Control MP3.djayMidiMapping`), and legacy aliases (`0x21` / `0x22`) to drive the Deck 1 and Deck 2 Monitor LEDs. Each physical Monitor / PFL button emits only its single hardware CC (`0x15` / `0x19`).

### Audio-Reactive Auto Beat LED Pulse

Standard binary hosts (VirtualDJ, Mixxx, `test_leds`) send `0` (off) or `127` (solid on) on the Auto Beat LEDs (`0x0A` Deck 1, `0x04` Deck 2). When a host streams continuous per-deck audio meter values in `1..126` (used by `djay/Hercules DJ Control MP3.djayMidiMapping` via `turntable1.monoMeter` / `turntable2.monoMeter`), the driver runs a per-deck adaptive peak detector so the 1-bit Auto Beat LED pulses cleanly on kicks and transients at any volume.

### USB Output Pacing

Incoming CoreMIDI LED packets arrive on CoreMIDI's real-time thread and are never written directly to USB. Instead, LED bitmask changes are coalesced onto a dedicated serial GCD queue and paced to at least `8 ms` between HID output reports so the controller's USB 1.1 firmware never drops frames during burst updates.

---

## Control Panel Protocol

The optional **Hercules DJ Control Panel** app (`panel/ControlPanel.mm`) turns the mini-joystick and LOAD buttons into pointer / keyboard input. A CoreMIDI driver runs inside `MIDIServer` and cannot (and should not) post mouse or keyboard events, so the work is split:

1. **Panel → driver** (SysEx to the driver's MIDI destination, repeated about once per second as a heartbeat and sent immediately on every mode change):

   ```
   F0 7D 48 44 4A 01 <mode> [<flags>] F7   7D = non-commercial manufacturer ID, "HDJ", cmd 01 = set state
   <mode>:  00 = Off, 01 = Mouse, 02 = Library
   <flags>: bit 1 (0x02) = panel injects pointer/clicks via CGEventPost
   ```

2. **Hardware USB HID Mouse interface (Interface 1, UsagePage `0x01`, Usage `0x02`)**:
   The controller exposes a second USB HID interface that sends native OS mouse movement and left/right clicks whenever the mini-joystick or LOAD A/B buttons are used. On modern macOS, `AppleUserHIDEventDriver` (DriverKit) does not yield to unprivileged `kIOHIDOptionsTypeSeizeDevice`, so the Control Panel opens Interface 1 on a `QOS_CLASS_USER_INTERACTIVE` queue to correlate raw 3-byte hardware mouse reports (with CoreMIDI fallback) and drops matching Hercules mouse events in a `CGEventTap` (`kCGHIDEventTap`, requiring Accessibility permission) during Off, Library, and Software-Mouse modes. Real trackpads and mice pass through untouched.

3. **Driver → panel**: while a heartbeat has been seen within the last 3 s and the mode is not Off, the controls below are re-emitted on **MIDI channel 16** (`0xBF`) *instead of* channel 1 (`0xB0`), so the DJ software never sees them:

   | Control | CC | Routed to panel in |
   | --- | --- | --- |
   | Joystick X / Y | `0x38` / `0x39` | Mouse, Library |
   | Load Deck 1 / Load Deck 2 | `0x1B` / `0x1C` | Mouse |

   Values are identical to the channel-1 versions (`0x7F` / `0x00` for buttons, `0..127` with centre `64` for the joystick).

4. **Fallback**: if no heartbeat arrives for 3 s (panel quit, crashed, or never started) the driver behaves as **Off** and sends everything on channel 1.

### Native FX / Cue / Loop layers in djay Pro

The controller's three buttons per deck always send the standard CCs (`0x0F` / `0x0E` / `0x0D` on Deck 1, `0x10` / `0x11` / `0x12` on Deck 2) and **Mode Select** sends `0x07` (Deck 1) / `0x01` (Deck 2). Just like VirtualDJ's mapper (`hmp3_mode`), `djay/Hercules DJ Control MP3.djayMidiMapping` removes the legacy `customClassName = HerculesMk2` processor (which swallowed Mode Select and hardcoded Cue/Loop behind the scenes) and handles all three layers natively inside djay Pro using `application.modifierValue` (`modifier1` / `modifier2`), `turntableN.padMode*`, conditional bindings, and `modifierState.modifier1/2` LED outputs — no driver switch or Control Panel checkbox is required. `tools/make_djay_mapping.py` regenerates it from the installed djay Pro.
