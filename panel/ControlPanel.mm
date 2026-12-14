//
// ControlPanel.mm
// "Hercules DJ Control Panel" - companion menu-bar app for the Hercules DJ Control MP3 (Mk1) driver.
//
// Copyright (c) 2026 M0NST3RKILL
// SPDX-License-Identifier: MIT
//
// What it does
//   * Mode switch (Off / Mouse / Library) for the mini-joystick and the two LOAD buttons.
//       Off     - everything is passed straight to the DJ software (driver behaviour unchanged).
//       Mouse   - joystick moves the pointer, LOAD A = left click, LOAD B = right click.
//       Library - joystick sends arrow keys so you can browse the song library;
//                 LOAD A / LOAD B keep loading decks in the DJ software.
//   * While the panel runs, it sends a SysEx heartbeat (with the current mode) to the driver.
//     The driver then re-routes the joystick / LOAD events to this app on MIDI channel 16 and
//     withholds them from the DJ software. If the panel quits, the driver falls back to
//     pass-through by itself. See docs/PROTOCOL.md ("Control Panel protocol").
//   * Posting mouse / keyboard events needs the macOS Accessibility permission.
//

#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreMIDI/CoreMIDI.h>
#import <IOKit/hid/IOHIDLib.h>
#import <ServiceManagement/ServiceManagement.h>
#import <os/log.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <ctime>

static const uint16_t kHerculesVendorID    = 0x06F8;
static const uint16_t kHerculesMP3Mk1PID   = 0xD001;
static const uint16_t kHerculesMP3Mk1AltPID = 0xD000;
static const SInt32 kUSBVendorProduct = 0x06F8D001;
static const uint8_t kCCLoadDeck1 = 0x1B;
static const uint8_t kCCLoadDeck2 = 0x1C;
static const uint8_t kCCJoystickX = 0x38;
static const uint8_t kCCJoystickY = 0x39;
static const uint8_t kPanelFlagSoftwareMouse = 0x02;
static const int64_t kPanelInjectedEventTag  = 0x48444A31; // "HDJ1" — marks events posted by InputInjector

static os_log_t PanelLog() {
    static os_log_t log = os_log_create("io.github.m0nst3rkill.hercules-djcontrol-mp3", "panel");
    return log;
}

typedef NS_ENUM(NSInteger, PanelMode) {
    PanelModeOff = 0,
    PanelModeMouse = 1,
    PanelModeLibrary = 2,
};

static NSString* const kDefMode       = @"mode";
static NSString* const kDefMouseSpeed = @"mouseSpeed";
static NSString* const kDefLibSpeed   = @"libraryRepeatSpeed";
static NSString* const kDefInvertY    = @"invertY";

#pragma mark - Pointer / keyboard injection

@interface InputInjector : NSObject
@property (nonatomic) BOOL leftDown;
@property (nonatomic) BOOL rightDown;
- (void)moveByDX:(double)dx dy:(double)dy;
- (void)button:(int)which pressed:(BOOL)pressed; // 0 = left, 1 = right
- (void)tapKey:(CGKeyCode)key;
- (void)releaseAll;
@end

@implementation InputInjector {
    CGEventSourceRef _src;
    double _px, _py;          // sub-pixel cursor accumulator
    CGPoint _lastSet;
    BOOL _haveLast;
    CFTimeInterval _lastClickTime[2];
    CGPoint _lastClickPos[2];
    int _clickCount[2];
}

- (instancetype)init {
    if ((self = [super init])) {
        _src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
        if (_src) CGEventSourceSetLocalEventsSuppressionInterval(_src, 0.0);
    }
    return self;
}

- (void)dealloc {
    if (_src) CFRelease(_src);
}

- (CGPoint)currentPoint {
    CGEventRef e = CGEventCreate(nullptr);
    CGPoint p = e ? CGEventGetLocation(e) : CGPointZero;
    if (e) CFRelease(e);
    return p;
}

static BOOL PointOnAnyDisplay(CGPoint p) {
    uint32_t n = 0;
    CGGetDisplaysWithPoint(p, 0, nullptr, &n);
    return n > 0;
}

- (void)moveByDX:(double)dx dy:(double)dy {
    CGPoint cur = [self currentPoint];
    // Re-sync if the user moved the real mouse (or something else moved the cursor)
    if (!_haveLast || std::fabs(cur.x - _lastSet.x) > 2.0 || std::fabs(cur.y - _lastSet.y) > 2.0) {
        _px = cur.x;
        _py = cur.y;
    }
    double nx = _px + dx, ny = _py + dy;
    CGPoint target = CGPointMake(nx, ny);
    if (!PointOnAnyDisplay(target)) {
        // slide along edges instead of stopping dead
        if (PointOnAnyDisplay(CGPointMake(nx, _py)))      { ny = _py; }
        else if (PointOnAnyDisplay(CGPointMake(_px, ny))) { nx = _px; }
        else                                              { nx = _px; ny = _py; }
        target = CGPointMake(nx, ny);
    }
    int idx = (int)std::round(nx) - (int)std::round(_px);
    int idy = (int)std::round(ny) - (int)std::round(_py);
    _px = nx; _py = ny;

    CGEventType type = kCGEventMouseMoved;
    CGMouseButton button = kCGMouseButtonLeft;
    if (_leftDown)       { type = kCGEventLeftMouseDragged;  button = kCGMouseButtonLeft; }
    else if (_rightDown) { type = kCGEventRightMouseDragged; button = kCGMouseButtonRight; }

    CGEventRef ev = CGEventCreateMouseEvent(_src, type, target, button);
    if (!ev) return;
    CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPanelInjectedEventTag);
    CGEventSetIntegerValueField(ev, kCGMouseEventDeltaX, idx);
    CGEventSetIntegerValueField(ev, kCGMouseEventDeltaY, idy);
    CGEventPost(kCGHIDEventTap, ev);
    CFRelease(ev);
    _lastSet = target;
    _haveLast = YES;
}

