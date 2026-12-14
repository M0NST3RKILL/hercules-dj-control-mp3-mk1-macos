#!/usr/bin/env python3
# Copyright (c) 2026 M0NST3RKILL
# SPDX-License-Identifier: MIT
"""
Builds "Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping" from djay Pro's own built-in
Hercules DJ Control MP3 mapping by adding the extra CCs the driver sends while a deck is in the
Cue or Loop layer (see the "layers" notes in docs/PROTOCOL.md).

    python3 tools/make_djay_mapping.py [path/to/djay Pro.app]
"""
import plistlib, sys, uuid, os

app = sys.argv[1] if len(sys.argv) > 1 else "/Applications/djay Pro.app"
src = os.path.join(app, "Contents/Resources/MIDI Mappings/Hercules DJ Control MP3.djayMidiMapping")
out = os.path.join(os.path.dirname(__file__), "..", "djay",
                   "Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping")

with open(src, "rb") as f:
    m = plistlib.load(f)

def button(key, cc):
    return {"controlType": "button", "keyPath": key, "midiChannel": 0, "midiData": cc, "midiMessageType": 3}

extra = []
for deck in (0, 1):
    t = f"turntable{deck + 1}"
    for i in range(3):
        extra.append(button(f"{t}.cueOrJumpIfAlreadySet{i + 1}", 0x40 + deck * 8 + i))   # Cue layer
    for i, key in enumerate(("autoLoopDurationHalf", "autoLoopOnOff", "autoLoopDurationDouble")):
        extra.append(button(f"{t}.{key}", 0x43 + deck * 8 + i))                          # Loop layer

m["controls"] = list(m["controls"]) + extra
m["uuid"] = str(uuid.uuid5(uuid.NAMESPACE_URL, "hercules-dj-control-mp3-mk1-macos/cue-loop-layers")).upper()
m["version"] = 1

os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "wb") as f:
    plistlib.dump(m, f, fmt=plistlib.FMT_XML)
print("Wrote", os.path.normpath(out))
