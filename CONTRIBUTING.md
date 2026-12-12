# Contributing

Thanks for your interest in improving the Hercules DJ Control MP3 (Mk1) macOS CoreMIDI driver!

## Helpful Areas to Contribute

- Testing on **Intel (`x86_64`) Macs** and additional macOS versions (12–15+).
- Testing and refining mappings for **djay Pro**, **Mixxx**, **Traktor**, or DAWs.
- Reporting any unit-specific USB PID or HID report edge cases.

## Building & Testing Locally

```bash
make check          # Builds Universal plugin + tools, verifies codesign & XMLs
./install.sh        # Installs plugin (+ VirtualDJ XMLs) and restarts MIDIServer
./build/inspect_midi
./build/test_leds
```

## Submitting Changes

1. Fork the repository and create a branch from `main`.
2. Keep changes focused and run `make check` before opening a pull request.
3. Do not commit proprietary drivers, binaries, or vendor-copyrighted mapping files.
