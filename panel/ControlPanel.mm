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
#import <ServiceManagement/ServiceManagement.h>

#include <algorithm>
#include <cmath>

static const SInt32 kUSBVendorProduct = 0x06F8D001;
static const uint8_t kCCLoadDeck1 = 0x1B;
static const uint8_t kCCLoadDeck2 = 0x1C;
static const uint8_t kCCJoystickX = 0x38;
static const uint8_t kCCJoystickY = 0x39;

typedef NS_ENUM(NSInteger, PanelMode) {
    PanelModeOff = 0,
    PanelModeMouse = 1,
    PanelModeLibrary = 2,
};

static NSString* const kDefMode       = @"mode";
static NSString* const kDefMouseSpeed = @"mouseSpeed";
static NSString* const kDefLibSpeed   = @"libraryRepeatSpeed";
static NSString* const kDefInvertY    = @"invertY";
static NSString* const kDefLayers     = @"cueLoopLayers";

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
    int idx = (int)std::round(nx - _px), idy = (int)std::round(ny - _py);
    _px = nx; _py = ny;

    CGEventType type = kCGEventMouseMoved;
    CGMouseButton button = kCGMouseButtonLeft;
    if (_leftDown)       { type = kCGEventLeftMouseDragged;  button = kCGMouseButtonLeft; }
    else if (_rightDown) { type = kCGEventRightMouseDragged; button = kCGMouseButtonRight; }

    CGEventRef ev = CGEventCreateMouseEvent(_src, type, target, button);
    if (!ev) return;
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
    NSButton* _layersCheck;
    NSButton* _loginCheck;
    NSTextField* _deviceLabel;
    NSTextField* _accessLabel;
    NSButton* _accessButton;
    NSTextField* _monitorLabel;
    NSArray<NSMenuItem*>* _modeMenuItems;

    // Model
    PanelMode _mode;
    double _mouseSpeed;     // 1...10
    double _libSpeed;       // 1...10
    BOOL _invertY;
    BOOL _layers;           // driver-side Cue / Loop layers (for djay Pro custom mapping)
    int _joyX, _joyY;       // raw 0...127 (64 = centre)
    BOOL _loadDown[2];
    InputInjector* _inject;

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
    [d registerDefaults:@{ kDefMode: @(PanelModeOff), kDefMouseSpeed: @5.0, kDefLibSpeed: @5.0, kDefInvertY: @NO, kDefLayers: @NO }];
    _mode = (PanelMode)std::clamp((int)[d integerForKey:kDefMode], 0, 2);
    _mouseSpeed = [d doubleForKey:kDefMouseSpeed];
    _libSpeed = [d doubleForKey:kDefLibSpeed];
    _invertY = [d boolForKey:kDefInvertY];
    _layers = [d boolForKey:kDefLayers];
    _joyX = _joyY = 64;
    _heldKey = -1;
    _inject = [InputInjector new];

    [self buildMenuBar];
    [self buildWindow];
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

    if (_mode != PanelModeOff && !AXIsProcessTrusted()) [self promptForAccessibility];
}

- (void)applicationWillTerminate:(NSNotification*)note {
    [_inject releaseAll];
    // Tell the driver to hand everything back to the DJ software right now.
    _mode = PanelModeOff;
    _layers = NO;   // (not persisted) hand every button back to the DJ software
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
    _heldKey = -1;
    _mode = mode;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:kDefMode];
    [self applyModeUI];
    [self sendHeartbeat];
    if (mode != PanelModeOff && !AXIsProcessTrusted()) [self promptForAccessibility];
    [self refreshStatus];
}

