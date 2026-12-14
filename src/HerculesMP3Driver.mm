//
// HerculesMP3Driver.mm
// Native macOS CoreMIDI Driver (CFPlugIn) for the original Hercules DJ Control MP3 (Mk1)
//
// Copyright (c) 2026 M0NST3RKILL
// SPDX-License-Identifier: MIT
//
// Translates raw USB HID (VID 0x06F8, PID 0xD001/0xD000, Interface 0 / Joystick usage)
// directly to and from the official Hercules DJ Control MP3 MIDI specification
// ("DJ Control MP3 Port 1", USBVendorProduct 0x06F8D001), including all 16 LEDs
// and software blink support.
//

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <CoreMIDI/MIDIDriver.h>
#include <IOKit/hid/IOHIDLib.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <os/log.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>

namespace {

constexpr uint16_t kHerculesVendorID    = 0x06F8;
constexpr uint16_t kHerculesMP3Mk1PID   = 0xD001;
constexpr uint16_t kHerculesMP3Mk1AltPID = 0xD000;
constexpr SInt32   kHerculesUSBVendorProduct = 0x06F8D001; // 116969473 (matches djay Pro USBID)

constexpr SInt32 kDeviceUniqueID   = 0x06F8D001;
constexpr SInt32 kSourceUniqueID   = 0x06F8D011;
constexpr SInt32 kDestUniqueID     = 0x06F8D012;

constexpr uint8_t kInputReportID   = 0x01;
constexpr uint8_t kOutputReportID  = 0x01;

// ---- Control Panel protocol -------------------------------------------------
// The optional "Hercules DJ Control Panel" companion app talks to this driver with a
// private SysEx message sent to the driver's MIDI destination:
//
//     F0 7D 'H' 'D' 'J' 01 <mode> F7        (0x7D = non-commercial / educational ID)
//
// The panel repeats it about once per second as a heartbeat. While heartbeats are
// arriving, the driver routes the mini-joystick (and, in Mouse mode, the two LOAD
// buttons) to the panel on MIDI channel 16 INSTEAD of channel 1, so the DJ software
// never sees them twice. If the panel quits or crashes, heartbeats stop and the
// driver falls back to plain pass-through automatically.
constexpr uint8_t  kPanelModeOff      = 0; // everything goes to the DJ app (legacy behaviour)
constexpr uint8_t  kPanelModeMouse    = 1; // joystick = pointer, LOAD A/B = left/right click
constexpr uint8_t  kPanelModeLibrary  = 2; // joystick = arrow keys (browse the song library)
constexpr uint8_t  kPanelStatusCh16   = 0xBF; // CC on channel 16 -> panel only
constexpr uint64_t kPanelHeartbeatTimeoutNs = 3000ull * 1000ull * 1000ull;

// Optional "layers" feature (flag bit 0 in the panel message). The hardware's three buttons per deck
// always send the same CCs (FX1/FX2/FX3 = 0x0F/0x0E/0x0D on Deck 1, 0x10/0x11/0x12 on Deck 2) and
// Mode Select only reports a press, so apps whose mapping is not layered (djay Pro's built-in one maps
// them to FX 1, FX 2 and Censor) can never reach hot cues or loops. With layers enabled the driver
// tracks the FX / Cue / Loop layer per deck itself (Mode Select cycles it, the mode LED follows) and
// sends buttons 1-3 as these extra CCs while the Cue or Loop layer is active:
//     Deck 1: Cue 0x40-0x42, Loop 0x43-0x45      Deck 2: Cue 0x48-0x4A, Loop 0x4B-0x4D
// The FX layer keeps sending the normal CCs. The "djay" folder contains a djay Pro mapping for them.
constexpr uint8_t  kPanelFlagLayers = 0x01;
constexpr uint8_t  kLayerFX = 0, kLayerLoop = 2; // (1 = Cue)
constexpr uint8_t  kCCLoadDeck1 = 0x1B;
constexpr uint8_t  kCCLoadDeck2 = 0x1C;

// Factory UUID: 7E4C9A10-3D52-4F8B-A124-06F8D0010001
static CFUUIDRef GetFactoryUUID() {
    return CFUUIDGetConstantUUIDWithBytes(
        kCFAllocatorSystemDefault,
        0x7E, 0x4C, 0x9A, 0x10, 0x3D, 0x52, 0x4F, 0x8B,
        0xA1, 0x24, 0x06, 0xF8, 0xD0, 0x01, 0x00, 0x01);
}

static os_log_t DriverLog() {
    static os_log_t log = os_log_create("io.github.m0nst3rkill.hercules-djcontrol-mp3", "driver");
    return log;
}

// Button definition: HID input report byte offset + bitmask -> official Hercules MIDI CC (Ch 1, 0xB0)
struct ButtonMap {
    uint8_t byteOffset;
    uint8_t mask;
    uint8_t cc;
    int8_t  monitorDeck; // 0 = not monitor, 1 = Deck 1 Monitor, 2 = Deck 2 Monitor
};

static constexpr ButtonMap kButtons[] = {
    // Byte 1
    { 1, 0x01, 0x01, 0 }, // Deck 2 Mode Select (FX/Cue/Loop)
    { 1, 0x02, 0x02, 0 }, // Deck 2 Play/Pause
    { 1, 0x04, 0x03, 0 }, // Deck 2 Cue
    { 1, 0x08, 0x04, 0 }, // Deck 2 Auto Beat / Sync
    { 1, 0x10, 0x05, 0 }, // Deck 2 Track Prev
    { 1, 0x20, 0x06, 0 }, // Deck 2 Track Next
    { 1, 0x40, 0x07, 0 }, // Deck 1 Mode Select (FX/Cue/Loop)
    { 1, 0x80, 0x08, 0 }, // Deck 1 Play/Pause

    // Byte 2
    { 2, 0x01, 0x09, 0 }, // Deck 1 Cue
    { 2, 0x02, 0x0A, 0 }, // Deck 1 Auto Beat / Sync
    { 2, 0x04, 0x0B, 0 }, // Deck 1 Track Prev
    { 2, 0x08, 0x0C, 0 }, // Deck 1 Track Next
    { 2, 0x10, 0x0D, 0 }, // Deck 1 Button 3 (Loop)
    { 2, 0x20, 0x0E, 0 }, // Deck 1 Button 2 (Cue)
    { 2, 0x40, 0x0F, 0 }, // Deck 1 Button 1 (FX)
    { 2, 0x80, 0x10, 0 }, // Deck 2 Button 1 (FX)

    // Byte 3
    { 3, 0x01, 0x11, 0 }, // Deck 2 Button 2 (Cue)
    { 3, 0x02, 0x12, 0 }, // Deck 2 Button 3 (Loop)
    { 3, 0x04, 0x13, 0 }, // Deck 1 Pitch Bend +
    { 3, 0x08, 0x14, 0 }, // Deck 1 Pitch Bend -
    { 3, 0x10, 0x15, 1 }, // Deck 1 Monitor / PFL (also drives djay Pro CC 0x21 latch)
    { 3, 0x20, 0x16, 0 }, // Deck 1 Master Tempo / Beatlock
    { 3, 0x40, 0x17, 0 }, // Deck 2 Pitch Bend +
    { 3, 0x80, 0x18, 0 }, // Deck 2 Pitch Bend -

    // Byte 4
    { 4, 0x01, 0x19, 2 }, // Deck 2 Monitor / PFL (also drives djay Pro CC 0x22 latch)
    { 4, 0x02, 0x1A, 0 }, // Deck 2 Master Tempo / Beatlock
    { 4, 0x04, 0x1B, 0 }, // Deck 1 Load / Left Mouse
    { 4, 0x08, 0x1C, 0 }, // Deck 2 Load / Right Mouse
    { 4, 0x10, 0x1D, 0 }, // Deck 1 Source (auxiliary)
    { 4, 0x20, 0x1E, 0 }, // Deck 2 Source (auxiliary)
};

// Continuous analog controls (0..255 -> 0..127)
struct FaderMap {
    uint8_t byteOffset;
    uint8_t cc;
    bool    isJoystick;
};

static constexpr FaderMap kFaders[] = {
    {  5, 0x2B, false }, // Deck 2 EQ Low
    {  6, 0x2C, false }, // Deck 2 EQ Mid
    {  7, 0x2D, false }, // Deck 2 EQ High
    {  8, 0x2E, false }, // Deck 1 EQ Low
    {  9, 0x2F, false }, // Deck 1 EQ Mid
    { 10, 0x30, false }, // Deck 1 EQ High
    { 11, 0x31, false }, // Crossfader
    { 12, 0x32, false }, // Deck 1 Volume
    { 13, 0x33, false }, // Deck 2 Volume
    { 19, 0x38, true  }, // Joystick X
    { 20, 0x39, true  }, // Joystick Y
};

// Wrapping 8-bit relative rotary encoders -> 7-bit two's complement (0x01..0x3F / 0x7F..0x40)
struct EncoderMap {
    uint8_t byteOffset;
    uint8_t cc;
};

static constexpr EncoderMap kEncoders[] = {
    { 14, 0x34 }, // Deck 1 Pitch encoder
    { 15, 0x35 }, // Deck 2 Pitch encoder
    { 16, 0x36 }, // Deck 1 Jog wheel
    { 17, 0x37 }, // Deck 2 Jog wheel
};

struct LEDTarget {
    uint8_t byteIdx; // 0..2
    uint8_t mask;
    bool    valid;
};

// Maps MIDI CC (or Note) number -> HID output byte index & bitmask.
// Supports all 16 physical LEDs on the Hercules DJ Control MP3 (Mk1).
static LEDTarget LookupLED(uint8_t num) {
    switch (num) {
        // Deck 1
        case 0x08: return { 2, 0x02, true }; // Deck 1 Play
        case 0x09: return { 1, 0x08, true }; // Deck 1 Cue
        case 0x0A: return { 1, 0x10, true }; // Deck 1 Auto Beat / Sync
        case 0x0D: return { 1, 0x40, true }; // Deck 1 Loop Mode
        case 0x0E: return { 0, 0x80, true }; // Deck 1 Cue/Hotcue Mode
        case 0x0F: return { 0, 0x04, true }; // Deck 1 FX Mode
        case 0x16: return { 0, 0x01, true }; // Deck 1 Master Tempo / Beatlock
        case 0x7E: // Official Hercules MP3 PFL 1 LED
        case 0x15: // Alias: PFL 1 button CC
        case 0x21: // Alias: djay Pro monitorActive1 CC
            return { 1, 0x02, true };

        // Deck 2
        case 0x02: return { 2, 0x01, true }; // Deck 2 Play
        case 0x03: return { 0, 0x20, true }; // Deck 2 Cue
        case 0x04: return { 1, 0x20, true }; // Deck 2 Auto Beat / Sync
        case 0x10: return { 0, 0x08, true }; // Deck 2 FX Mode
        case 0x11: return { 0, 0x10, true }; // Deck 2 Cue/Hotcue Mode
        case 0x12: return { 1, 0x80, true }; // Deck 2 Loop Mode
        case 0x1A: return { 0, 0x02, true }; // Deck 2 Master Tempo / Beatlock
        case 0x7D: // Official Hercules MP3 PFL 2 LED
        case 0x19: // Alias: PFL 2 button CC
        case 0x22: // Alias: djay Pro monitorActive2 CC
            return { 1, 0x04, true };

        default:
            return { 0, 0, false };
    }
}

static inline uint8_t Scale8To7(uint8_t v) {
    // Maps 0->0, 128->64, 255->127 cleanly
    return static_cast<uint8_t>((static_cast<uint32_t>(v) * 127u + 127u) / 255u);
}

static inline uint8_t EncodeTwosComplement7(int delta) {
    if (delta > 63) delta = 63;
    if (delta < -63) delta = -63;
    return static_cast<uint8_t>(delta & 0x7F);
}

static CFDictionaryRef CreateHIDMatchDict(uint16_t vid, uint16_t pid, uint32_t usagePage, uint32_t usage) {
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 4,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (!dict) return nullptr;

    auto setInt = [&](CFStringRef key, int32_t value) {
        CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &value);
        if (num) {
            CFDictionarySetValue(dict, key, num);
            CFRelease(num);
        }
    };

