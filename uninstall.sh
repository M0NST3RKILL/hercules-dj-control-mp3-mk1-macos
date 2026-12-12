#!/bin/bash
set -euo pipefail

BUNDLE_NAME="HerculesDJControlMP3.plugin"
INSTALL_DIR="$HOME/Library/Audio/MIDI Drivers"
VDJ_DIR="$HOME/Library/Application Support/VirtualDJ"

rm -rf "$INSTALL_DIR/$BUNDLE_NAME"
rm -f "$VDJ_DIR/Devices/force-Hercules DJ Control MP3.xml"
rm -f "$VDJ_DIR/Mappers/Hercules DJ Control MP3 - Default.xml"

killall MIDIServer 2>/dev/null || true

echo ""
echo "Hercules DJ Control MP3 (Mk1) CoreMIDI Driver and VirtualDJ mappings uninstalled."