- (void)button:(int)which pressed:(BOOL)pressed {
    BOOL isLeft = (which == 0);
    if ((isLeft ? _leftDown : _rightDown) == pressed) return;
    if (isLeft) _leftDown = pressed; else _rightDown = pressed;

    CGPoint p = [self currentPoint];
    CGEventType type = isLeft ? (pressed ? kCGEventLeftMouseDown : kCGEventLeftMouseUp)
                              : (pressed ? kCGEventRightMouseDown : kCGEventRightMouseUp);
    CGMouseButton btn = isLeft ? kCGMouseButtonLeft : kCGMouseButtonRight;

    if (pressed) {
        CFTimeInterval now = CACurrentMediaTime();
        double dist = std::hypot(p.x - _lastClickPos[which].x, p.y - _lastClickPos[which].y);
        if (now - _lastClickTime[which] <= [NSEvent doubleClickInterval] && dist < 6.0) {
            _clickCount[which] += 1;
        } else {
            _clickCount[which] = 1;
        }
        _lastClickTime[which] = now;
        _lastClickPos[which] = p;
    }

    CGEventRef ev = CGEventCreateMouseEvent(_src, type, p, btn);
    if (!ev) return;
    CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPanelInjectedEventTag);
    CGEventSetIntegerValueField(ev, kCGMouseEventClickState, std::max(1, _clickCount[which]));
    CGEventPost(kCGHIDEventTap, ev);
    CFRelease(ev);
}

- (void)tapKey:(CGKeyCode)key {
    // Arrow keys carry the Fn + NumericPad flags on real keyboards.
    CGEventFlags flags = (CGEventFlags)(kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad);
    for (int down = 1; down >= 0; --down) {
        CGEventRef ev = CGEventCreateKeyboardEvent(_src, key, down != 0);
        if (!ev) continue;
        CGEventSetFlags(ev, flags);
        CGEventPost(kCGHIDEventTap, ev);
        CFRelease(ev);
    }
}

- (void)releaseAll {
    [self button:0 pressed:NO];
    [self button:1 pressed:NO];
}

@end

#pragma mark - App delegate

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end

@implementation AppDelegate {
    // UI
    NSWindow* _window;
    NSStatusItem* _statusItem;
    NSArray<NSButton*>* _modeRadios;
    NSSlider* _mouseSpeedSlider;
    NSSlider* _libSpeedSlider;
    NSButton* _invertCheck;
    NSButton* _loginCheck;
    NSTextField* _deviceLabel;
    NSTextField* _accessLabel;
    NSButton* _accessButton;
    NSTextField* _mouseBlockLabel;
    NSButton* _inputMonButton;
    NSTextField* _monitorLabel;
    NSArray<NSMenuItem*>* _modeMenuItems;

    // Model
    PanelMode _mode;
    double _mouseSpeed;     // 1...10
    double _libSpeed;       // 1...10
    BOOL _invertY;
    int _joyX, _joyY;       // raw 0...127 (64 = centre)
    BOOL _loadDown[2];
    InputInjector* _inject;

    // Hardware USB HID Mouse interface (Interface 1: UsagePage=1, Usage=2) + CGEventTap blocker
    // On macOS 13+, AppleUserHIDEventDriver (DriverKit) does not yield to unprivileged
    // kIOHIDOptionsTypeSeizeDevice, so we read Interface 1's 3-byte mouse reports on a
    // USER_INTERACTIVE queue and drop the matching OS mouse events in a CGEventTap.
    dispatch_queue_t _mouseHidQueue;
    IOHIDManagerRef _mouseHidMgr;
    IOHIDDeviceRef _mouseHidDev;
    std::atomic<bool> _mouseHidOpen;
    std::atomic<bool> _hwMouseReportsSeen;
    uint8_t _prevHwButtons;

    CFMachPortRef _eventTap;
    CFRunLoopSourceRef _eventTapSource;
    BOOL _eventTapActive;

    // Lock-free correlation state between HID/MIDI callbacks and CGEventTap
    std::atomic<uint64_t> _hwMoveSuppressUntilNs;
    std::atomic<int>      _hwMoveTokens;
    std::atomic<int>      _suppressBtnDown[2];
    std::atomic<int>      _suppressBtnUp[2];
    std::atomic<uint64_t> _suppressBtnDownUntilNs[2];
    std::atomic<uint64_t> _suppressBtnUpUntilNs[2];
    CGPoint               _anchorPos;
    BOOL                  _haveAnchor;

    // Ticking
    NSTimer* _tick;
    CFTimeInterval _lastTick;
    int _heldKey;           // -1 none, otherwise virtual key code
    CFTimeInterval _nextRepeat;

    // MIDI
    MIDIClientRef _client;
    MIDIPortRef _inPort;
    MIDIPortRef _outPort;
    MIDIEndpointRef _source;
    MIDIEndpointRef _dest;
    BOOL _connected;
    BOOL _trusted;          // cached AXIsProcessTrusted(), refreshed by refreshStatus
    NSTimer* _heartbeat;
    NSTimer* _statusTimer;
}

#pragma mark Lifecycle