    setInt(CFSTR(kIOHIDVendorIDKey), vid);
    setInt(CFSTR(kIOHIDProductIDKey), pid);
    setInt(CFSTR(kIOHIDDeviceUsagePageKey), static_cast<int32_t>(usagePage));
    setInt(CFSTR(kIOHIDDeviceUsageKey), static_cast<int32_t>(usage));
    return dict;
}

class HerculesMP3Driver {
public:
    MIDIDriverInterface* vtable; // MUST be first member for COM/CFPlugIn!

    HerculesMP3Driver();
    ~HerculesMP3Driver();

    // COM methods
    static HRESULT  StaticQueryInterface(void* obj, REFIID iid, LPVOID* ppv);
    static ULONG    StaticAddRef(void* obj);
    static ULONG    StaticRelease(void* obj);

    // MIDIDriverInterface v2 methods
    static OSStatus StaticFindDevices(MIDIDriverRef self, MIDIDeviceListRef devList);
    static OSStatus StaticStart(MIDIDriverRef self, MIDIDeviceListRef devList);
    static OSStatus StaticStop(MIDIDriverRef self);
    static OSStatus StaticConfigure(MIDIDriverRef self, MIDIDeviceRef device);
    static OSStatus StaticSend(MIDIDriverRef self, const MIDIPacketList* pktlist, void* destRefCon1, void* destRefCon2);
    static OSStatus StaticEnableSource(MIDIDriverRef self, MIDIEndpointRef src, Boolean enabled);
    static OSStatus StaticFlush(MIDIDriverRef self, MIDIEndpointRef dest, void* destRefCon1, void* destRefCon2);
    static OSStatus StaticMonitor(MIDIDriverRef self, MIDIEndpointRef dest, const MIDIPacketList* pktlist);

private:
    static HerculesMP3Driver* FromSelf(void* obj) {
        return reinterpret_cast<HerculesMP3Driver*>(obj);
    }

    // Lifecycle
    OSStatus Start(MIDIDeviceListRef devList);
    OSStatus Stop();
    void EnsureMIDIDevice(MIDIDeviceListRef devList);
    void ApplyDeviceProperties(MIDIDeviceRef device, MIDIEntityRef entity,
                               MIDIEndpointRef src, MIDIEndpointRef dst, bool online);
    void SetOnline(bool online);

    // HID callbacks (called on MIDIServer main runloop)
    static void HIDDeviceMatched(void* ctx, IOReturn result, void* sender, IOHIDDeviceRef device);
    static void HIDDeviceRemoved(void* ctx, IOReturn result, void* sender, IOHIDDeviceRef device);
    static void HIDInputReport(void* ctx, IOReturn result, void* sender,
                               IOHIDReportType type, uint32_t reportID,
                               uint8_t* report, CFIndex reportLength);

