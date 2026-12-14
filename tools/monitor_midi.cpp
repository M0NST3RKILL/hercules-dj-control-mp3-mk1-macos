// Copyright (c) 2026 M0NST3RKILL
// SPDX-License-Identifier: MIT
//
// monitor_midi: print every MIDI message coming from the Hercules DJ Control MP3
// (or from all sources with --all) so you can see which button sends which CC.
//
//   ./monitor_midi [--all] [seconds]     (default: run until Ctrl-C)

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static void printMessage(const uint8_t* d, int n) {
    for (int i = 0; i < n; ++i) printf("%02X ", d[i]);
    if (n == 3 && (d[0] & 0xF0) == 0xB0) {
        printf("   CC ch%d  0x%02X (%d) = %d", (d[0] & 0x0F) + 1, d[1], d[1], d[2]);
    }
    printf("\n");
    fflush(stdout);
}

int main(int argc, char** argv) {
    bool all = false;
    double seconds = 0;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--all")) all = true;
        else seconds = std::atof(argv[i]);
    }

    MIDIClientRef client = 0;
    MIDIPortRef port = 0;
    MIDIClientCreate(CFSTR("monitor_midi"), nullptr, nullptr, &client);
    MIDIInputPortCreateWithBlock(client, CFSTR("in"), &port, ^(const MIDIPacketList* list, void*) {
        const MIDIPacket* p = &list->packet[0];
        for (UInt32 i = 0; i < list->numPackets; ++i) {
            const uint8_t* d = p->data;
            int len = p->length, k = 0;
            while (k < len) {
                if ((d[k] & 0xF0) == 0xB0 && k + 2 < len) { printMessage(d + k, 3); k += 3; }
                else { printMessage(d + k, 1); k += 1; }
            }
            p = MIDIPacketNext(p);
        }
    });

    int connected = 0;
    for (ItemCount i = 0; i < MIDIGetNumberOfSources(); ++i) {
        MIDIEndpointRef src = MIDIGetSource(i);
        CFStringRef name = nullptr;
        MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &name);
        char buf[256] = "?";
        if (name) { CFStringGetCString(name, buf, sizeof(buf), kCFStringEncodingUTF8); CFRelease(name); }
        if (all || std::strstr(buf, "DJ Control MP3")) {
            MIDIPortConnectSource(port, src, nullptr);
            printf("Listening to: %s\n", buf);
            ++connected;
        }
    }
    if (!connected) { printf("No matching MIDI source found.\n"); return 1; }
    fflush(stdout);

    if (seconds > 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false);
    else CFRunLoopRun();
    return 0;
}