- (void)applicationDidFinishLaunching:(NSNotification*)note {
    // Only ever one panel, otherwise every click would be posted twice.
    NSArray* running = [NSRunningApplication runningApplicationsWithBundleIdentifier:
                        NSBundle.mainBundle.bundleIdentifier ?: @""];
    if (running.count > 1) {
        for (NSRunningApplication* app in running) {
            if (![app isEqual:NSRunningApplication.currentApplication]) {
                [app activateWithOptions:NSApplicationActivateIgnoringOtherApps];
                break;
            }
        }
        [NSApp terminate:nil];
        return;
    }

    NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
    [d registerDefaults:@{ kDefMode: @(PanelModeOff), kDefMouseSpeed: @5.0, kDefLibSpeed: @5.0, kDefInvertY: @NO }];
    _mode = (PanelMode)std::clamp((int)[d integerForKey:kDefMode], 0, 2);
    _mouseSpeed = [d doubleForKey:kDefMouseSpeed];
    _libSpeed = [d doubleForKey:kDefLibSpeed];
    _invertY = [d boolForKey:kDefInvertY];
    _joyX = _joyY = 64;
    _heldKey = -1;
    _inject = [InputInjector new];
    _anchorPos = [_inject currentPoint];
    _haveAnchor = YES;
    _trusted = AXIsProcessTrusted();

    [self buildMenuBar];
    [self buildWindow];
    [self startMouseWatcher];
    [self ensureEventTap];
    [self startMIDI];

    _lastTick = CACurrentMediaTime();
    _tick = [NSTimer timerWithTimeInterval:1.0 / 90.0 target:self selector:@selector(onTick:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];

    _heartbeat = [NSTimer timerWithTimeInterval:1.0 target:self selector:@selector(sendHeartbeat) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_heartbeat forMode:NSRunLoopCommonModes];

    _statusTimer = [NSTimer timerWithTimeInterval:1.5 target:self selector:@selector(refreshStatus) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_statusTimer forMode:NSRunLoopCommonModes];

    [self applyModeUI];
    [self refreshStatus];
    [self sendHeartbeat];

    // First launch (or launched by hand): show the panel. Launch-at-login starts stay quiet.
    BOOL atLogin = NO;
    NSAppleEventDescriptor* ev = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    if (ev && [ev paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem) atLogin = YES;
    if (!atLogin) [self showWindow:nil];

    if (_mode == PanelModeLibrary && !AXIsProcessTrusted()) [self promptForAccessibility];
}

- (void)applicationWillTerminate:(NSNotification*)note {
    [_inject releaseAll];
    [self stopEventTap];
    [self stopMouseWatcher];
    // Tell the driver to hand everything back to the DJ software right now.
    _mode = PanelModeOff;
    [self sendHeartbeat];
    [self sendHeartbeat];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication*)sender hasVisibleWindows:(BOOL)flag {
    [self showWindow:nil];
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender { return NO; }

#pragma mark Mode handling

- (void)setMode:(PanelMode)mode {
    if (mode == _mode) return;
    [_inject releaseAll];
    _loadDown[0] = _loadDown[1] = NO;
    _joyX = _joyY = 64;
    _heldKey = -1;
    _mode = mode;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:kDefMode];
    [self ensureEventTap];
    [self applyModeUI];
    [self updateMonitor];
    [self sendHeartbeat];
    if (mode != PanelModeMouse && !AXIsProcessTrusted()) [self promptForAccessibility];
    [self refreshStatus];
}

- (void)applyModeUI {
    for (NSInteger i = 0; i < (NSInteger)_modeRadios.count; ++i) _modeRadios[i].state = (i == _mode) ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSInteger i = 0; i < (NSInteger)_modeMenuItems.count; ++i) _modeMenuItems[i].state = (i == _mode) ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL swMouse = (_mode == PanelModeMouse && _trusted && _eventTapActive);
    _mouseSpeedSlider.enabled = swMouse;
    _libSpeedSlider.enabled = (_mode == PanelModeLibrary);
    _invertCheck.enabled = (_mode == PanelModeLibrary || swMouse);

    NSString* symbol = (_mode == PanelModeMouse) ? @"cursorarrow.click" : (_mode == PanelModeLibrary ? @"list.bullet" : @"slider.horizontal.3");
    NSString* tip = (_mode == PanelModeMouse) ? @"Hercules DJ Control MP3: Mouse mode"
                  : (_mode == PanelModeLibrary ? @"Hercules DJ Control MP3: Library mode" : @"Hercules DJ Control MP3: Off");
    NSStatusBarButton* b = _statusItem.button;
    if (@available(macOS 11.0, *)) {
        NSImage* img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip];
        if (img) { [img setTemplate:YES]; b.image = img; b.title = @""; }
        else b.title = @"DJ";
    } else {
        b.title = @"DJ";
    }
    b.toolTip = tip;
}

- (void)modeRadioClicked:(NSButton*)sender { [self setMode:(PanelMode)sender.tag]; }
- (void)modeMenuClicked:(NSMenuItem*)sender { [self setMode:(PanelMode)sender.tag]; }

- (void)mouseSpeedChanged:(NSSlider*)s {
    _mouseSpeed = s.doubleValue;
    [NSUserDefaults.standardUserDefaults setDouble:_mouseSpeed forKey:kDefMouseSpeed];
}
- (void)libSpeedChanged:(NSSlider*)s {
    _libSpeed = s.doubleValue;
    [NSUserDefaults.standardUserDefaults setDouble:_libSpeed forKey:kDefLibSpeed];
}
- (void)invertChanged:(NSButton*)b {
    _invertY = (b.state == NSControlStateValueOn);
    [NSUserDefaults.standardUserDefaults setBool:_invertY forKey:kDefInvertY];
}

#pragma mark Launch at login

- (BOOL)loginItemSupported {
    if (@available(macOS 13.0, *)) return YES;
    return NO;
}

- (BOOL)loginItemEnabled {
    if (@available(macOS 13.0, *)) return SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    return NO;
}

