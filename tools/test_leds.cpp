// Copyright (c) 2026 M0NST3RKILL
// SPDX-License-Identifier: MIT

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <cstdio>
#include <cstring>
#include <unistd.h>

struct LEDEntry {
    const char* name;
    uint8_t cc;
};

static constexpr LEDEntry kLEDs[] = {
    { "Deck 1 Play",         0x08 },
    { "Deck 1 Cue",          0x09 },
    { "Deck 1 Auto Beat",    0x0A },
    { "Deck 1 Master Tempo", 0x16 },
    { "Deck 1 FX Mode",      0x0F },
    { "Deck 1 Cue Mode",     0x0E },
    { "Deck 1 Loop Mode",    0x0D },
    { "Deck 1 Monitor PFL",  0x7E },
    { "Deck 2 Play",         0x02 },
    { "Deck 2 Cue",          0x03 },
    { "Deck 2 Auto Beat",    0x04 },
    { "Deck 2 Master Tempo", 0x1A },
    { "Deck 2 FX Mode",      0x10 },
    { "Deck 2 Cue Mode",     0x11 },
    { "Deck 2 Loop Mode",    0x12 },
    { "Deck 2 Monitor PFL",  0x7D },
};

static void sendCC(MIDIPortRef outPort, MIDIEndpointRef dest, uint8_t cc, uint8_t val) {
    uint8_t buf[64];
    auto* list = reinterpret_cast<MIDIPacketList*>(buf);
    MIDIPacket* pkt = MIDIPacketListInit(list);
    uint8_t msg[3] = { 0xB0, cc, val };
    MIDIPacketListAdd(list, sizeof(buf), pkt, 0, 3, msg);
    MIDISend(outPort, dest, list);
}

int main() {
    MIDIClientRef client = 0;
    MIDIPortRef outPort = 0;
    if (MIDIClientCreate(CFSTR("HerculesLEDTest"), nullptr, nullptr, &client) != noErr) {
        fprintf(stderr, "Failed to create CoreMIDI client.\n");
        return 1;
    }
    MIDIOutputPortCreate(client, CFSTR("Out"), &outPort);

    MIDIEndpointRef target = 0;
    ItemCount n = MIDIGetNumberOfDestinations();
    for (ItemCount i = 0; i < n; ++i) {
        MIDIEndpointRef ep = MIDIGetDestination(i);
        CFStringRef name = nullptr;
        if (MIDIObjectGetStringProperty(ep, kMIDIPropertyDisplayName, &name) == noErr && name) {
            char cstr[256];
            if (CFStringGetCString(name, cstr, sizeof(cstr), kCFStringEncodingUTF8)) {
                if (strstr(cstr, "DJ Control MP3") != nullptr) {
                    target = ep;
                    printf("Found CoreMIDI destination: %s\n", cstr);
                    CFRelease(name);
                    break;
                }
            }
            CFRelease(name);
        }
    }

    if (!target) {
        fprintf(stderr, "Hercules DJ Control MP3 is not currently online in CoreMIDI.\n");
        fprintf(stderr, "Plug in the controller via USB and run this tool again.\n");
        MIDIClientDispose(client);
        return 1;
    }

    printf("Testing all 16 LEDs via CoreMIDI...\n");
    sendCC(outPort, target, 0x7F, 0);
    usleep(100000);

    for (const auto& led : kLEDs) {
        printf("  ON : %s (CC 0x%02X)\n", led.name, led.cc);
        sendCC(outPort, target, led.cc, 0x7F);
        usleep(160000);
        sendCC(outPort, target, led.cc, 0x00);
    }

    printf("Testing Play Blink (CC 0x00 & 0x05) for 1.5s...\n");
    sendCC(outPort, target, 0x00, 0x7F);
    sendCC(outPort, target, 0x05, 0x7F);
    usleep(1500000);

    sendCC(outPort, target, 0x7F, 0);
    usleep(100000);
    printf("All LED tests complete!\n");

    MIDIPortDispose(outPort);
    MIDIClientDispose(client);
    return 0;
}