    void OnDeviceMatched(IOHIDDeviceRef device);
    void OnDeviceRemoved(IOHIDDeviceRef device);
    void OnInputReport(uint32_t reportID, const uint8_t* report, CFIndex reportLength);

    // MIDI emission (HID -> CoreMIDI)
    void EmitMIDICC(uint8_t cc, uint8_t value, MIDIPacketList* pktList, MIDIPacket*& curPkt, MIDITimeStamp ts,
                    uint8_t status = 0xB0);
    uint8_t EffectivePanelMode() const;
    bool    PanelAlive() const;
    void    SetLayerLED(int deck, uint8_t layer);
    void HandlePanelSysEx(const uint8_t* data, UInt16 len);

    // LED handling (CoreMIDI -> HID)
    void ProcessIncomingMIDIPacketList(const MIDIPacketList* pktlist);
    void ApplyMIDILEDMessage(uint8_t status, uint8_t d1, uint8_t d2);
    void ScheduleLEDFlush();
    void FlushLEDsOnQueue();
    void RunStartupSweep();

    std::atomic<ULONG> refCount_{1};
    CFUUIDRef          factoryID_{nullptr};

    // CoreMIDI objects (modified only on main runloop)
    bool            started_{false};
    MIDIDeviceRef   midiDevice_{0};
    MIDIEntityRef   midiEntity_{0};
    MIDIEndpointRef midiSource_{0};
    MIDIEndpointRef midiDest_{0};
    std::atomic<bool> sourceEnabled_{true};

    // HID state (managed on main runloop; hidDevice_ also read by LED queue under hidMutex_)
    CFRunLoopRef     mainRunLoop_{nullptr};
    IOHIDManagerRef  hidManager_{nullptr};
    IOHIDDeviceRef   hidDevice_{nullptr};
    uint8_t          inputReportBuf_[64]{};
    bool             useReportIDInOutput_{true};
    bool             hasPrevReport_{false};
    uint8_t          prevReport_[64]{};
    int16_t          lastFaderRaw_[sizeof(kFaders) / sizeof(kFaders[0])]{};
    uint8_t          lastFaderCC_[sizeof(kFaders) / sizeof(kFaders[0])]{};

    // Monitor (PFL) smart latch for djay Pro compatibility (CC 0x21 / 0x22)
    bool             monitorLatch_[2]{false, false};
    std::atomic<bool> hostDrivesPFLLED_[2]{false, false};

    // Control Panel companion state (written from CoreMIDI send thread, read on HID thread)
    std::atomic<uint8_t>  panelMode_{kPanelModeOff};
    std::atomic<uint64_t> panelLastSeenNs_{0};
    std::atomic<uint8_t>  panelFlags_{0};

    // Layer engine state (HID callback thread only)
    bool     layersActive_{false};
    uint8_t  layer_[2]{kLayerFX, kLayerFX};
    uint8_t  btnOutCC_[sizeof(kButtons) / sizeof(kButtons[0])]{};

    // LED state & background coalescing writer
    std::mutex       ledMutex_;
    std::mutex       hidMutex_;
    dispatch_queue_t ledQueue_{nullptr};
    dispatch_source_t blinkTimer_{nullptr};
    uint8_t          solidLEDs_[3]{0, 0, 0};
    uint8_t          lastSentLEDs_[3]{0xFF, 0xFF, 0xFF};
    bool             playBlinkEnabled_[2]{false, false};
    bool             blinkPhaseOn_{false};
    bool             ledFlushScheduled_{false};
    bool             ledForceSend_{false};
    uint64_t         lastLEDWriteNs_{0};

    // Static COM vtable
    static MIDIDriverInterface sVtable;
};

MIDIDriverInterface HerculesMP3Driver::sVtable = {
    nullptr, // _reserved
    HerculesMP3Driver::StaticQueryInterface,
    HerculesMP3Driver::StaticAddRef,
    HerculesMP3Driver::StaticRelease,
    HerculesMP3Driver::StaticFindDevices,
    HerculesMP3Driver::StaticStart,
    HerculesMP3Driver::StaticStop,
    HerculesMP3Driver::StaticConfigure,
    HerculesMP3Driver::StaticSend,
    HerculesMP3Driver::StaticEnableSource,
    HerculesMP3Driver::StaticFlush,
    HerculesMP3Driver::StaticMonitor,
    nullptr, // SendPackets (v3)
    nullptr  // MonitorEvents (v3)
};

HerculesMP3Driver::HerculesMP3Driver()
    : vtable(&sVtable)
{
    factoryID_ = GetFactoryUUID();
    if (factoryID_) {
        CFRetain(factoryID_);
        CFPlugInAddInstanceForFactory(factoryID_);
    }
    for (auto& v : lastFaderRaw_) v = -1;
    for (auto& v : lastFaderCC_)  v = 0xFF;

    ledQueue_ = dispatch_queue_create("io.github.m0nst3rkill.hercules-djcontrol-mp3.leds", DISPATCH_QUEUE_SERIAL);
    os_log_info(DriverLog(), "HerculesMP3Driver instance created");
}

HerculesMP3Driver::~HerculesMP3Driver() {
    Stop();
    if (ledQueue_) {
        dispatch_release(ledQueue_);
        ledQueue_ = nullptr;
    }
    if (factoryID_) {
        CFPlugInRemoveInstanceForFactory(factoryID_);
        CFRelease(factoryID_);
        factoryID_ = nullptr;
    }
    os_log_info(DriverLog(), "HerculesMP3Driver instance destroyed");
}