- (void)loginChanged:(NSButton*)b {
    if (@available(macOS 13.0, *)) {
        NSError* err = nil;
        BOOL want = (b.state == NSControlStateValueOn);
        BOOL ok = want ? [SMAppService.mainAppService registerAndReturnError:&err]
                       : [SMAppService.mainAppService unregisterAndReturnError:&err];
        if (!ok) {
            NSAlert* a = [NSAlert new];
            a.messageText = @"Couldn't change the login item";
            a.informativeText = err.localizedDescription ?: @"Unknown error";
            [a runModal];
        }
        b.state = [self loginItemEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

#pragma mark Accessibility

- (void)promptForAccessibility {
    NSDictionary* opts = @{ (__bridge NSString*)kAXTrustedCheckOptionPrompt: @YES };
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

- (void)openAccessibilitySettings:(id)sender {
    [self promptForAccessibility];
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)openInputMonitoringSettings:(id)sender {
    CGRequestListenEventAccess();
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"]];
}

#pragma mark Hardware USB Mouse monitor & CGEventTap suppression

static CFDictionaryRef CreateMouseMatchDict(uint16_t vid, uint16_t pid) {
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 4,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    auto setInt = [&](CFStringRef key, int32_t value) {
        CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &value);
        if (num) { CFDictionarySetValue(dict, key, num); CFRelease(num); }
    };
    setInt(CFSTR(kIOHIDVendorIDKey), vid);
    setInt(CFSTR(kIOHIDProductIDKey), pid);
    setInt(CFSTR(kIOHIDDeviceUsagePageKey), kHIDPage_GenericDesktop);
    setInt(CFSTR(kIOHIDDeviceUsageKey), kHIDUsage_GD_Mouse);
    return dict;
}

static void MouseHIDMatched(void* ctx, IOReturn /*res*/, void* /*sender*/, IOHIDDeviceRef dev) {
    AppDelegate* self = (__bridge AppDelegate*)ctx;
    [self onMouseDeviceMatched:dev];
}

static void MouseHIDRemoved(void* ctx, IOReturn /*res*/, void* /*sender*/, IOHIDDeviceRef dev) {
    AppDelegate* self = (__bridge AppDelegate*)ctx;
    [self onMouseDeviceRemoved:dev];
}

static void MouseHIDReport(void* ctx, IOReturn res, void* /*sender*/,
                           IOHIDReportType /*type*/, uint32_t /*reportID*/,
                           uint8_t* report, CFIndex len) {
    if (res != kIOReturnSuccess || !report || len < 3) return;
    AppDelegate* self = (__bridge AppDelegate*)ctx;
    [self onHardwareMouseReportButtons:report[0] dx:(int8_t)report[1] dy:(int8_t)report[2]];
}

static CGEventRef EventTapCallback(CGEventTapProxy /*proxy*/, CGEventType type, CGEventRef event, void* ctx) {
    AppDelegate* self = (__bridge AppDelegate*)ctx;
    return [self filterEvent:event ofType:type];
}

static inline uint64_t NowNs() {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

- (void)onHardwareMouseReportButtons:(uint8_t)buttons dx:(int8_t)dx dy:(int8_t)dy {
    _hwMouseReportsSeen.store(true, std::memory_order_relaxed);
    uint64_t now = NowNs();
    if (dx != 0 || dy != 0) {
        int cur = _hwMoveTokens.load(std::memory_order_relaxed);
        if (cur < 6) _hwMoveTokens.store(cur + 1, std::memory_order_relaxed);
        _hwMoveSuppressUntilNs.store(now + 90ull * 1000ull * 1000ull, std::memory_order_relaxed);
    }
    uint8_t changed = buttons ^ _prevHwButtons;
    _prevHwButtons = buttons;
    for (int which = 0; which < 2; ++which) {
        uint8_t mask = (uint8_t)(1u << which);
        if (changed & mask) {
            if (buttons & mask) {
                int cur = _suppressBtnDown[which].load(std::memory_order_relaxed);
                if (cur < 4) _suppressBtnDown[which].store(cur + 1, std::memory_order_relaxed);
                _suppressBtnDownUntilNs[which].store(now + 180ull * 1000ull * 1000ull, std::memory_order_relaxed);
            } else {
                int cur = _suppressBtnUp[which].load(std::memory_order_relaxed);
                if (cur < 4) _suppressBtnUp[which].store(cur + 1, std::memory_order_relaxed);
                _suppressBtnUpUntilNs[which].store(now + 180ull * 1000ull * 1000ull, std::memory_order_relaxed);
            }
        }
    }
}

- (CGEventRef)filterEvent:(CGEventRef)event ofType:(CGEventType)type {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (_eventTap) CGEventTapEnable(_eventTap, true);
        return event;
    }
    if (!event) return nullptr;

    // Always allow events synthesized by our own InputInjector (and keep anchor synced)
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == kPanelInjectedEventTag) {
        if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged || type == kCGEventRightMouseDragged) {
            _anchorPos = CGEventGetLocation(event);
            _haveAnchor = YES;
        }
        return event;
    }

    // In Mouse mode without software-mouse active, let hardware USB mouse pass through
    BOOL blockHw = (_mode != PanelModeMouse) || (_trusted && _eventTapActive);
    if (!blockHw) {
        if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged || type == kCGEventRightMouseDragged) {
            _anchorPos = CGEventGetLocation(event);
            _haveAnchor = YES;
        }
        return event;
    }

    uint64_t now = NowNs();

    switch (type) {
        case kCGEventLeftMouseDown:
            if (_suppressBtnDown[0].load(std::memory_order_relaxed) > 0 &&
                now <= _suppressBtnDownUntilNs[0].load(std::memory_order_relaxed)) {
                _suppressBtnDown[0].fetch_sub(1, std::memory_order_relaxed);
                return nullptr;
            }
            break;
        case kCGEventLeftMouseUp:
            if (_suppressBtnUp[0].load(std::memory_order_relaxed) > 0 &&
                now <= _suppressBtnUpUntilNs[0].load(std::memory_order_relaxed)) {
                _suppressBtnUp[0].fetch_sub(1, std::memory_order_relaxed);
                return nullptr;
            }
            break;
        case kCGEventRightMouseDown:
            if (_suppressBtnDown[1].load(std::memory_order_relaxed) > 0 &&
                now <= _suppressBtnDownUntilNs[1].load(std::memory_order_relaxed)) {
                _suppressBtnDown[1].fetch_sub(1, std::memory_order_relaxed);
                return nullptr;
            }
            break;
        case kCGEventRightMouseUp:
            if (_suppressBtnUp[1].load(std::memory_order_relaxed) > 0 &&
                now <= _suppressBtnUpUntilNs[1].load(std::memory_order_relaxed)) {
                _suppressBtnUp[1].fetch_sub(1, std::memory_order_relaxed);
                return nullptr;
            }
            break;
        case kCGEventMouseMoved:
        case kCGEventLeftMouseDragged:
        case kCGEventRightMouseDragged:
            // Drop hardware joystick mouse movement AND warp the hardware cursor back to _anchorPos
            // (WindowServer updates the visual pointer before kCGHIDEventTap runs).
            if (now <= _hwMoveSuppressUntilNs.load(std::memory_order_relaxed) ||
                (_joyX != 64 || _joyY != 64)) {
                int tok = _hwMoveTokens.load(std::memory_order_relaxed);
                if (tok > 0) _hwMoveTokens.store(tok - 1, std::memory_order_relaxed);
                if (_haveAnchor) {
                    CGWarpMouseCursorPosition(_anchorPos);
                }
                return nullptr;
            }
            // Legitimate move from real trackpad / mouse — record new anchor position
            _anchorPos = CGEventGetLocation(event);
            _haveAnchor = YES;
            break;
        default:
            break;
    }
    return event;
}

