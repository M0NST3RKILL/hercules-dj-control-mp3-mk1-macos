// Copyright (c) 2026 M0NST3RKILL
// SPDX-License-Identifier: MIT

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <cstdio>

static void printStrProp(MIDIObjectRef obj, CFStringRef key, const char* label) {
    CFStringRef val = nullptr;
    if (MIDIObjectGetStringProperty(obj, key, &val) == noErr && val) {
        char buf[256];
        if (CFStringGetCString(val, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            printf("  %s: %s\n", label, buf);
        }
        CFRelease(val);
    }
}

static void printIntProp(MIDIObjectRef obj, CFStringRef key, const char* label, bool hex = false) {
    SInt32 val = 0;
    if (MIDIObjectGetIntegerProperty(obj, key, &val) == noErr) {
        if (hex) printf("  %s: 0x%08X (%d)\n", label, static_cast<unsigned>(val), static_cast<int>(val));
        else     printf("  %s: %d\n", label, static_cast<int>(val));
    }
}

int main() {
    ItemCount ndev = MIDIGetNumberOfDevices();
    printf("CoreMIDI Devices (%lu):\n", static_cast<unsigned long>(ndev));
    for (ItemCount i = 0; i < ndev; ++i) {
        MIDIDeviceRef dev = MIDIGetDevice(i);
        printf("Device[%lu]:\n", static_cast<unsigned long>(i));
        printStrProp(dev, kMIDIPropertyName, "Name");
        printStrProp(dev, kMIDIPropertyDisplayName, "DisplayName");
        printStrProp(dev, kMIDIPropertyManufacturer, "Manufacturer");
        printStrProp(dev, kMIDIPropertyModel, "Model");
        printStrProp(dev, kMIDIPropertyDriverOwner, "DriverOwner");
        printIntProp(dev, CFSTR("USBVendorProduct"), "USBVendorProduct", true);
        printIntProp(dev, kMIDIPropertyUniqueID, "UniqueID", true);
        printIntProp(dev, kMIDIPropertyOffline, "Offline");

        ItemCount nent = MIDIDeviceGetNumberOfEntities(dev);
        for (ItemCount e = 0; e < nent; ++e) {
            MIDIEntityRef ent = MIDIDeviceGetEntity(dev, e);
            printf("  Entity[%lu]:\n", static_cast<unsigned long>(e));
            printStrProp(ent, kMIDIPropertyName, "  Name");
            ItemCount nsrc = MIDIEntityGetNumberOfSources(ent);
            for (ItemCount s = 0; s < nsrc; ++s) {
                MIDIEndpointRef ep = MIDIEntityGetSource(ent, s);
                printf("    Source[%lu]:\n", static_cast<unsigned long>(s));
                printStrProp(ep, kMIDIPropertyName, "    Name");
                printStrProp(ep, kMIDIPropertyDisplayName, "    DisplayName");
                printIntProp(ep, kMIDIPropertyOffline, "    Offline");
            }
            ItemCount ndst = MIDIEntityGetNumberOfDestinations(ent);
            for (ItemCount d = 0; d < ndst; ++d) {
                MIDIEndpointRef ep = MIDIEntityGetDestination(ent, d);
                printf("    Dest[%lu]:\n", static_cast<unsigned long>(d));
                printStrProp(ep, kMIDIPropertyName, "    Name");
                printStrProp(ep, kMIDIPropertyDisplayName, "    DisplayName");
                printIntProp(ep, kMIDIPropertyOffline, "    Offline");
            }
        }
    }
    return 0;
}
