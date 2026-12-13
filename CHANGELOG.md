# Changelog

All notable changes to this project will be documented in this file.

## [1.0.1] - 2026-12-13

### Added
- `cleanup-legacy-driver.sh` utility (with `--dry-run` and `--yes` options) to safely audit and remove leftovers from Hercules's broken legacy `DJSeries` macOS installer (`hdjsd`, `hdjsd.plist`, `hdjsMIDI.plugin`, `hdjsapi`/`hosapi` frameworks, and `com.hercules.pkg.dj*` receipts) without touching this driver.
- Shell script syntax verification (`bash -n`) in GitHub Actions CI.
- `.github/FUNDING.yml` and Ko-fi support link in `README.md`.

### Changed
- Release archives (`make dist`) now include `cleanup-legacy-driver.sh`, `docs/PROTOCOL.md`, and `CHANGELOG.md`.

## [1.0.0] - 2026-12-13

### Added
- Native Universal (`arm64` + `x86_64`) macOS CoreMIDI Driver Plug-In (`HerculesDJControlMP3.plugin`) for the original Hercules DJ Control MP3 (Mk1) (`0x06F8:0xD001` / `0x06F8:0xD000`).
- Full 16-LED hardware feedback with coalesced, `>= 8 ms` rate-limited HID output writes, 350 ms Play blink support (`CC 0x00` / `0x05`), and plug-in confirmation flash.
- 8-to-7-bit fader/potentiometer scaling with 1-LSB hysteresis jitter filtering and mini-joystick center deadzone.
- VirtualDJ Device Definition (`force-Hercules DJ Control MP3.xml`) and Default Mapper (`Hercules DJ Control MP3 - Default.xml`) with per-deck 3-layer FX / Hot Cue / Loop switching and all 16 LEDs mapped.
- Diagnostic CLI tools (`inspect_midi` and `test_leds`).
- One-command `install.sh` (supporting both prebuilt releases and source builds) and standalone `uninstall.sh`.
- Complete USB HID ↔ MIDI protocol documentation in `docs/PROTOCOL.md`.
- GitHub Actions CI and automated Universal release packaging workflows.