- (void)ensureEventTap {
    if (_eventTap) {
        if (!CGEventTapIsEnabled(_eventTap)) CGEventTapEnable(_eventTap, true);
        _eventTapActive = YES;
        return;
    }
    if (!AXIsProcessTrusted()) {
        _eventTapActive = NO;
        return;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved)
                     | CGEventMaskBit(kCGEventLeftMouseDragged)
                     | CGEventMaskBit(kCGEventRightMouseDragged)
                     | CGEventMaskBit(kCGEventLeftMouseDown)
                     | CGEventMaskBit(kCGEventLeftMouseUp)
                     | CGEventMaskBit(kCGEventRightMouseDown)
                     | CGEventMaskBit(kCGEventRightMouseUp);
    _eventTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                 mask, EventTapCallback, (__bridge void*)self);
    if (_eventTap) {
        _eventTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _eventTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), _eventTapSource, kCFRunLoopCommonModes);
        CGEventTapEnable(_eventTap, true);
        _eventTapActive = YES;
        os_log_info(PanelLog(), "CGEventTap enabled — hardware USB mouse suppression active");
    } else {
        _eventTapActive = NO;
        os_log_error(PanelLog(), "CGEventTapCreate failed (Accessibility permission needed)");
    }
}

- (void)stopEventTap {
    if (_eventTapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _eventTapSource, kCFRunLoopCommonModes);
        CFRelease(_eventTapSource);
        _eventTapSource = nullptr;
    }
    if (_eventTap) {
        CGEventTapEnable(_eventTap, false);
        CFMachPortInvalidate(_eventTap);
        CFRelease(_eventTap);
        _eventTap = nullptr;
    }
    _eventTapActive = NO;
}

- (void)startMouseWatcher {
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    _mouseHidQueue = dispatch_queue_create("io.github.m0nst3rkill.hercules-djcontrol-mp3.mousehid", attr);
    _mouseHidMgr = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    if (!_mouseHidMgr) return;
    CFDictionaryRef m1 = CreateMouseMatchDict(kHerculesVendorID, kHerculesMP3Mk1PID);
    CFDictionaryRef m2 = CreateMouseMatchDict(kHerculesVendorID, kHerculesMP3Mk1AltPID);
    const void* arr[2] = { m1, m2 };
    CFArrayRef list = CFArrayCreate(kCFAllocatorDefault, arr, 2, &kCFTypeArrayCallBacks);
    IOHIDManagerSetDeviceMatchingMultiple(_mouseHidMgr, list);
    CFRelease(list);
    CFRelease(m1);
    CFRelease(m2);
    // Register ALL callbacks (including input report callback) BEFORE IOHIDManagerActivate —
    // calling IOHIDDeviceRegisterInputReportCallback on an already-activated device asserts on macOS.
    IOHIDManagerRegisterDeviceMatchingCallback(_mouseHidMgr, MouseHIDMatched, (__bridge void*)self);
    IOHIDManagerRegisterDeviceRemovalCallback(_mouseHidMgr, MouseHIDRemoved, (__bridge void*)self);
    IOHIDManagerRegisterInputReportCallback(_mouseHidMgr, MouseHIDReport, (__bridge void*)self);
    IOReturn ret = IOHIDManagerOpen(_mouseHidMgr, kIOHIDOptionsTypeNone);
    if (ret == kIOReturnSuccess) {
        _mouseHidOpen.store(true, std::memory_order_relaxed);
    }
    IOHIDManagerSetDispatchQueue(_mouseHidMgr, _mouseHidQueue);
    IOHIDManagerActivate(_mouseHidMgr);
    os_log_info(PanelLog(), "Mouse HID watcher open: 0x%x", ret);
}

- (void)stopMouseWatcher {
    if (_mouseHidMgr) {
        IOHIDManagerClose(_mouseHidMgr, kIOHIDOptionsTypeNone);
        IOHIDManagerCancel(_mouseHidMgr);
        CFRelease(_mouseHidMgr);
        _mouseHidMgr = nullptr;
    }
    if (_mouseHidQueue) {
        dispatch_sync(_mouseHidQueue, ^{
            if (_mouseHidDev) {
                CFRelease(_mouseHidDev);
                _mouseHidDev = nullptr;
            }
            _mouseHidOpen.store(false, std::memory_order_relaxed);
        });
    }
}

- (void)onMouseDeviceMatched:(IOHIDDeviceRef)dev {
    if (!dev || _mouseHidDev == dev) return;
    if (_mouseHidDev) {
        CFRelease(_mouseHidDev);
    }
    CFRetain(dev);
    _mouseHidDev = dev;
    _prevHwButtons = 0;
    os_log_info(PanelLog(), "Matched hardware USB mouse Interface 1 (open=%d)",
                _mouseHidOpen.load(std::memory_order_relaxed) ? 1 : 0);
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshStatus]; });
}

- (void)onMouseDeviceRemoved:(IOHIDDeviceRef)dev {
    if (_mouseHidDev && _mouseHidDev == dev) {
        _hwMouseReportsSeen.store(false, std::memory_order_relaxed);
        CFRelease(_mouseHidDev);
        _mouseHidDev = nullptr;
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshStatus]; });
    }
}

#pragma mark Status