HRESULT HerculesMP3Driver::StaticQueryInterface(void* obj, REFIID iid, LPVOID* ppv) {
    if (!ppv) return E_POINTER;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(kCFAllocatorDefault, iid);
    if (!requested) {
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    bool match = CFEqual(requested, IUnknownUUID) ||
                 CFEqual(requested, kMIDIDriverInterface2ID) ||
                 CFEqual(requested, kMIDIDriverInterfaceID);
    CFRelease(requested);

    if (match) {
        StaticAddRef(obj);
        *ppv = obj;
        return S_OK;
    }

    *ppv = nullptr;
    return E_NOINTERFACE;
}

ULONG HerculesMP3Driver::StaticAddRef(void* obj) {
    auto* self = FromSelf(obj);
    return ++self->refCount_;
}

ULONG HerculesMP3Driver::StaticRelease(void* obj) {
    auto* self = FromSelf(obj);
    ULONG remaining = --self->refCount_;
    if (remaining == 0) {
        delete self;
    }
    return remaining;
}

OSStatus HerculesMP3Driver::StaticFindDevices(MIDIDriverRef /*self*/, MIDIDeviceListRef /*devList*/) {
    // Version 2 driver manages devices dynamically in Start() and IOKit callbacks.
    return noErr;
}

OSStatus HerculesMP3Driver::StaticStart(MIDIDriverRef self, MIDIDeviceListRef devList) {
    return FromSelf(self)->Start(devList);
}

OSStatus HerculesMP3Driver::StaticStop(MIDIDriverRef self) {
    return FromSelf(self)->Stop();
}

OSStatus HerculesMP3Driver::StaticConfigure(MIDIDriverRef /*self*/, MIDIDeviceRef /*device*/) {
    return noErr;
}

OSStatus HerculesMP3Driver::StaticSend(MIDIDriverRef self, const MIDIPacketList* pktlist,
                                       void* /*destRefCon1*/, void* /*destRefCon2*/) {
    if (pktlist) {
        FromSelf(self)->ProcessIncomingMIDIPacketList(pktlist);
    }
    return noErr;
}

OSStatus HerculesMP3Driver::StaticEnableSource(MIDIDriverRef self, MIDIEndpointRef /*src*/, Boolean enabled) {
    auto* drv = FromSelf(self);
    drv->sourceEnabled_.store(enabled != 0, std::memory_order_relaxed);
    os_log_debug(DriverLog(), "EnableSource: %{public}d", enabled ? 1 : 0);
    return noErr;
}

OSStatus HerculesMP3Driver::StaticFlush(MIDIDriverRef /*self*/, MIDIEndpointRef /*dest*/,
                                        void* /*destRefCon1*/, void* /*destRefCon2*/) {
    return noErr;
}

OSStatus HerculesMP3Driver::StaticMonitor(MIDIDriverRef /*self*/, MIDIEndpointRef /*dest*/,
                                          const MIDIPacketList* /*pktlist*/) {
    return noErr;
}

void HerculesMP3Driver::ApplyDeviceProperties(MIDIDeviceRef device, MIDIEntityRef entity,
                                              MIDIEndpointRef src, MIDIEndpointRef dst, bool online) {
    if (device) {
        MIDIObjectSetStringProperty(device, kMIDIPropertyName, CFSTR("DJ Control MP3"));
        MIDIObjectSetStringProperty(device, kMIDIPropertyManufacturer, CFSTR("Hercules"));
        MIDIObjectSetStringProperty(device, kMIDIPropertyModel, CFSTR("DJ Control MP3"));
        MIDIObjectSetIntegerProperty(device, CFSTR("USBVendorProduct"), kHerculesUSBVendorProduct);
        MIDIObjectSetIntegerProperty(device, kMIDIPropertyDriverVersion, 110);
        MIDIObjectSetIntegerProperty(device, kMIDIPropertyOffline, online ? 0 : 1);

        SInt32 existingUID = 0;
        if (MIDIObjectGetIntegerProperty(device, kMIDIPropertyUniqueID, &existingUID) != noErr || existingUID == 0) {
            MIDIObjectSetIntegerProperty(device, kMIDIPropertyUniqueID, kDeviceUniqueID);
        }
    }
    if (entity) {
        MIDIObjectSetStringProperty(entity, kMIDIPropertyName, CFSTR("Port 1"));
        MIDIObjectSetIntegerProperty(entity, kMIDIPropertyOffline, online ? 0 : 1);
    }
    if (src) {
        // CoreMIDI combines Device ("DJ Control MP3") + Endpoint ("Port 1")
        // into kMIDIPropertyDisplayName = "DJ Control MP3 Port 1" (exact match for djay Pro!)
        MIDIObjectSetStringProperty(src, kMIDIPropertyName, CFSTR("Port 1"));
        MIDIObjectSetIntegerProperty(src, kMIDIPropertyOffline, online ? 0 : 1);
        SInt32 existingUID = 0;
        if (MIDIObjectGetIntegerProperty(src, kMIDIPropertyUniqueID, &existingUID) != noErr || existingUID == 0) {
            MIDIObjectSetIntegerProperty(src, kMIDIPropertyUniqueID, kSourceUniqueID);
        }
    }
    if (dst) {
        MIDIObjectSetStringProperty(dst, kMIDIPropertyName, CFSTR("Port 1"));
        MIDIObjectSetIntegerProperty(dst, kMIDIPropertyOffline, online ? 0 : 1);
        SInt32 existingUID = 0;
        if (MIDIObjectGetIntegerProperty(dst, kMIDIPropertyUniqueID, &existingUID) != noErr || existingUID == 0) {
            MIDIObjectSetIntegerProperty(dst, kMIDIPropertyUniqueID, kDestUniqueID);
        }
        MIDIEndpointSetRefCons(dst, this, nullptr);
    }
}

void HerculesMP3Driver::EnsureMIDIDevice(MIDIDeviceListRef devList) {
    ItemCount count = devList ? MIDIDeviceListGetNumberOfDevices(devList) : 0;
    os_log_info(DriverLog(), "EnsureMIDIDevice: existing persisted devices = %lu", static_cast<unsigned long>(count));

    if (count > 0) {
        midiDevice_ = MIDIDeviceListGetDevice(devList, 0);
        // Mark any stray duplicate devices offline
        for (ItemCount i = 1; i < count; ++i) {
            MIDIDeviceRef extra = MIDIDeviceListGetDevice(devList, i);
            MIDIObjectSetIntegerProperty(extra, kMIDIPropertyOffline, 1);
        }

        if (MIDIDeviceGetNumberOfEntities(midiDevice_) == 0) {
            MIDIDeviceAddEntity(midiDevice_, CFSTR("Port 1"), false, 1, 1, &midiEntity_);
        } else {
            midiEntity_ = MIDIDeviceGetEntity(midiDevice_, 0);
        }
        midiSource_ = MIDIEntityGetSource(midiEntity_, 0);
        midiDest_   = MIDIEntityGetDestination(midiEntity_, 0);

        if (!midiSource_ || !midiDest_) {
            MIDIDeviceRemoveEntity(midiDevice_, midiEntity_);
            MIDIDeviceAddEntity(midiDevice_, CFSTR("Port 1"), false, 1, 1, &midiEntity_);
            midiSource_ = MIDIEntityGetSource(midiEntity_, 0);
            midiDest_   = MIDIEntityGetDestination(midiEntity_, 0);
        }
        ApplyDeviceProperties(midiDevice_, midiEntity_, midiSource_, midiDest_, false);
    } else {
        OSStatus st = MIDIDeviceCreate(
            reinterpret_cast<MIDIDriverRef>(this),
            CFSTR("DJ Control MP3"),
            CFSTR("Hercules"),
            CFSTR("DJ Control MP3"),
            &midiDevice_);
        if (st != noErr) {
            os_log_error(DriverLog(), "MIDIDeviceCreate failed: %d", static_cast<int>(st));
            return;
        }
        st = MIDIDeviceAddEntity(midiDevice_, CFSTR("Port 1"), false, 1, 1, &midiEntity_);
        if (st != noErr) {
            os_log_error(DriverLog(), "MIDIDeviceAddEntity failed: %d", static_cast<int>(st));
            return;
        }
        midiSource_ = MIDIEntityGetSource(midiEntity_, 0);
        midiDest_   = MIDIEntityGetDestination(midiEntity_, 0);
        ApplyDeviceProperties(midiDevice_, midiEntity_, midiSource_, midiDest_, false);

        st = MIDISetupAddDevice(midiDevice_);
        if (st != noErr) {
            os_log_error(DriverLog(), "MIDISetupAddDevice failed: %d", static_cast<int>(st));
        }
    }

    os_log_info(DriverLog(), "CoreMIDI device ready: dev=%u ent=%u src=%u dst=%u",
                midiDevice_, midiEntity_, midiSource_, midiDest_);
}

void HerculesMP3Driver::SetOnline(bool online) {
    ApplyDeviceProperties(midiDevice_, midiEntity_, midiSource_, midiDest_, online);
    os_log_info(DriverLog(), "Hercules DJ Control MP3 is now %{public}s", online ? "ONLINE" : "OFFLINE");
}

OSStatus HerculesMP3Driver::Start(MIDIDeviceListRef devList) {
    if (started_) return noErr;
    started_ = true;
    os_log_info(DriverLog(), "HerculesMP3Driver::Start()");
    mainRunLoop_ = CFRunLoopGetCurrent();

    EnsureMIDIDevice(devList);

    // Start 350ms software blink timer on ledQueue_
    if (!blinkTimer_ && ledQueue_) {
        blinkTimer_ = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, ledQueue_);
        if (blinkTimer_) {
            dispatch_source_set_timer(
                blinkTimer_,
                dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC),
                350 * NSEC_PER_MSEC,
                25 * NSEC_PER_MSEC);
            dispatch_source_set_event_handler(blinkTimer_, ^{
                bool needFlush = false;
                {
                    std::lock_guard<std::mutex> lock(ledMutex_);
                    if (playBlinkEnabled_[0] || playBlinkEnabled_[1]) {
                        blinkPhaseOn_ = !blinkPhaseOn_;
                        needFlush = true;
                    }
                }
                if (needFlush) {
                    FlushLEDsOnQueue();
                }
            });
            dispatch_resume(blinkTimer_);
        }
    }

    // Set up IOHIDManager matching ONLY the DJ control interface (Joystick UsagePage=1, Usage=4)
    hidManager_ = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    if (!hidManager_) {
        os_log_error(DriverLog(), "IOHIDManagerCreate failed");
        return kIOReturnNoMemory;
    }

    CFDictionaryRef match1 = CreateHIDMatchDict(kHerculesVendorID, kHerculesMP3Mk1PID,
                                                kHIDPage_GenericDesktop, kHIDUsage_GD_Joystick);
    CFDictionaryRef match2 = CreateHIDMatchDict(kHerculesVendorID, kHerculesMP3Mk1AltPID,
                                                kHIDPage_GenericDesktop, kHIDUsage_GD_Joystick);
    const void* matches[2] = { match1, match2 };
    CFArrayRef matchArray = CFArrayCreate(kCFAllocatorDefault, matches, 2, &kCFTypeArrayCallBacks);
    IOHIDManagerSetDeviceMatchingMultiple(hidManager_, matchArray);
    if (matchArray) CFRelease(matchArray);
    if (match1) CFRelease(match1);
    if (match2) CFRelease(match2);

    IOHIDManagerRegisterDeviceMatchingCallback(hidManager_, HIDDeviceMatched, this);
    IOHIDManagerRegisterDeviceRemovalCallback(hidManager_, HIDDeviceRemoved, this);
    IOHIDManagerScheduleWithRunLoop(hidManager_, mainRunLoop_, kCFRunLoopDefaultMode);

    IOReturn ret = IOHIDManagerOpen(hidManager_, kIOHIDOptionsTypeNone);
    if (ret != kIOReturnSuccess) {
        os_log_error(DriverLog(), "IOHIDManagerOpen failed: 0x%x", ret);
    } else {
        os_log_info(DriverLog(), "IOHIDManagerOpen succeeded — watching for Hercules DJ Control MP3 (0x06F8:0xD001)");
    }

    return noErr;
}