- (void)applyModeUI {
    for (NSInteger i = 0; i < (NSInteger)_modeRadios.count; ++i) _modeRadios[i].state = (i == _mode) ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSInteger i = 0; i < (NSInteger)_modeMenuItems.count; ++i) _modeMenuItems[i].state = (i == _mode) ? NSControlStateValueOn : NSControlStateValueOff;
    _mouseSpeedSlider.enabled = (_mode == PanelModeMouse);
    _libSpeedSlider.enabled = (_mode == PanelModeLibrary);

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
- (void)layersChanged:(NSButton*)b {
    _layers = (b.state == NSControlStateValueOn);
    [NSUserDefaults.standardUserDefaults setBool:_layers forKey:kDefLayers];
    [self sendHeartbeat];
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

#pragma mark Status

- (void)refreshStatus {
    BOOL trusted = AXIsProcessTrusted();
    _trusted = trusted;
    _deviceLabel.stringValue = _connected ? @"Controller: connected" : @"Controller: not found (plug it in / check the driver)";
    _deviceLabel.textColor = _connected ? NSColor.systemGreenColor : NSColor.systemOrangeColor;
    if (_mode == PanelModeOff) {
        _accessLabel.stringValue = trusted ? @"Accessibility: allowed" : @"Accessibility: not needed while Off";
        _accessLabel.textColor = NSColor.secondaryLabelColor;
    } else {
        _accessLabel.stringValue = trusted ? @"Accessibility: allowed"
                                           : @"Accessibility: REQUIRED to move the pointer / press keys";
        _accessLabel.textColor = trusted ? NSColor.systemGreenColor : NSColor.systemRedColor;
    }
    _accessButton.hidden = trusted;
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
        if (n->messageID == kMIDIMsgSetupChanged) {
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
    _connected = (newSrc != 0 && newDst != 0);
    [self sendHeartbeat];
    [self refreshStatus];
}

- (void)sendHeartbeat {
    if (!_dest || !_outPort) return;
    const uint8_t msg[] = { 0xF0, 0x7D, 'H', 'D', 'J', 0x01, (uint8_t)_mode, (uint8_t)(_layers ? 0x01 : 0x00), 0xF7 };
    Byte buf[64];
    MIDIPacketList* list = (MIDIPacketList*)buf;
    MIDIPacket* pkt = MIDIPacketListInit(list);
    MIDIPacketListAdd(list, sizeof(buf), pkt, 0, sizeof(msg), msg);
    MIDISend(_outPort, _dest, list);
}

- (void)handleCC:(uint8_t)cc value:(uint8_t)v onPanelChannel:(BOOL)panelCh {
    switch (cc) {
        case kCCJoystickX: _joyX = v; break;
        case kCCJoystickY: _joyY = v; break;
        case kCCLoadDeck1:
        case kCCLoadDeck2: {
            int which = (cc == kCCLoadDeck1) ? 0 : 1;
            BOOL down = v >= 64;
            _loadDown[which] = down;
            if (panelCh && _mode == PanelModeMouse && _trusted) {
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

    // --- Layers
    [root addArrangedSubview:[self separator]];
    [root addArrangedSubview:[self labelWithText:@"Deck buttons 1 – 3" font:[NSFont boldSystemFontOfSize:13]]];
    _layersCheck = [NSButton checkboxWithTitle:@"Cue / Loop layers: Mode Select switches FX → Cue → Loop" target:self action:@selector(layersChanged:)];
    _layersCheck.state = _layers ? NSControlStateValueOn : NSControlStateValueOff;
    [root addArrangedSubview:_layersCheck];
    NSTextField* layersHint = [self labelWithText:@"For djay Pro: also import \"Hercules DJ Control MP3 (Cue-Loop Layers)\" in djay's MIDI settings.\nLeave off for VirtualDJ / Mixxx, which handle layers themselves." font:[NSFont systemFontOfSize:11]];
    layersHint.textColor = NSColor.secondaryLabelColor;
    [root addArrangedSubview:layersHint];

    // --- Status
    [root addArrangedSubview:[self separator]];
    _deviceLabel = [self labelWithText:@"" font:[NSFont systemFontOfSize:12]];
    _accessLabel = [self labelWithText:@"" font:[NSFont systemFontOfSize:12]];
    _accessButton = [NSButton buttonWithTitle:@"Grant Accessibility access…" target:self action:@selector(openAccessibilitySettings:)];
    [root addArrangedSubview:_deviceLabel];
    [root addArrangedSubview:_accessLabel];
    [root addArrangedSubview:_accessButton];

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
