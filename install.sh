#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

BUNDLE_NAME="HerculesDJControlMP3.plugin"
APP_NAME="Hercules DJ Control Panel.app"
APP_INSTALL_DIR="$HOME/Applications"
INSTALL_DIR="$HOME/Library/Audio/MIDI Drivers"
VDJ_DIR="$HOME/Library/Application Support/VirtualDJ"
DJAY_DIR="$HOME/Music/djay/MIDI Mappings"
FORCE_VDJ=0

for arg in "$@"; do
  case "$arg" in
    --with-vdj)
      FORCE_VDJ=1
      ;;
    -h|--help)
      echo "Usage: ./install.sh [--with-vdj]"
      echo ""
      echo "Installs the Hercules DJ Control MP3 (Mk1) CoreMIDI driver."
      echo "  --with-vdj  Also install VirtualDJ XML mappings even if VirtualDJ"
      echo "              has not been launched yet."
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [ -d "$SCRIPT_DIR/$BUNDLE_NAME" ]; then
  echo "Installing prebuilt $BUNDLE_NAME..."
  BUNDLE_SRC="$SCRIPT_DIR/$BUNDLE_NAME"
  APP_SRC="$SCRIPT_DIR/$APP_NAME"
else
  echo "Building from source..."
  make all tools panel
  BUNDLE_SRC="$SCRIPT_DIR/build/$BUNDLE_NAME"
  APP_SRC="$SCRIPT_DIR/build/HerculesDJControlPanel.app"
fi

mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/$BUNDLE_NAME"
cp -R "$BUNDLE_SRC" "$INSTALL_DIR/$BUNDLE_NAME"

# Clear macOS download quarantine attribute so MIDIServer can load the plugin
xattr -dr com.apple.quarantine "$INSTALL_DIR/$BUNDLE_NAME" 2>/dev/null || true
if [ -d "$SCRIPT_DIR/tools" ]; then
  xattr -dr com.apple.quarantine "$SCRIPT_DIR/tools" 2>/dev/null || true
fi
echo "Installed CoreMIDI driver to $INSTALL_DIR/$BUNDLE_NAME"

# Control Panel companion app (mouse / library mode for the joystick + LOAD buttons)
if [ -d "${APP_SRC:-}" ]; then
  osascript -e 'tell application id "io.github.m0nst3rkill.hercules-djcontrol-mp3.panel" to quit' >/dev/null 2>&1 || true
  mkdir -p "$APP_INSTALL_DIR"
  rm -rf "$APP_INSTALL_DIR/$APP_NAME"
  cp -R "$APP_SRC" "$APP_INSTALL_DIR/$APP_NAME"
  xattr -dr com.apple.quarantine "$APP_INSTALL_DIR/$APP_NAME" 2>/dev/null || true
  echo "Installed Control Panel to $APP_INSTALL_DIR/$APP_NAME"
fi

if [ "$FORCE_VDJ" -eq 1 ] || [ -d "$VDJ_DIR" ]; then
  if [ -d "$SCRIPT_DIR/virtualdj" ]; then
    mkdir -p "$VDJ_DIR/Devices" "$VDJ_DIR/Mappers"
    cp "$SCRIPT_DIR/virtualdj/force-Hercules DJ Control MP3.xml" "$VDJ_DIR/Devices/"
    cp "$SCRIPT_DIR/virtualdj/Hercules DJ Control MP3 - Default.xml" "$VDJ_DIR/Mappers/"
    echo "Installed VirtualDJ Device + Mapper XMLs into $VDJ_DIR"
  fi
else
  echo "Note: VirtualDJ folder not found ($VDJ_DIR)."
  echo "      Run './install.sh --with-vdj' if you plan to use VirtualDJ."
fi

if [ -d "$SCRIPT_DIR/djay" ] && { [ -d "$HOME/Music/djay" ] || [ -d "/Applications/djay Pro.app" ]; }; then
  mkdir -p "$DJAY_DIR"
  cp "$SCRIPT_DIR/djay/Hercules DJ Control MP3.djayMidiMapping" "$DJAY_DIR/"
  rm -f "$DJAY_DIR/Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping"
  echo "Installed djay Pro MIDI mapping into $DJAY_DIR"
fi

killall MIDIServer 2>/dev/null || true

echo ""
echo "Hercules DJ Control MP3 (Mk1) CoreMIDI Driver installed!"
echo "Plug in your controller via USB and launch VirtualDJ, djay Pro, or any CoreMIDI app."
if [ -d "$APP_INSTALL_DIR/$APP_NAME" ]; then
  echo "Open '$APP_NAME' (in ~/Applications) to switch the joystick between Off / Mouse / Library mode."
fi