OSStatus HerculesMP3Driver::Stop() {
    if (!started_) return noErr;
    started_ = false;
    os_log_info(DriverLog(), "HerculesMP3Driver::Stop()");

    if (blinkTimer_) {
        dispatch_source_cancel(blinkTimer_);
        dispatch_release(blinkTimer_);
        blinkTimer_ = nullptr;
    }

    {
        std::lock_guard<std::mutex> hlock(hidMutex_);
        if (hidDevice_) {
            // Turn off all LEDs cleanly on shutdown
            uint8_t offBuf[4] = { kOutputReportID, 0x00, 0x00, 0x00 };
            if (useReportIDInOutput_) {
                IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, kOutputReportID, offBuf, 4);
            } else {
                IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, 0, offBuf + 1, 3);
            }
            IOHIDDeviceRegisterInputReportCallback(hidDevice_, inputReportBuf_, sizeof(inputReportBuf_), nullptr, nullptr);
            IOHIDDeviceClose(hidDevice_, kIOHIDOptionsTypeNone);
            CFRelease(hidDevice_);
            hidDevice_ = nullptr;
        }
    }

    if (hidManager_) {
        if (mainRunLoop_) {
            IOHIDManagerUnscheduleFromRunLoop(hidManager_, mainRunLoop_, kCFRunLoopDefaultMode);
        }
        IOHIDManagerClose(hidManager_, kIOHIDOptionsTypeNone);
        CFRelease(hidManager_);
        hidManager_ = nullptr;
    }

    if (midiDevice_) {
        SetOnline(false);
    }
    return noErr;
}

void HerculesMP3Driver::HIDDeviceMatched(void* ctx, IOReturn /*result*/, void* /*sender*/, IOHIDDeviceRef device) {
    reinterpret_cast<HerculesMP3Driver*>(ctx)->OnDeviceMatched(device);
}

void HerculesMP3Driver::HIDDeviceRemoved(void* ctx, IOReturn /*result*/, void* /*sender*/, IOHIDDeviceRef device) {
    reinterpret_cast<HerculesMP3Driver*>(ctx)->OnDeviceRemoved(device);
}

void HerculesMP3Driver::HIDInputReport(void* ctx, IOReturn result, void* /*sender*/,
                                       IOHIDReportType /*type*/, uint32_t reportID,
                                       uint8_t* report, CFIndex reportLength) {
    if (result != kIOReturnSuccess || !report || reportLength <= 0) return;
    reinterpret_cast<HerculesMP3Driver*>(ctx)->OnInputReport(reportID, report, reportLength);
}

void HerculesMP3Driver::OnDeviceMatched(IOHIDDeviceRef device) {
    if (!device) return;

    // Log matched interface details
    int32_t pid = 0, maxIn = 0, maxOut = 0;
    if (CFTypeRef v = IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductIDKey));
        v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        CFNumberGetValue(static_cast<CFNumberRef>(v), kCFNumberSInt32Type, &pid);
    }
    if (CFTypeRef v = IOHIDDeviceGetProperty(device, CFSTR(kIOHIDMaxInputReportSizeKey));
        v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        CFNumberGetValue(static_cast<CFNumberRef>(v), kCFNumberSInt32Type, &maxIn);
    }
    if (CFTypeRef v = IOHIDDeviceGetProperty(device, CFSTR(kIOHIDMaxOutputReportSizeKey));
        v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        CFNumberGetValue(static_cast<CFNumberRef>(v), kCFNumberSInt32Type, &maxOut);
    }

    os_log_info(DriverLog(), "HID device matched: PID=0x%04x maxIn=%d maxOut=%d", pid, maxIn, maxOut);

    {
        std::lock_guard<std::mutex> hlock(hidMutex_);
        if (hidDevice_) {
            if (hidDevice_ == device) return;
            IOHIDDeviceRegisterInputReportCallback(hidDevice_, inputReportBuf_, sizeof(inputReportBuf_), nullptr, nullptr);
            IOHIDDeviceClose(hidDevice_, kIOHIDOptionsTypeNone);
            CFRelease(hidDevice_);
            hidDevice_ = nullptr;
        }

        IOReturn openRet = IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone);
        if (openRet != kIOReturnSuccess) {
            os_log_error(DriverLog(), "IOHIDDeviceOpen failed: 0x%x", openRet);
            return;
        }

        CFRetain(device);
        hidDevice_ = device;
        // Report ID 0x01 + 3 payload bytes = 4 bytes (matches Mixxx & hidapi)
        useReportIDInOutput_ = (maxOut != 3);
    }

    // Reset input tracking state
    hasPrevReport_ = false;
    std::memset(prevReport_, 0, sizeof(prevReport_));
    for (auto& v : lastFaderRaw_) v = -1;
    for (auto& v : lastFaderCC_)  v = 0xFF;
    monitorLatch_[0] = false;
    monitorLatch_[1] = false;
    hostDrivesPFLLED_[0].store(false, std::memory_order_relaxed);
    hostDrivesPFLLED_[1].store(false, std::memory_order_relaxed);

    {
        std::lock_guard<std::mutex> llock(ledMutex_);
        solidLEDs_[0] = solidLEDs_[1] = solidLEDs_[2] = 0;
        playBlinkEnabled_[0] = playBlinkEnabled_[1] = false;
        lastSentLEDs_[0] = lastSentLEDs_[1] = lastSentLEDs_[2] = 0xFF;
    }

    CFIndex regLen = (maxIn > 0 && maxIn <= static_cast<int32_t>(sizeof(inputReportBuf_)))
                     ? maxIn
                     : static_cast<CFIndex>(sizeof(inputReportBuf_));
    IOHIDDeviceRegisterInputReportCallback(
        device, inputReportBuf_, regLen, HIDInputReport, this);

    SetOnline(true);

    // Quick confirmation LED flash so the user immediately sees the controller is active
    RunStartupSweep();
}