- (void)refreshStatus {
    BOOL trusted = AXIsProcessTrusted();
    BOOL hidOpen = _mouseHidOpen.load(std::memory_order_relaxed);
    BOOL wasActive = _eventTapActive;
    BOOL trustChanged = (trusted != _trusted);
    _trusted = trusted;
    if (trusted) [self ensureEventTap];
    else if (_eventTap) [self stopEventTap];

    if (trustChanged || _eventTapActive != wasActive) {
        os_log_info(PanelLog(), "Status update: trusted=%d eventTap=%d mouseHidOpen=%d mode=%ld",
                    _trusted, _eventTapActive, hidOpen, (long)_mode);
        [self applyModeUI];
        [self sendHeartbeat];
    }
    _deviceLabel.stringValue = _connected ? @"Controller: connected" : @"Controller: not found (plug it in / check the driver)";
    _deviceLabel.textColor = _connected ? NSColor.systemGreenColor : NSColor.systemOrangeColor;
    if (_mode == PanelModeMouse) {
        _accessLabel.stringValue = (_trusted && _eventTapActive)
            ? @"Accessibility: allowed (smooth software pointer active)"
            : @"Accessibility: optional — using built-in USB mouse (allow for speed / invert Y)";
        _accessLabel.textColor = (_trusted && _eventTapActive) ? NSColor.systemGreenColor : NSColor.systemOrangeColor;
    } else {
        _accessLabel.stringValue = (_trusted && _eventTapActive)
            ? @"Accessibility: allowed (built-in USB mouse blocked cleanly)"
            : @"Accessibility: REQUIRED to block built-in USB mouse & send Library keys";
        _accessLabel.textColor = (_trusted && _eventTapActive) ? NSColor.systemGreenColor : NSColor.systemRedColor;
    }
    _accessButton.hidden = trusted;

    // Input Monitoring is optional (refines USB mouse correlation); hide unless needed
    _mouseBlockLabel.hidden = !_connected;
    if (_connected) {
        if (_eventTapActive) {
            _mouseBlockLabel.stringValue = hidOpen
                ? @"Built-in USB mouse filter: active (exact HID + MIDI suppression)"
                : @"Built-in USB mouse filter: active (MIDI suppression; allow Input Monitoring for exact HID)";
            _mouseBlockLabel.textColor = NSColor.systemGreenColor;
        } else if (_mode == PanelModeMouse) {
            _mouseBlockLabel.stringValue = @"Built-in USB mouse: native hardware mouse active";
            _mouseBlockLabel.textColor = NSColor.systemGreenColor;
        } else {
            _mouseBlockLabel.stringValue = @"Built-in USB mouse: NOT blocked yet — grant Accessibility above (remove & re-add if updated)";
            _mouseBlockLabel.textColor = NSColor.systemRedColor;
        }
    }
    _inputMonButton.hidden = (!_connected || hidOpen);
    if (@available(macOS 13.0, *)) _loginCheck.state = [self loginItemEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)updateMonitor {
    _monitorLabel.stringValue = [NSString stringWithFormat:@"Joystick  X %3d   Y %3d        LOAD A %@   LOAD B %@",
                                 _joyX, _joyY, _loadDown[0] ? @"●" : @"○", _loadDown[1] ? @"●" : @"○"];
}

#pragma mark MIDI

- (void)startMIDI {
    __weak AppDelegate* weakSelf = self;
    MIDIClientCreateWithBlock(CFSTR("Hercules DJ Control Panel"), &_client, ^(const MIDINotification* n) {
        if (n->messageID == kMIDIMsgSetupChanged ||
            n->messageID == kMIDIMsgObjectAdded ||
            n->messageID == kMIDIMsgObjectRemoved ||
            n->messageID == kMIDIMsgPropertyChanged) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf rescanMIDI]; });
        }
    });
    MIDIInputPortCreateWithBlock(_client, CFSTR("Panel In"), &_inPort,
                                 ^(const MIDIPacketList* list, void* /*ref*/) {
        const MIDIPacket* pkt = &list->packet[0];
        for (UInt32 i = 0; i < list->numPackets; ++i) {
            const uint8_t* d = pkt->data;
            UInt16 len = pkt->length, k = 0;
            while (k < len) {
                uint8_t b = d[k];
                if (b == 0xF0) { while (k < len && d[k] != 0xF7) ++k; ++k; continue; }
                if ((b & 0xF0) == 0xB0 && k + 2 < len) {
                    uint8_t status = b, cc = d[k + 1], val = d[k + 2];
                    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf handleCC:cc value:val onPanelChannel:(status == 0xBF)]; });
                    k += 3;
                } else {
                    ++k;
                }
            }
            pkt = MIDIPacketNext(pkt);
        }
    });
    MIDIOutputPortCreate(_client, CFSTR("Panel Out"), &_outPort);
    [self rescanMIDI];
}

- (void)rescanMIDI {
    MIDIEndpointRef newSrc = 0, newDst = 0;
    ItemCount nDev = MIDIGetNumberOfDevices();
    for (ItemCount i = 0; i < nDev && !(newSrc && newDst); ++i) {
        MIDIDeviceRef dev = MIDIGetDevice(i);
        SInt32 vp = 0, offline = 0;
        if (MIDIObjectGetIntegerProperty(dev, CFSTR("USBVendorProduct"), &vp) != noErr || vp != kUSBVendorProduct) continue;
        MIDIObjectGetIntegerProperty(dev, kMIDIPropertyOffline, &offline);
        if (offline) continue;
        if (MIDIDeviceGetNumberOfEntities(dev) == 0) continue;
        MIDIEntityRef ent = MIDIDeviceGetEntity(dev, 0);
        if (MIDIEntityGetNumberOfSources(ent) > 0) newSrc = MIDIEntityGetSource(ent, 0);
        if (MIDIEntityGetNumberOfDestinations(ent) > 0) newDst = MIDIEntityGetDestination(ent, 0);
    }
    if (_source && _source != newSrc) MIDIPortDisconnectSource(_inPort, _source);
    if (newSrc && newSrc != _source) MIDIPortConnectSource(_inPort, newSrc, nullptr);
    _source = newSrc;
    _dest = newDst;
    BOOL wasConnected = _connected;
    _connected = (newSrc != 0 && newDst != 0);
    if (wasConnected && !_connected) {
        [_inject releaseAll];
        _joyX = _joyY = 64;
        _loadDown[0] = _loadDown[1] = NO;
        _heldKey = -1;
        [self updateMonitor];
    }
    [self sendHeartbeat];
    [self refreshStatus];
}

