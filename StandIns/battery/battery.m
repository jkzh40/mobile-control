// Copied from everlof/attrapp at 56adc6d, experiments/state/attrapp-battery.m.
//
// MIT License
//
// Copyright (c) 2026 David Everlöf
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

// Gives a Simulator app a battery. The Simulator's UIKit is built without one:
// `batteryLevel` and `batteryState` read fields that nothing sets, and
// `setBatteryMonitoringEnabled:` is empty, so every app reads -1 and
// UIDeviceBatteryStateUnknown. The battery itself is kept where iOS keeps it,
// in the notify state `com.apple.system.powersources.percent`, packed as
// IOKit's IOPSGetPercentRemaining reads it: the percentage in the low byte,
// charging in bit 17, valid in bit 19, fully charged in bit 21. A
// `deviceState` step sets it from the Mac. With nothing set, the app reads what
// a Simulator gives it.
//
// As on a phone, an app that has not turned monitoring on reads -1 and
// unknown, and the two notifications post only while it is on.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <notify.h>

static const char *Key = "com.apple.system.powersources.percent";
enum { Charging = 1 << 17, Valid = 1 << 19, Full = 1 << 21 };

static uint64_t Packed;
static BOOL Monitoring;

static UIDeviceBatteryState StateOf(uint64_t packed) {
    if (!(packed & Valid)) return UIDeviceBatteryStateUnknown;
    if (packed & Full) return UIDeviceBatteryStateFull;
    return packed & Charging ? UIDeviceBatteryStateCharging : UIDeviceBatteryStateUnplugged;
}

static float LevelOf(uint64_t packed) {
    return packed & Valid ? MIN(packed & 0xff, 100) / 100.0f : -1.0f;
}

static float BatteryLevel(id self, SEL _cmd) {
    return Monitoring ? LevelOf(Packed) : -1.0f;
}

static UIDeviceBatteryState BatteryState(id self, SEL _cmd) {
    return Monitoring ? StateOf(Packed) : UIDeviceBatteryStateUnknown;
}

static BOOL IsMonitoring(id self, SEL _cmd) {
    return Monitoring;
}

static void SetMonitoring(id self, SEL _cmd, BOOL on) {
    Monitoring = on;
}

static void Changed(uint64_t packed) {
    uint64_t before = Packed;
    Packed = packed;
    NSLog(@"mobile-control-battery: the battery is %.2f, state %ld (0x%llx), monitoring %@", LevelOf(packed),
          (long)StateOf(packed), packed, Monitoring ? @"on" : @"off");
    if (!Monitoring) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (StateOf(before) != StateOf(packed))
        [center postNotificationName:UIDeviceBatteryStateDidChangeNotification object:UIDevice.currentDevice];
    if (LevelOf(before) != LevelOf(packed))
        [center postNotificationName:UIDeviceBatteryLevelDidChangeNotification object:UIDevice.currentDevice];
}

static void Replace(SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(UIDevice.class, selector);
    if (method) method_setImplementation(method, replacement);
    else NSLog(@"mobile-control-battery: UIDevice has no %@", NSStringFromSelector(selector));
}

__attribute__((constructor)) static void TakeTheBattery(void) {
    Replace(@selector(batteryLevel), (IMP)BatteryLevel);
    Replace(@selector(batteryState), (IMP)BatteryState);
    Replace(@selector(isBatteryMonitoringEnabled), (IMP)IsMonitoring);
    Replace(@selector(setBatteryMonitoringEnabled:), (IMP)SetMonitoring);
    int token;
    if (notify_register_check(Key, &token) == NOTIFY_STATUS_OK) {
        notify_get_state(token, &Packed);
        notify_cancel(token);
    }
    uint32_t status = notify_register_dispatch(Key, &token, dispatch_get_main_queue(), ^(int which) {
        uint64_t packed = 0;
        notify_get_state(which, &packed);
        Changed(packed);
    });
    NSLog(@"mobile-control-battery: in %@, the battery is %.2f, state %ld (0x%llx), notify %u",
          NSBundle.mainBundle.bundleIdentifier, LevelOf(Packed), (long)StateOf(Packed), Packed, status);
}