void HerculesMP3Driver::OnDeviceRemoved(IOHIDDeviceRef device) {
    os_log_info(DriverLog(), "HID device removed");
    bool wasCurrent = false;
    {
        std::lock_guard<std::mutex> hlock(hidMutex_);
        if (hidDevice_ && hidDevice_ == device) {
            IOHIDDeviceRegisterInputReportCallback(hidDevice_, inputReportBuf_, sizeof(inputReportBuf_), nullptr, nullptr);
            CFRelease(hidDevice_);
            hidDevice_ = nullptr;
            wasCurrent = true;
        }
    }
    if (wasCurrent) {
        hasPrevReport_ = false;
        SetOnline(false);
    }
}

void HerculesMP3Driver::EmitMIDICC(uint8_t cc, uint8_t value,
                                   MIDIPacketList* pktList, MIDIPacket*& curPkt, MIDITimeStamp ts,
                                   uint8_t status) {
    if (!curPkt) return;
    uint8_t msg[3] = { status, cc, value };
    curPkt = MIDIPacketListAdd(pktList, 2048, curPkt, ts, 3, msg);
}

bool HerculesMP3Driver::PanelAlive() const {
    uint64_t seen = panelLastSeenNs_.load(std::memory_order_relaxed);
    if (seen == 0) return false;
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - seen <= kPanelHeartbeatTimeoutNs;
}

void HerculesMP3Driver::SetLayerLED(int deck, uint8_t layer) {
    static const uint8_t kModeLEDCC[2][3] = { { 0x0F, 0x0E, 0x0D }, { 0x10, 0x11, 0x12 } };
    {
        std::lock_guard<std::mutex> lock(ledMutex_);
        for (uint8_t l = 0; l < 3; ++l) {
            LEDTarget t = LookupLED(kModeLEDCC[deck][l]);
            if (!t.valid) continue;
            if (l == layer) solidLEDs_[t.byteIdx] |= t.mask;
            else            solidLEDs_[t.byteIdx] &= static_cast<uint8_t>(~t.mask);
        }
    }
    ScheduleLEDFlush();
}

uint8_t HerculesMP3Driver::EffectivePanelMode() const {
    if (!PanelAlive()) return kPanelModeOff;
    uint8_t mode = panelMode_.load(std::memory_order_relaxed);
    return mode <= kPanelModeLibrary ? mode : kPanelModeOff;
}

void HerculesMP3Driver::HandlePanelSysEx(const uint8_t* data, UInt16 len) {
    // data = F0 7D 48 44 4A 01 <mode> F7?   (F7 may be absent if split)
    static const uint8_t kHeader[] = { 0xF0, 0x7D, 'H', 'D', 'J', 0x01 };
    if (len < sizeof(kHeader) + 1) return;
    if (std::memcmp(data, kHeader, sizeof(kHeader)) != 0) return;
    uint8_t mode = data[sizeof(kHeader)];
    if (mode > kPanelModeLibrary) mode = kPanelModeOff;
    // Optional flags byte (older panels omit it): bit 0 = Cue/Loop layers
    uint8_t flags = (len >= sizeof(kHeader) + 2) ? (data[sizeof(kHeader) + 1] & 0x7F) : 0;
    panelFlags_.store(flags, std::memory_order_relaxed);
    uint8_t old = panelMode_.exchange(mode, std::memory_order_relaxed);
    bool wasAlive = panelLastSeenNs_.load(std::memory_order_relaxed) != 0;
    panelLastSeenNs_.store(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), std::memory_order_relaxed);
    if (old != mode || !wasAlive) {
        os_log_info(DriverLog(), "Control Panel mode = %u flags = 0x%02x", mode, flags);
    }
}

