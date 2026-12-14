#!/bin/bash
set -euo pipefail

BUNDLE_NAME="HerculesDJControlMP3.plugin"
INSTALL_DIR="$HOME/Library/Audio/MIDI Drivers"
VDJ_DIR="$HOME/Library/Application Support/VirtualDJ"
DJAY_DIR="$HOME/Music/djay/MIDI Mappings"

osascript -e 'tell application id "io.github.m0nst3rkill.hercules-djcontrol-mp3.panel" to quit' >/dev/null 2>&1 || true
rm -rf "$INSTALL_DIR/$BUNDLE_NAME"
rm -rf "$HOME/Applications/Hercules DJ Control Panel.app"
rm -f "$VDJ_DIR/Devices/force-Hercules DJ Control MP3.xml"
rm -f "$VDJ_DIR/Mappers/Hercules DJ Control MP3 - Default.xml"
rm -f "$DJAY_DIR/Hercules DJ Control MP3.djayMidiMapping"
rm -f "$DJAY_DIR/Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping"

killall MIDIServer 2>/dev/null || true

echo ""
echo "Hercules DJ Control MP3 (Mk1) CoreMIDI Driver and DJ mappings uninstalled."
