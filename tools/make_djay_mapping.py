#!/usr/bin/env python3
# Copyright (c) 2026 M0NST3RKILL
# SPDX-License-Identifier: MIT
"""
Builds "Hercules DJ Control MP3.djayMidiMapping" from djay Pro's own built-in
Hercules DJ Control MP3 mapping, adding 100% native 3-layer Mode Select
(FX -> Cue -> Loop) for Deck buttons 1-3 with two-way Mode & Monitor LED feedback.

Removes customClassName="HerculesMk2" so djay Pro's legacy HerculesMk2Processor
does not swallow Mode Select (CC 7 / CC 1) or hardcode Cue/Loop behind the scenes.
Every binding (FX 1-3, Hot Cues 1-3, Loop Half/On-Off/Double, Mode Select, LEDs)
runs natively in djay Pro's standard MIDI engine and is fully visible/editable in
djay Pro's MIDI Configuration editor.

    python3 tools/make_djay_mapping.py [path/to/djay Pro.app]
"""
import os
import plistlib
import sys
import uuid

app = sys.argv[1] if len(sys.argv) > 1 else "/Applications/djay Pro.app"
src = os.path.join(app, "Contents/Resources/MIDI Mappings/Hercules DJ Control MP3.djayMidiMapping")
out = os.path.join(os.path.dirname(__file__), "..", "djay",
                   "Hercules DJ Control MP3.djayMidiMapping")

with open(src, "rb") as f:
    m = plistlib.load(f)

# Drop legacy customClassName ("HerculesMk2") so HerculesMk2Processor does not
# intercept and swallow Mode Select (CC 7/1) or Buttons 1-3 (CC 13-18).
# All other controls (jog wheels, pitch, faders, EQ, transport, library, monitor)
# already run natively via the standard plist bindings below.
m.pop("customClassName", None)

# Replace the built-in unlayered deck buttons 1-3 (CC 13-18) with native 3-layer bindings,
# remap legacy held Monitor / PFL entries (CC 33-34) onto the real hardware Monitor
# button CCs (CC 21 / CC 25) as standard native toggles with two-way LED feedback, and
# drop static sync LED output on Auto Beat (CC 10 / CC 4) so per-deck monoMeter can pulse them.
REPLACED_BUTTON_CCS = {13, 14, 15, 16, 17, 18}
controls = []
for c in m.get("controls", []):
    if c.get("midiMessageType") == 3 and c.get("midiChannel") == 0:
        cc = c.get("midiData")
        if cc in REPLACED_BUTTON_CCS:
            continue
        if cc in (33, 34):
            c = dict(c)
            c["midiData"] = 21 if cc == 33 else 25
            c.pop("buttonMode", None)
            c["output"] = {}
        elif cc in (10, 4) and "output" in c:
            c = dict(c)
            c.pop("output", None)
    controls.append(c)


def button(key, cc, condition=None, extra=None):
    d = {
        "controlType": "button",
        "keyPath": key,
        "midiChannel": 0,
        "midiData": cc,
        "midiMessageType": 3,
    }
    if condition:
        d["condition"] = condition
    if extra:
        d.update(extra)
    return d


def mode_led_outputs(mod, mode_val, cc):
    """Drive one Mode LED (CC) directly from modifierState.<mod> == mode_val."""
    return [
        {
            "condition": f"{mod} == {mode_val}",
            "controlType": "control",
            "keyPath": f"modifierState.{mod}",
            "midiChannel": 0,
            "midiData": cc,
            "midiMaxValue": 127,
            "midiMessageType": 3,
            "midiMinValue": 127,
        },
        {
            "condition": f"{mod} != {mode_val}",
            "controlType": "control",
            "keyPath": f"modifierState.{mod}",
            "midiChannel": 0,
            "midiData": cc,
            "midiMaxValue": 0,
            "midiMessageType": 3,
            "midiMinValue": 0,
        },
    ]


outputs = list(m.get("outputs", []))