void HerculesMP3Driver::OnInputReport(uint32_t reportID, const uint8_t* report, CFIndex reportLength) {
    // Normalize report buffer so buf[0] == 0x01 (Report ID), matching Mixxx HID byte offsets 1..20.
    uint8_t norm[64];
    CFIndex len = 0;

    if (reportID == kInputReportID && report[0] != kInputReportID) {
        if (reportLength + 1 > static_cast<CFIndex>(sizeof(norm))) return;
        norm[0] = kInputReportID;
        std::memcpy(norm + 1, report, static_cast<size_t>(reportLength));
        len = reportLength + 1;
    } else {
        if (report[0] != kInputReportID) return;
        if (reportLength > static_cast<CFIndex>(sizeof(norm))) return;
        std::memcpy(norm, report, static_cast<size_t>(reportLength));
        len = reportLength;
    }

    if (len < 18) return;

    if (!hasPrevReport_) {
        std::memcpy(prevReport_, norm, static_cast<size_t>(len));
        for (size_t i = 0; i < sizeof(kFaders) / sizeof(kFaders[0]); ++i) {
            if (kFaders[i].byteOffset < len) {
                lastFaderRaw_[i] = norm[kFaders[i].byteOffset];
                lastFaderCC_[i]  = Scale8To7(norm[kFaders[i].byteOffset]);
            }
        }
        hasPrevReport_ = true;
        return;
    }

    uint8_t pktBuf[2048];
    auto* pktList = reinterpret_cast<MIDIPacketList*>(pktBuf);
    MIDIPacket* curPkt = MIDIPacketListInit(pktList);
    MIDITimeStamp ts = mach_absolute_time();
    bool hasEvents = false;

    // Control Panel routing: in Mouse mode LOAD A/B become clicks, and in Mouse/Library mode
    // the joystick drives the pointer / library. Those controls are sent to the panel on
    // channel 16 and withheld from the DJ app on channel 1.
    const uint8_t panelMode = EffectivePanelMode();
    const bool panelOwnsLoad     = (panelMode == kPanelModeMouse);
    const bool panelOwnsJoystick = (panelMode != kPanelModeOff);

    // Cue/Loop layers (driver-side), only while the Control Panel asks for them
    const bool layersOn = PanelAlive() && (panelFlags_.load(std::memory_order_relaxed) & kPanelFlagLayers);
    if (layersOn != layersActive_) {
        layersActive_ = layersOn;
        layer_[0] = layer_[1] = kLayerFX;
        if (layersOn) { SetLayerLED(0, kLayerFX); SetLayerLED(1, kLayerFX); }
    }

    // 1. Buttons -> CC 0x7F (press) / 0x00 (release)
    constexpr size_t kNumButtons = sizeof(kButtons) / sizeof(kButtons[0]);
    for (size_t bi = 0; bi < kNumButtons; ++bi) {
        const auto& btn = kButtons[bi];
        if (btn.byteOffset >= len) continue;
        bool oldPressed = (prevReport_[btn.byteOffset] & btn.mask) != 0;
        bool newPressed = (norm[btn.byteOffset] & btn.mask) != 0;
        if (newPressed != oldPressed) {
            const bool toPanel = panelOwnsLoad && (btn.cc == kCCLoadDeck1 || btn.cc == kCCLoadDeck2);

            // Layer handling: Mode Select cycles FX -> Cue -> Loop; buttons 1-3 are re-numbered
            // while the Cue / Loop layer is active. Release always repeats the press's CC.
            uint8_t outCC = btn.cc;
            if (!newPressed) {
                outCC = btnOutCC_[bi] ? btnOutCC_[bi] : btn.cc;
            } else if (layersOn) {
                int deck = -1, idx = -1;
                switch (btn.cc) {
                    case 0x07: layer_[0] = (layer_[0] + 1) % 3; SetLayerLED(0, layer_[0]); break;
                    case 0x01: layer_[1] = (layer_[1] + 1) % 3; SetLayerLED(1, layer_[1]); break;
                    case 0x0F: deck = 0; idx = 0; break;
                    case 0x0E: deck = 0; idx = 1; break;
                    case 0x0D: deck = 0; idx = 2; break;
                    case 0x10: deck = 1; idx = 0; break;
                    case 0x11: deck = 1; idx = 1; break;
                    case 0x12: deck = 1; idx = 2; break;
                    default: break;
                }
                if (deck >= 0 && layer_[deck] != kLayerFX) {
                    outCC = static_cast<uint8_t>((layer_[deck] == kLayerLoop ? 0x43 : 0x40) + deck * 8 + idx);
                }
            }
            if (newPressed) btnOutCC_[bi] = outCC;

            EmitMIDICC(outCC, newPressed ? 0x7F : 0x00, pktList, curPkt, ts,
                       toPanel ? kPanelStatusCh16 : 0xB0);
            hasEvents = true;

            // Smart Monitor / PFL compatibility for djay Pro (which expects held CC 33/34)
            if (btn.monitorDeck != 0 && newPressed) {
                int idx = btn.monitorDeck - 1;
                monitorLatch_[idx] = !monitorLatch_[idx];
                uint8_t djayCC = (idx == 0) ? 0x21 : 0x22;
                EmitMIDICC(djayCC, monitorLatch_[idx] ? 0x7F : 0x00, pktList, curPkt, ts);

                // If host app (like djay Pro) does not drive the PFL LED directly, mirror latch to hardware LED
                if (!hostDrivesPFLLED_[idx].load(std::memory_order_relaxed)) {
                    uint8_t mask = (idx == 0) ? 0x02 : 0x04;
                    {
                        std::lock_guard<std::mutex> lock(ledMutex_);
                        if (monitorLatch_[idx]) solidLEDs_[1] |= mask;
                        else                    solidLEDs_[1] &= static_cast<uint8_t>(~mask);
                    }
                    ScheduleLEDFlush();
                }
            }
        }
    }

    // 2. Continuous faders, EQ knobs, and joystick -> CC 0..127 (with 1-LSB pot jitter filter)
    constexpr size_t kNumFaders = sizeof(kFaders) / sizeof(kFaders[0]);
    for (size_t i = 0; i < kNumFaders; ++i) {
        const auto& f = kFaders[i];
        if (f.byteOffset >= len) continue;
        uint8_t raw = norm[f.byteOffset];

        if (f.isJoystick) {
            // Center deadzone around 128 so resting mini-joystick never spams MIDI
            if (raw >= 118 && raw <= 138) raw = 128;
        }

        int diff = std::abs(static_cast<int>(raw) - static_cast<int>(lastFaderRaw_[i]));
        if (lastFaderRaw_[i] >= 0 && diff < 2 && raw != 0 && raw != 255) {
            continue;
        }

        uint8_t ccVal = Scale8To7(raw);
        if (ccVal != lastFaderCC_[i]) {
            lastFaderRaw_[i] = raw;
            lastFaderCC_[i]  = ccVal;
            EmitMIDICC(f.cc, ccVal, pktList, curPkt, ts,
                       (f.isJoystick && panelOwnsJoystick) ? kPanelStatusCh16 : 0xB0);
            hasEvents = true;
        }
    }

    // 3. Jog wheels & pitch encoders -> Relative 7-bit two's complement CC
    for (const auto& enc : kEncoders) {
        if (enc.byteOffset >= len) continue;
        uint8_t cur = norm[enc.byteOffset];
        uint8_t prv = prevReport_[enc.byteOffset];
        if (cur != prv) {
            int delta = static_cast<int>(static_cast<int8_t>(cur - prv));
            if (delta != 0) {
                EmitMIDICC(enc.cc, EncodeTwosComplement7(delta), pktList, curPkt, ts);
                hasEvents = true;
            }
        }
    }

    std::memcpy(prevReport_, norm, static_cast<size_t>(len));

    if (hasEvents && midiSource_ && sourceEnabled_.load(std::memory_order_relaxed)) {
        MIDIReceived(midiSource_, pktList);
    }
}

void HerculesMP3Driver::ProcessIncomingMIDIPacketList(const MIDIPacketList* pktlist) {
    if (!pktlist) return;

    bool changed = false;
    const MIDIPacket* pkt = &pktlist->packet[0];

    {
        std::lock_guard<std::mutex> lock(ledMutex_);
        for (UInt32 i = 0; i < pktlist->numPackets; ++i) {
            const uint8_t* data = pkt->data;
            UInt16 len = pkt->length;
            uint8_t runningStatus = 0;

            UInt16 idx = 0;
            while (idx < len) {
                uint8_t b = data[idx];
                if (b >= 0xF8) {
                    // System Real-Time message (1 byte)
                    idx++;
                    continue;
                }
                if (b == 0xF0) {
                    // SysEx: handle our private Control Panel message, skip everything else
                    UInt16 start = idx;
                    idx++;
                    while (idx < len && data[idx] != 0xF7) idx++;
                    HandlePanelSysEx(data + start, static_cast<UInt16>(idx - start));
                    if (idx < len) idx++;
                    runningStatus = 0;
                    continue;
                }
                if (b & 0x80) {
                    runningStatus = b;
                    idx++;
                }
                if (runningStatus == 0) {
                    idx++;
                    continue;
                }

                uint8_t type = runningStatus & 0xF0;
                if (type == 0xC0 || type == 0xD0) {
                    idx += 1;
                } else if (type == 0x80 || type == 0x90 || type == 0xA0 || type == 0xB0 || type == 0xE0) {
                    if (idx + 1 < len) {
                        uint8_t d1 = data[idx];
                        uint8_t d2 = data[idx + 1];
                        ApplyMIDILEDMessage(runningStatus, d1, d2);
                        changed = true;
                    }
                    idx += 2;
                } else if (runningStatus == 0xF1 || runningStatus == 0xF3) {
                    idx += 1;
                } else if (runningStatus == 0xF2) {
                    idx += 2;
                } else {
                    idx += 1;
                }
            }
            pkt = MIDIPacketNext(pkt);
        }
    }

    if (changed) {
        ScheduleLEDFlush();
    }
}