- (void)sendHeartbeat {
    if (!_dest || !_outPort) return;
    uint8_t flags = (_mode == PanelModeMouse && _trusted && _eventTapActive) ? kPanelFlagSoftwareMouse : 0x00;
    const uint8_t msg[] = { 0xF0, 0x7D, 'H', 'D', 'J', 0x01, (uint8_t)_mode, flags, 0xF7 };
    Byte buf[64];
    MIDIPacketList* list = (MIDIPacketList*)buf;
    MIDIPacket* pkt = MIDIPacketListInit(list);
    MIDIPacketListAdd(list, sizeof(buf), pkt, 0, sizeof(msg), msg);
    MIDISend(_outPort, _dest, list);
}

- (void)handleCC:(uint8_t)cc value:(uint8_t)v onPanelChannel:(BOOL)panelCh {
    uint64_t now = NowNs();
    bool haveHwReports = _hwMouseReportsSeen.load(std::memory_order_relaxed);
    switch (cc) {
        case kCCJoystickX:
            _joyX = v;
            if (!haveHwReports && v != 64) {
                _hwMoveSuppressUntilNs.store(now + 120ull * 1000ull * 1000ull, std::memory_order_relaxed);
            }
            break;
        case kCCJoystickY:
            _joyY = v;
            if (!haveHwReports && v != 64) {
                _hwMoveSuppressUntilNs.store(now + 120ull * 1000ull * 1000ull, std::memory_order_relaxed);
            }
            break;
        case kCCLoadDeck1:
        case kCCLoadDeck2: {
            int which = (cc == kCCLoadDeck1) ? 0 : 1;
            BOOL down = v >= 64;
            BOOL changed = (_loadDown[which] != down);
            _loadDown[which] = down;
            if (changed && !haveHwReports) {
                if (down) {
                    int cur = _suppressBtnDown[which].load(std::memory_order_relaxed);
                    if (cur < 4) _suppressBtnDown[which].store(cur + 1, std::memory_order_relaxed);
                    _suppressBtnDownUntilNs[which].store(now + 180ull * 1000ull * 1000ull, std::memory_order_relaxed);
                } else {
                    int cur = _suppressBtnUp[which].load(std::memory_order_relaxed);
                    if (cur < 4) _suppressBtnUp[which].store(cur + 1, std::memory_order_relaxed);
                    _suppressBtnUpUntilNs[which].store(now + 180ull * 1000ull * 1000ull, std::memory_order_relaxed);
                }
            }
            if (panelCh && _mode == PanelModeMouse && _trusted && _eventTapActive) {
                [_inject button:which pressed:down];
            }
            break;
        }
        default: return;
    }
    [self updateMonitor];
}

#pragma mark Joystick -> pointer / keys

- (void)onTick:(NSTimer*)t {
    CFTimeInterval now = CACurrentMediaTime();
    double dt = std::min(0.05, now - _lastTick);
    _lastTick = now;
    if (_mode == PanelModeOff) return;

    double nx = (_joyX - 64) / 63.0;
    double ny = (_joyY - 64) / 63.0;
    if (_invertY) ny = -ny;
    nx = std::clamp(nx, -1.0, 1.0);
    ny = std::clamp(ny, -1.0, 1.0);

    if (!_trusted) return;

    if (_mode == PanelModeMouse) {
        if (!_eventTapActive) return; // hardware USB mouse is already moving the pointer natively
        auto shape = [](double n) {
            const double dead = 0.10;
            double a = std::fabs(n);
            if (a < dead) return 0.0;
            a = (a - dead) / (1.0 - dead);
            double v = 0.12 * a + 0.88 * a * a;   // gentle near the centre, fast at the edge
            return n < 0 ? -v : v;
        };
        double maxSpeed = 150.0 + _mouseSpeed * 260.0; // points / second at full deflection
        double dx = shape(nx) * maxSpeed * dt;
        double dy = shape(ny) * maxSpeed * dt;
        if (dx != 0.0 || dy != 0.0) [_inject moveByDX:dx dy:dy];
        return;
    }

    // Library mode: dominant axis -> arrow key with speed-dependent auto-repeat
    const double threshold = 0.40;
    int key = -1;
    double mag = 0;
    if (std::fabs(ny) >= std::fabs(nx) && std::fabs(ny) > threshold) { key = ny > 0 ? 125 /*down*/ : 126 /*up*/; mag = std::fabs(ny); }
    else if (std::fabs(nx) > threshold)                              { key = nx > 0 ? 124 /*right*/ : 123 /*left*/; mag = std::fabs(nx); }

    if (key < 0) { _heldKey = -1; return; }
    if (key != _heldKey) {
        _heldKey = key;
        [_inject tapKey:(CGKeyCode)key];
        _nextRepeat = now + 0.38;                      // initial delay before auto-repeat
        return;
    }
    if (now >= _nextRepeat) {
        [_inject tapKey:(CGKeyCode)key];
        double depth = std::clamp((mag - threshold) / (1.0 - threshold), 0.0, 1.0);
        double slow = 0.30 / (0.4 + _libSpeed * 0.2);  // interval at the threshold
        double fast = 0.045;                           // interval at full deflection
        double interval = slow + (fast - slow) * depth;
        _nextRepeat = now + std::max(0.03, interval);
    }
}

#pragma mark UI construction

- (NSTextField*)labelWithText:(NSString*)text font:(NSFont*)font {
    NSTextField* l = [NSTextField labelWithString:text];
    l.font = font;
    return l;
}