# Per-deck native 3-layer mode cycling matching the physical top-to-bottom LEDs:
#   modifier1 / modifier2 = active layer per deck (initializes to 0):
#     0 = FX   (red top LED:    FX 1 / FX 2 / FX 3)
#     1 = Cue  (middle LED:     Hot Cues 1 / 2 / 3 — set if empty, jump if set)
#     2 = Loop (green bot LED:  Loop Half / Loop On-Off / Loop Double, left-to-right)
#
# Physical hardware CCs:
#   Deck 1: Mode Select = CC 7;  Btn 1 (right) = CC 15 (FX LED), Btn 2 (mid) = CC 14 (Cue LED), Btn 3 (left)  = CC 13 (Loop LED)
#   Deck 2: Mode Select = CC 1;  Btn 1 (left)  = CC 16 (FX LED), Btn 2 (mid) = CC 17 (Cue LED), Btn 3 (right) = CC 18 (Loop LED)
deck_specs = [
    # (deck, mod, mode_cc, (btn1, btn2, btn3), (loop_half_cc, loop_toggle_cc, loop_double_cc), (led_fx, led_cue, led_loop))
    (1, "modifier1", 7, (15, 14, 13), (13, 14, 15), (15, 14, 13)),
    (2, "modifier2", 1, (16, 17, 18), (16, 17, 18), (16, 17, 18)),
]

for deck, mod, mode_cc, (cc_b1, cc_b2, cc_b3), (cc_half, cc_loop, cc_dbl), (led_fx, led_cue, led_loop) in deck_specs:
    t = f"turntable{deck}"
    controls.append({"headingTitle": f"Deck {deck} Mode Select & Buttons 1–3"})

    # Mode Select button cycles FX (0) -> Cue (1) -> Loop (2) -> FX (0).
    # djay Pro matches active conditions once per event upfront, so each press
    # advances exactly one step with zero cascade.
    transitions = [
        (0, 1, f"{t}.padModeHotCue"),
        (1, 2, f"{t}.padModeAutoLoop"),
        (2, 0, f"{t}.padModeInstantFX"),
    ]
    for cur_val, next_val, pad_mode_key in transitions:
        cond = f"{mod} == {cur_val}"
        controls.append(button(
            "application.modifierValue",
            mode_cc,
            condition=cond,
            extra={
                "actionParameter": mod,
                "actionParameter2": next_val,
                "suppressAutoSelect": True,
            },
        ))
        controls.append(button(
            pad_mode_key,
            mode_cc,
            condition=cond,
            extra={"suppressAutoSelect": True},
        ))

    # Layer 0 (FX): FX 1 / FX 2 / FX 3
    for idx, cc in enumerate((cc_b1, cc_b2, cc_b3), start=1):
        controls.append(button(f"{t}.fx{idx}Enabled", cc, condition=f"{mod} == 0"))

    # Layer 1 (Cue): Hot Cues 1 / 2 / 3 (sets cue if unset, jumps if already set)
    for idx, cc in enumerate((cc_b1, cc_b2, cc_b3), start=1):
        controls.append(button(f"{t}.cueOrJumpIfAlreadySet{idx}", cc, condition=f"{mod} == 1"))

    # Layer 2 (Loop): Left = Half, Middle = Loop On/Off, Right = Double on both decks
    controls.append(button(f"{t}.autoLoopDurationHalf",   cc_half, condition=f"{mod} == 2"))
    controls.append(button(f"{t}.autoLoopOnOff",          cc_loop, condition=f"{mod} == 2"))
    controls.append(button(f"{t}.autoLoopDurationDouble", cc_dbl,  condition=f"{mod} == 2"))

    # Mode LEDs driven directly from modifierState.<mod> so hardware LEDs always
    # match the active layer (including immediately on startup in FX mode).
    outputs.extend(mode_led_outputs(mod, 0, led_fx))
    outputs.extend(mode_led_outputs(mod, 1, led_cue))
    outputs.extend(mode_led_outputs(mod, 2, led_loop))

# Per-deck audio-reactive pulse on the Auto Beat LEDs (Deck 1 = CC 10, Deck 2 = CC 4).
# Uses range 0..126 so 127 remains reserved for binary solid-on from other DJ apps,
# allowing the driver's adaptive peak detector to flash cleanly on kicks/beats.
for deck, sync_cc in ((1, 10), (2, 4)):
    outputs.append({
        "controlType": "control",
        "keyPath": f"turntable{deck}.monoMeter",
        "midiChannel": 0,
        "midiData": sync_cc,
        "midiMaxValue": 126,
        "midiMessageType": 3,
        "midiMinValue": 0,
    })

m["controls"] = controls
m["outputs"] = outputs
m["uuid"] = str(uuid.uuid5(uuid.NAMESPACE_URL, "hercules-dj-control-mp3-mk1-macos/native-layers")).upper()
m["version"] = 5

os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "wb") as f:
    plistlib.dump(m, f, fmt=plistlib.FMT_XML)
print("Wrote", os.path.normpath(out))