void HerculesMP3Driver::ApplyMIDILEDMessage(uint8_t status, uint8_t d1, uint8_t d2) {
    // Expect called under ledMutex_
    uint8_t type = status & 0xF0;
    uint8_t ch   = status & 0x0F;
    if (ch != 0) return; // Official Hercules DJ Control MP3 uses MIDI Channel 1

    bool isCC   = (type == 0xB0);
    bool isNote = (type == 0x90 || type == 0x80);
    if (!isCC && !isNote) return;

    bool on = (type == 0x80) ? false : (d2 > 0);

    // Special All-LEDs-Off reset (CC 0x7F = 0)
    if (isCC && d1 == 0x7F && !on) {
        solidLEDs_[0] = solidLEDs_[1] = solidLEDs_[2] = 0;
        playBlinkEnabled_[0] = playBlinkEnabled_[1] = false;
        ledForceSend_ = true;
        return;
    }

    // Play Blink CCs from official Hercules spec (0x00 = Deck 1 blink, 0x05 = Deck 2 blink)
    if (d1 == 0x00) {
        playBlinkEnabled_[0] = on;
        if (on) blinkPhaseOn_ = true;
        return;
    }
    if (d1 == 0x05) {
        playBlinkEnabled_[1] = on;
        if (on) blinkPhaseOn_ = true;
        return;
    }

    // Solid Play LED clears software blink for that deck
    if (d1 == 0x08) playBlinkEnabled_[0] = false;
    if (d1 == 0x02) playBlinkEnabled_[1] = false;

    // Track if host software explicitly drives PFL LEDs
    if (d1 == 0x7E || d1 == 0x15 || d1 == 0x21) {
        hostDrivesPFLLED_[0].store(true, std::memory_order_relaxed);
        monitorLatch_[0] = on;
    } else if (d1 == 0x7D || d1 == 0x19 || d1 == 0x22) {
        hostDrivesPFLLED_[1].store(true, std::memory_order_relaxed);
        monitorLatch_[1] = on;
    }

    LEDTarget target = LookupLED(d1);
    if (!target.valid) return;

    if (on) {
        solidLEDs_[target.byteIdx] |= target.mask;
    } else {
        solidLEDs_[target.byteIdx] &= static_cast<uint8_t>(~target.mask);
    }
}

void HerculesMP3Driver::ScheduleLEDFlush() {
    if (!ledQueue_) return;

    bool shouldDispatch = false;
    {
        std::lock_guard<std::mutex> lock(ledMutex_);
        if (!ledFlushScheduled_) {
            ledFlushScheduled_ = true;
            shouldDispatch = true;
        }
    }

    if (shouldDispatch) {
        dispatch_async(ledQueue_, ^{
            FlushLEDsOnQueue();
        });
    }
}

void HerculesMP3Driver::FlushLEDsOnQueue() {
    uint8_t out[3];
    bool force = false;

    {
        std::lock_guard<std::mutex> lock(ledMutex_);
        ledFlushScheduled_ = false;
        out[0] = solidLEDs_[0];
        out[1] = solidLEDs_[1];
        out[2] = solidLEDs_[2];

        if (playBlinkEnabled_[0]) {
            if (blinkPhaseOn_) out[2] |= 0x02;
            else               out[2] &= static_cast<uint8_t>(~0x02);
        }
        if (playBlinkEnabled_[1]) {
            if (blinkPhaseOn_) out[2] |= 0x01;
            else               out[2] &= static_cast<uint8_t>(~0x01);
        }

        force = ledForceSend_;
        ledForceSend_ = false;

        if (!force &&
            out[0] == lastSentLEDs_[0] &&
            out[1] == lastSentLEDs_[1] &&
            out[2] == lastSentLEDs_[2]) {
            return;
        }
    }

    // Pace HID output reports to >= 8ms so legacy USB 1.1 firmware never drops frames
    uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    constexpr uint64_t kMinIntervalNs = 8ull * 1000ull * 1000ull;
    if (lastLEDWriteNs_ != 0 && nowNs - lastLEDWriteNs_ < kMinIntervalNs) {
        uint64_t waitNs = kMinIntervalNs - (nowNs - lastLEDWriteNs_);
        struct timespec ts { 0, static_cast<long>(waitNs) };
        nanosleep(&ts, nullptr);
        // Re-snapshot latest LED state in case newer MIDI messages arrived during the tiny wait
        std::lock_guard<std::mutex> lock(ledMutex_);
        out[0] = solidLEDs_[0];
        out[1] = solidLEDs_[1];
        out[2] = solidLEDs_[2];
        if (playBlinkEnabled_[0]) {
            if (blinkPhaseOn_) out[2] |= 0x02;
            else               out[2] &= static_cast<uint8_t>(~0x02);
        }
        if (playBlinkEnabled_[1]) {
            if (blinkPhaseOn_) out[2] |= 0x01;
            else               out[2] &= static_cast<uint8_t>(~0x01);
        }
    }

    IOReturn ret = kIOReturnNotOpen;
    {
        std::lock_guard<std::mutex> hlock(hidMutex_);
        if (hidDevice_) {
            uint8_t report[4] = { kOutputReportID, out[0], out[1], out[2] };
            if (useReportIDInOutput_) {
                ret = IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, kOutputReportID, report, 4);
            } else {
                ret = IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, 0, report + 1, 3);
            }
        }
    }

    lastLEDWriteNs_ = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);

    if (ret == kIOReturnSuccess) {
        std::lock_guard<std::mutex> lock(ledMutex_);
        lastSentLEDs_[0] = out[0];
        lastSentLEDs_[1] = out[1];
        lastSentLEDs_[2] = out[2];
    } else if (ret != kIOReturnNotOpen) {
        os_log_error(DriverLog(), "IOHIDDeviceSetReport LED write failed: 0x%x", ret);
    }
}

void HerculesMP3Driver::RunStartupSweep() {
    if (!ledQueue_) return;
    dispatch_async(ledQueue_, ^{
        auto sendRaw = [&](uint8_t b0, uint8_t b1, uint8_t b2) {
            std::lock_guard<std::mutex> hlock(hidMutex_);
            if (!hidDevice_) return;
            uint8_t report[4] = { kOutputReportID, b0, b1, b2 };
            if (useReportIDInOutput_) {
                IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, kOutputReportID, report, 4);
            } else {
                IOHIDDeviceSetReport(hidDevice_, kIOHIDReportTypeOutput, 0, report + 1, 3);
            }
        };

        // Brief all-LEDs-on pulse (220ms) then restore current host LED state
        sendRaw(0xBF, 0xFE, 0x03);
        struct timespec ts { 0, 220L * 1000L * 1000L };
        nanosleep(&ts, nullptr);
        {
            std::lock_guard<std::mutex> lock(ledMutex_);
            ledForceSend_ = true;
        }
        FlushLEDsOnQueue();
    });
}

} // anonymous namespace

extern "C" __attribute__((visibility("default")))
void* CreateHerculesMP3MIDIDriver(CFAllocatorRef /*allocator*/, CFUUIDRef requestedTypeUUID) {
    if (requestedTypeUUID && CFEqual(requestedTypeUUID, kMIDIDriverTypeID)) {
        return new HerculesMP3Driver();
    }
    return nullptr;
}