- (void)buildMenuBar {
    _statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSMenu* menu = [NSMenu new];
    NSMenuItem* head = [menu addItemWithTitle:@"Hercules DJ Control MP3" action:nil keyEquivalent:@""];
    head.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];

    NSArray* titles = @[ @"Off (pass through to DJ software)", @"Mouse (joystick = pointer, LOAD = clicks)", @"Library (joystick browses songs)" ];
    NSMutableArray* items = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; ++i) {
        NSMenuItem* it = [menu addItemWithTitle:titles[i] action:@selector(modeMenuClicked:) keyEquivalent:@""];
        it.target = self;
        it.tag = i;
        [items addObject:it];
    }
    _modeMenuItems = items;
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem* open = [menu addItemWithTitle:@"Open Control Panel…" action:@selector(showWindow:) keyEquivalent:@","];
    open.target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit" action:@selector(quit:) keyEquivalent:@"q"].target = self;
    _statusItem.menu = menu;
}

- (void)quit:(id)sender { [NSApp terminate:nil]; }

- (void)buildWindow {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 460)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Hercules DJ Control MP3 — Control Panel";
    _window.releasedWhenClosed = NO;
    _window.delegate = self;

    NSStackView* root = [NSStackView stackViewWithViews:@[]];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 10;
    root.edgeInsets = NSEdgeInsetsMake(18, 20, 18, 20);

    // --- Mode
    [root addArrangedSubview:[self labelWithText:@"Joystick & LOAD buttons" font:[NSFont boldSystemFontOfSize:13]]];
    NSArray* titles = @[ @"Off — send everything to the DJ software",
                         @"Mouse — joystick moves the pointer, LOAD A = left click, LOAD B = right click",
                         @"Library — joystick browses the song library (arrow keys)" ];
    NSMutableArray* radios = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; ++i) {
        NSButton* r = [NSButton radioButtonWithTitle:titles[i] target:self action:@selector(modeRadioClicked:)];
        r.tag = i;
        [radios addObject:r];
        [root addArrangedSubview:r];
    }
    _modeRadios = radios;
    NSTextField* hint = [self labelWithText:@"In Library mode LOAD A / LOAD B still load the selected track into deck A / B." font:[NSFont systemFontOfSize:11]];
    hint.textColor = NSColor.secondaryLabelColor;
    [root addArrangedSubview:hint];

    // --- Sliders
    [root addArrangedSubview:[self separator]];
    _mouseSpeedSlider = [NSSlider sliderWithValue:_mouseSpeed minValue:1 maxValue:10 target:self action:@selector(mouseSpeedChanged:)];
    _libSpeedSlider = [NSSlider sliderWithValue:_libSpeed minValue:1 maxValue:10 target:self action:@selector(libSpeedChanged:)];
    [root addArrangedSubview:[self rowWithLabel:@"Pointer speed" control:_mouseSpeedSlider]];
    [root addArrangedSubview:[self rowWithLabel:@"Library scroll speed" control:_libSpeedSlider]];
    _invertCheck = [NSButton checkboxWithTitle:@"Invert joystick up / down" target:self action:@selector(invertChanged:)];
    _invertCheck.state = _invertY ? NSControlStateValueOn : NSControlStateValueOff;
    [root addArrangedSubview:_invertCheck];

    // --- Status
    [root addArrangedSubview:[self separator]];
    _deviceLabel = [self labelWithText:@"" font:[NSFont systemFontOfSize:12]];
    _accessLabel = [self labelWithText:@"" font:[NSFont systemFontOfSize:12]];
    _accessButton = [NSButton buttonWithTitle:@"Grant Accessibility access…" target:self action:@selector(openAccessibilitySettings:)];
    _mouseBlockLabel = [self labelWithText:@"" font:[NSFont systemFontOfSize:12]];
    _inputMonButton = [NSButton buttonWithTitle:@"Grant Input Monitoring access…" target:self action:@selector(openInputMonitoringSettings:)];
    [root addArrangedSubview:_deviceLabel];
    [root addArrangedSubview:_accessLabel];
    [root addArrangedSubview:_accessButton];
    [root addArrangedSubview:_mouseBlockLabel];
    [root addArrangedSubview:_inputMonButton];

    _monitorLabel = [self labelWithText:@"" font:[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular]];
    [root addArrangedSubview:[self labelWithText:@"Live monitor" font:[NSFont boldSystemFontOfSize:12]]];
    [root addArrangedSubview:_monitorLabel];

    // --- Login
    [root addArrangedSubview:[self separator]];
    _loginCheck = [NSButton checkboxWithTitle:@"Start Control Panel at login" target:self action:@selector(loginChanged:)];
    _loginCheck.hidden = ![self loginItemSupported];
    [root addArrangedSubview:_loginCheck];

    _window.contentView = [NSView new];
    [_window.contentView addSubview:root];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    NSView* cv = _window.contentView;
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor],
        [root.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor],
        [root.topAnchor constraintEqualToAnchor:cv.topAnchor],
        [root.bottomAnchor constraintEqualToAnchor:cv.bottomAnchor],
        [cv.widthAnchor constraintGreaterThanOrEqualToConstant:520],
    ]];
    [_window layoutIfNeeded];
    [_window setContentSize:cv.fittingSize];
    [_window center];
    [self updateMonitor];
}

- (NSView*)separator {
    NSBox* box = [NSBox new];
    box.boxType = NSBoxSeparator;
    [box.widthAnchor constraintEqualToConstant:480].active = YES;
    return box;
}

- (NSView*)rowWithLabel:(NSString*)text control:(NSControl*)control {
    NSTextField* l = [self labelWithText:text font:[NSFont systemFontOfSize:13]];
    [l.widthAnchor constraintEqualToConstant:150].active = YES;
    [control.widthAnchor constraintEqualToConstant:300].active = YES;
    NSStackView* row = [NSStackView stackViewWithViews:@[ l, control ]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.spacing = 10;
    return row;
}

- (void)showWindow:(id)sender {
    [self refreshStatus];
    [self updateMonitor];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

@end

int main(int /*argc*/, const char* /*argv*/[]) {
    @autoreleasepool {
        NSApplication* app = NSApplication.sharedApplication;
        AppDelegate* delegate = [AppDelegate new];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
