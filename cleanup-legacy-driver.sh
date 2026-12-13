#!/bin/bash
# Copyright (c) 2026 M0NST3RKILL
# SPDX-License-Identifier: MIT
#
# Removes leftovers from Hercules's legacy macOS DJSeries driver package
# (e.g., DJSeriesInstall_6_58s.pkg / com.hercules.pkg.djinstallnew) so it does
# not conflict with this open-source CoreMIDI driver.
#
# Does NOT touch ~/Library/Audio/MIDI Drivers/HerculesDJControlMP3.plugin.

set -euo pipefail

DRY_RUN=0
ASSUME_YES=0

for arg in "$@"; do
  case "$arg" in
    --dry-run|-n)
      DRY_RUN=1
      ;;
    --yes|-y)
      ASSUME_YES=1
      ;;
    -h|--help)
      echo "Usage: ./cleanup-legacy-driver.sh [--dry-run] [--yes]"
      echo ""
      echo "Audits and removes leftover files, daemons, frameworks, and package"
      echo "receipts installed by Hercules's legacy macOS DJSeries driver package."
      echo ""
      echo "Options:"
      echo "  -n, --dry-run  Show what would be removed without making any changes."
      echo "  -y, --yes      Skip confirmation prompt."
      echo "  -h, --help     Show this help message."
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

LEGACY_PATHS=(
  "/Applications/DJHERCULESMIX"
  "/Library/LaunchDaemons/hdjsd.plist"
  "/Library/Audio/MIDI Drivers/hdjsMIDI.plugin"
  "$HOME/Library/Audio/MIDI Drivers/hdjsMIDI.plugin"
  "/var/hercules"
  "/var/tmp/com.hercules.DJServer"
  "/Library/Frameworks/hdjsapi.framework"
  "/Library/Frameworks/hosapi.framework"
  "/Library/Frameworks/HITAPI.framework"
  "/Library/StartupItems/hdjsd"
  "/Library/StartupItems/htunesmond"
)

FOUND_PATHS=()
for p in "${LEGACY_PATHS[@]}"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    FOUND_PATHS+=("$p")
  fi
done

FOUND_RECEIPTS=()
while IFS= read -r pkg; do
  if [ -n "$pkg" ]; then
    FOUND_RECEIPTS+=("$pkg")
  fi
done < <(pkgutil --pkgs 2>/dev/null | grep -E '^com\.hercules\.pkg\.dj' || true)

FOUND_PROCS=()
for proc in hdjsd HDJMIDISDKClient HTunesExplorerWireless; do
  if pgrep -x "$proc" >/dev/null 2>&1; then
    FOUND_PROCS+=("$proc")
  fi
done

if [ "${#FOUND_PATHS[@]}" -eq 0 ] && [ "${#FOUND_RECEIPTS[@]}" -eq 0 ] && [ "${#FOUND_PROCS[@]}" -eq 0 ]; then
  echo "No legacy Hercules DJSeries driver files, processes, or receipts found."
  echo "Your system is already clean!"
  exit 0
fi

echo "Found legacy Hercules DJSeries driver components:"
echo ""

if [ "${#FOUND_PROCS[@]}" -gt 0 ]; then
  echo "Running processes to stop:"
  for proc in "${FOUND_PROCS[@]}"; do
    echo "  - $proc"
  done
  echo ""
fi

if [ "${#FOUND_PATHS[@]}" -gt 0 ]; then
  echo "Files / directories to remove:"
  for p in "${FOUND_PATHS[@]}"; do
    echo "  - $p"
  done
  echo ""
fi

if [ "${#FOUND_RECEIPTS[@]}" -gt 0 ]; then
  echo "macOS installer receipts to forget:"
  for pkg in "${FOUND_RECEIPTS[@]}"; do
    echo "  - $pkg"
  done
  echo ""
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "Dry run complete — no changes were made."
  echo "Run './cleanup-legacy-driver.sh' without --dry-run to remove these items."
  exit 0
fi

echo "Note: Only remove these if you do not rely on Hercules's official DJSeries"
echo "driver for another Hercules controller. This script will NOT touch the"
echo "open-source HerculesDJControlMP3.plugin driver."
echo ""

if [ "$ASSUME_YES" -ne 1 ]; then
  printf "Proceed with removal (requires administrator password)? [y/N] "
  read -r reply
  case "$reply" in
    y|Y|yes|YES)
      ;;
    *)
      echo "Aborted — no changes were made."
      exit 0
      ;;
  esac
fi

# Refresh sudo credentials upfront
sudo -v

if [ -f "/Library/LaunchDaemons/hdjsd.plist" ]; then
  echo "Unloading legacy hdjsd LaunchDaemon..."
  sudo launchctl bootout system /Library/LaunchDaemons/hdjsd.plist 2>/dev/null \
    || sudo launchctl unload -w /Library/LaunchDaemons/hdjsd.plist 2>/dev/null \
    || true
fi

if [ "${#FOUND_PROCS[@]}" -gt 0 ]; then
  for proc in "${FOUND_PROCS[@]}"; do
    echo "Stopping $proc..."
    sudo killall "$proc" 2>/dev/null || true
  done
fi

if [ "${#FOUND_PATHS[@]}" -gt 0 ]; then
  for p in "${FOUND_PATHS[@]}"; do
    echo "Removing $p..."
    sudo rm -rf "$p"
  done
fi

if [ "${#FOUND_RECEIPTS[@]}" -gt 0 ]; then
  for pkg in "${FOUND_RECEIPTS[@]}"; do
    echo "Forgetting package receipt $pkg..."
    sudo pkgutil --forget "$pkg"
  done
fi

killall MIDIServer 2>/dev/null || true

echo ""
echo "Legacy Hercules DJSeries driver cleanup complete!"
