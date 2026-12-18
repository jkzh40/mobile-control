// Copied from everlof/attrapp at 56adc6d, experiments/clock/attrapp-clock.m.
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

// Moves the app's wall clock, lets it run faster, slower or not at all, and sets its time zone. The monotonic clocks
// that timers, animations and `ContinuousClock` go by are left alone.
//
// Where "now" comes from, as attrapp read it in the iOS 27.2 runtime:
//   - Swift's `Date()`, `NSDate` and `CFAbsoluteTimeGetCurrent` call `clock_gettime(CLOCK_REALTIME)` in libsystem_c
//     through a stub that interposing reaches.
//   - libsystem_c's `clock_gettime(CLOCK_REALTIME)`, `clock_gettime_nsec_np(CLOCK_REALTIME)` and `time()` call its own
//     `gettimeofday` inside the image, where interposing does not reach. So each of the four is replaced for callers
//     in other images, for CLOCK_REALTIME only. Replacing `__commpage_gettimeofday` would move CLOCK_MONOTONIC too,
//     which libsystem_c derives from it.
//   - `ContinuousClock`, `SuspendingClock`, `ProcessInfo.systemUptime`, `CACurrentMediaTime` and `DispatchTime` read
//     raw or mach clocks, which stay the Mac's.
//   - libdispatch reads the wall clock for its wall-clock timers and hands the kernel an absolute deadline on the
//     kernel's clock. So libdispatch keeps the real clock, and `dispatch_walltime`, which turns a wall-clock time into
//     such a deadline, takes the moved one and turns it back. CoreFoundation arms its midnight timer, behind
//     NSCalendarDayChangedNotification, through it.
//   - `pthread_cond_timedwait` compares its deadline with the kernel's clock, so a deadline on the moved clock
//     (`NSCondition.wait(until:)`) is turned back the same way.
//
// The state is the file Library/mobile-control/clock.json in the simulator's data folder, which
// SIMULATOR_SHARED_RESOURCES_DIRECTORY names. Core's SimulatorClock writes it, and the library reads it at launch and
// on each dev.local.mobilecontrol.clock notification:
//   {"device": {"offset": SECONDS, "anchor": UNIX SECONDS, "rate": 1.0, "zone": "Europe/Stockholm"}, "apps": {BUNDLE: {…}}}
// "device" is for every app with the library, an entry under "apps" for that app alone. The moved clock is
//   moved(real) = real + offset + (rate - 1) * (real - anchor)
// Notify states would not keep it: notifyd forgets a name's state while no process has it registered, so a clock set
// before the app launches would be lost.
//
// The time zone goes into the process's TZ, where Foundation and the C library look before /etc/localtime, which in a
// simulator is the Mac's. After the state, Core posts com.apple.system.clock_set, com.apple.system.timezone and
// SignificantTimeChangeNotification, and CoreFoundation and UIKit post the notifications an app observes.
//
// On a phone SpringBoard posts SignificantTimeChangeNotification at midnight and when daylight saving time begins or
// ends. Nothing would for a moved clock, so the library calls UIKit's handler, in this app only, at the moved clock's
// midnight and the time zone's transitions.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <notify.h>
#include <os/lock.h>
#include <pthread.h>
#include <sys/time.h>
#include <time.h>

#define NSEC 1000000000LL

typedef struct {
    BOOL moved;            // the clock is not the Mac's
    int64_t offset;        // nanoseconds
    int64_t anchor;        // nanoseconds since 1970, real
    int64_t rate;          // thousandths
    char zone[64];         // empty for the zone the app would have had
    BOOL perApp;
} Setting;

static Setting Now = {.rate = 1000};
static os_unfair_lock Lock = OS_UNFAIR_LOCK_INIT;
static uintptr_t DispatchStart, DispatchEnd;
static NSString *StatePath, *Bundle;
static char *OriginalZone;
static char Applied[64];
// The first Zone always sets TZ, so that a clock without a zone gives the app the zone it launched with.
static BOOL ZoneApplied;
static dispatch_queue_t Queue;
static dispatch_source_t Turn;

static void Say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void Say(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSLog(@"mobile-control-clock: %@", text);
}

static Setting Current(void) {
    os_unfair_lock_lock(&Lock);
    Setting setting = Now;
    os_unfair_lock_unlock(&Lock);
    return setting;
}

static int64_t Moved(Setting s, int64_t real) {
    if (!s.moved) return real;
    __int128 extra = (__int128)(s.rate - 1000) * (real - s.anchor) / 1000;
    return real + s.offset + (int64_t)extra;
}

// The real time at which the moved clock shows `moved`: INT64_MAX when it never will (a stopped clock), INT64_MIN when
// it already has.
static int64_t Real(Setting s, int64_t moved) {
    if (!s.moved) return moved;
    if (s.rate <= 0) return moved <= s.anchor + s.offset ? INT64_MIN : INT64_MAX;
    __int128 real = ((__int128)(moved - s.offset) * 1000 + (__int128)(s.rate - 1000) * s.anchor) / s.rate;
    return real > INT64_MAX ? INT64_MAX : real < INT64_MIN ? INT64_MIN : (int64_t)real;
}

static int64_t Floor(int64_t value, int64_t by) {
    return value / by - (value % by < 0);
}

static struct timespec Spec(int64_t nanoseconds) {
    return (struct timespec){.tv_sec = Floor(nanoseconds, NSEC), .tv_nsec = nanoseconds - Floor(nanoseconds, NSEC) * NSEC};
}

static int64_t RealNow(void) {
    struct timespec now;
    clock_gettime(CLOCK_REALTIME, &now);     // inside the interposing image: the real one
    return (int64_t)now.tv_sec * NSEC + now.tv_nsec;
}

// The replacements. Each asks the real function first and moves only the wall clock's answer.

static int ClockGettime(clockid_t clock, struct timespec *spec) {
    int result = clock_gettime(clock, spec);
    if (result == 0 && clock == CLOCK_REALTIME && spec)
        *spec = Spec(Moved(Current(), (int64_t)spec->tv_sec * NSEC + spec->tv_nsec));
    return result;
}

static int Gettimeofday(struct timeval *value, void *zone) {
    int result = gettimeofday(value, zone);
    if (result == 0 && value) {
        struct timespec moved = Spec(Moved(Current(), (int64_t)value->tv_sec * NSEC + (int64_t)value->tv_usec * 1000));
        value->tv_sec = moved.tv_sec;
        value->tv_usec = (suseconds_t)(moved.tv_nsec / 1000);
    }
    return result;
}

static time_t Time(time_t *out) {
    time_t now = (time_t)Floor(Moved(Current(), RealNow()), NSEC);
    if (out) *out = now;
    return now;
}

static uint64_t ClockGettimeNsec(clockid_t clock) {
    uint64_t value = clock_gettime_nsec_np(clock);
    uintptr_t caller = (uintptr_t)__builtin_return_address(0);
    if (value && clock == CLOCK_REALTIME && !(caller >= DispatchStart && caller < DispatchEnd))
        value = (uint64_t)Moved(Current(), (int64_t)value);
    return value;
}

static dispatch_time_t Walltime(const struct timespec *when, int64_t delta) {
    Setting s = Current();
    if (!s.moved) return dispatch_walltime(when, delta);
    int64_t moved = when ? (int64_t)when->tv_sec * NSEC + when->tv_nsec : Moved(s, RealNow()), target;
    if (__builtin_add_overflow(moved, delta, &target)) return DISPATCH_TIME_FOREVER;
    int64_t real = Real(s, target);
    if (real == INT64_MAX) return DISPATCH_TIME_FOREVER;
    if (real == INT64_MIN) real = RealNow();
    struct timespec spec = Spec(real);
    return dispatch_walltime(&spec, 0);
}

static int CondTimedwait(pthread_cond_t *condition, pthread_mutex_t *mutex, const struct timespec *deadline) {
    Setting s = Current();
    if (!s.moved || !deadline) return pthread_cond_timedwait(condition, mutex, deadline);
    int64_t real = Real(s, (int64_t)deadline->tv_sec * NSEC + deadline->tv_nsec);
    if (real == INT64_MIN) real = RealNow();
    // A stopped clock never reaches the deadline: wait a century of real time.
    if (real == INT64_MAX) real = RealNow() + 100LL * 365 * 86400 * NSEC;
    struct timespec spec = Spec(real);
    return pthread_cond_timedwait(condition, mutex, &spec);
}

__attribute__((used, section("__DATA,__interpose"))) static const struct {
    const void *replacement;
    const void *original;
} Interposed[] = {
    {(const void *)ClockGettime, (const void *)clock_gettime},
    {(const void *)Gettimeofday, (const void *)gettimeofday},
    {(const void *)Time, (const void *)time},
    {(const void *)ClockGettimeNsec, (const void *)clock_gettime_nsec_np},
    {(const void *)Walltime, (const void *)dispatch_walltime},
    {(const void *)CondTimedwait, (const void *)pthread_cond_timedwait},
};

// The state in the simulator.

static NSDictionary *Entry(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static Setting Read(void) {
    Setting s = {.rate = 1000};
    NSData *data = StatePath ? [NSData dataWithContentsOfFile:StatePath] : nil;
    NSDictionary *all = Entry(data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil);
    NSDictionary *mine = Bundle ? Entry(Entry(all[@"apps"])[Bundle]) : nil, *chosen = mine ?: Entry(all[@"device"]);
    if (!chosen) return s;
    s.perApp = mine != nil;
    s.offset = llround([chosen[@"offset"] doubleValue] * NSEC);
    s.anchor = [chosen[@"anchor"] longLongValue] * NSEC;
    s.rate = chosen[@"rate"] ? llround([chosen[@"rate"] doubleValue] * 1000) : 1000;
    NSString *zone = [chosen[@"zone"] isKindOfClass:NSString.class] ? chosen[@"zone"] : nil;
    if (zone) snprintf(s.zone, sizeof s.zone, "%s", zone.UTF8String);
    s.moved = s.offset != 0 || s.rate != 1000;
    return s;
}

// The simulator's data folder, as every process in it is told. An app's home is inside it.
static NSString *DeviceFolder(void) {
    const char *named = getenv("SIMULATOR_SHARED_RESOURCES_DIRECTORY");
    if (named) return @(named);
    NSRange containers = [NSHomeDirectory() rangeOfString:@"/Containers/"];
    return containers.location == NSNotFound ? nil : [NSHomeDirectory() substringToIndex:containers.location];
}

static void Zone(const char *zone) {
    if (ZoneApplied && !strcmp(zone, Applied)) return;
    if (zone[0]) setenv("TZ", zone, 1);
    else if (OriginalZone) setenv("TZ", OriginalZone, 1);
    else unsetenv("TZ");
    tzset();
    snprintf(Applied, sizeof Applied, "%s", zone);
    ZoneApplied = YES;
}

static BOOL Load(void) {
    Setting s = Read();
    os_unfair_lock_lock(&Lock);
    BOOL changed = s.moved != Now.moved || s.offset != Now.offset || s.anchor != Now.anchor || s.rate != Now.rate ||
                   s.perApp != Now.perApp || strcmp(s.zone, Now.zone);
    Now = s;
    os_unfair_lock_unlock(&Lock);
    Zone(s.zone);
    return changed;
}

static NSString *Describe(Setting s) {
    NSDate *moved = [NSDate dateWithTimeIntervalSince1970:(double)Moved(s, RealNow()) / NSEC];
    return [NSString stringWithFormat:@"%@ (%@): offset %.3f s, rate %.3f, zone %s", moved, s.perApp ? @"this app's" : @"every app's",
                                      (double)s.offset / NSEC, (double)s.rate / 1000, s.zone[0] ? s.zone : "as it was"];
}

// The zone a setting gives: its own, or the one the app launched with, from its TZ or the link /etc/localtime, as
// Foundation finds it. Foundation's own answer may not be reset yet.
static NSTimeZone *ZoneOf(Setting s) {
    NSTimeZone *zone = s.zone[0] ? [NSTimeZone timeZoneWithName:@(s.zone)] : nil;
    if (!zone && OriginalZone) zone = [NSTimeZone timeZoneWithName:@(OriginalZone)];
    char link[1024];
    ssize_t length = zone ? 0 : readlink("/etc/localtime", link, sizeof link - 1);
    if (length > 0) {
        link[length] = 0;
        char *name = strstr(link, "zoneinfo/");
        if (name) zone = [NSTimeZone timeZoneWithName:@(name + strlen("zoneinfo/"))];
    }
    return zone ?: [NSTimeZone timeZoneForSecondsFromGMT:0];
}

// The local day as CoreFoundation counts it for NSCalendarDayChangedNotification: (seconds + offset from GMT) / 86400.
static long long Day(Setting s, int64_t real) {
    NSDate *moved = [NSDate dateWithTimeIntervalSince1970:(double)Moved(s, real) / NSEC];
    return (long long)floor((moved.timeIntervalSince1970 + [ZoneOf(s) secondsFromGMTForDate:moved]) / 86400);
}

// UIKit's handler for SignificantTimeChangeNotification: the time zone reset, UIKit's private notification, then
// -[UIApplication significantTimeChange], which tells the delegate and posts the public notification.
static void SignificantTimeChange(void) {
    Class kind = NSClassFromString(@"UIApplication");
    SEL shared = NSSelectorFromString(@"sharedApplication"), handler = NSSelectorFromString(@"significantTimeChange");
    id application = kind ? ((id (*)(id, SEL))objc_msgSend)(kind, shared) : nil;
    [NSTimeZone resetSystemTimeZone];
    [NSNotificationCenter.defaultCenter postNotificationName:@"_UIApplicationSignificantTimeChangeNotification" object:application];
    if ([application respondsToSelector:handler]) ((void (*)(id, SEL))objc_msgSend)(application, handler);
    Say(@"significant time change at %@", Describe(Current()));
}

// Arms Turn for the moved clock's next midnight or daylight saving transition, whichever comes first.
static void Arm(void) {
    Setting s = Current();
    if (!s.moved || s.rate <= 0) {
        dispatch_source_set_timer(Turn, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        return;
    }
    NSTimeZone *zone = ZoneOf(s);
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = zone;
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(double)Moved(s, RealNow()) / NSEC];
    NSDate *midnight = [calendar startOfDayForDate:[calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:now options:0]];
    NSDate *transition = [zone nextDaylightSavingTimeTransitionAfterDate:now];
    NSDate *next = transition && [transition compare:midnight] == NSOrderedAscending ? transition : midnight;
    double seconds = MAX(0, next.timeIntervalSince1970 - now.timeIntervalSince1970) * 1000 / (double)s.rate;
    dispatch_source_set_timer(Turn, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC)), DISPATCH_TIME_FOREVER, NSEC / 20);
}

// CoreFoundation posts NSCalendarDayChangedNotification itself when the clock is set back over midnight, when the time
// zone moves the day either way, and when its midnight timer fires. On a phone that timer catches a clock set forward
// over midnight, since the kernel's own clock passed its deadline. Here only this app's clock moved, so the library
// posts the notification in that one case, before the frameworks hear Core's notifications.
static void Changed(void) {
    Setting before = Current();
    if (!Load()) return;
    Setting after = Current();
    int64_t real = RealNow();
    dispatch_async(dispatch_get_main_queue(), ^{
        Say(@"now %@", Describe(after));
        if (Day(after, real) > Day(before, real)) {
            [NSNotificationCenter.defaultCenter postNotificationName:NSCalendarDayChangedNotification object:nil];
            Say(@"the day went forward: NSCalendarDayChangedNotification");
        }
        Arm();
    });
}

__attribute__((constructor)) static void TakeTheClock(void) {
    Dl_info info;
    if (dladdr((const void *)dispatch_walltime, &info) && info.dli_fbase) {
        unsigned long size = 0;
        uint8_t *start = getsegmentdata((const struct mach_header_64 *)info.dli_fbase, "__TEXT", &size);
        DispatchStart = (uintptr_t)start;
        DispatchEnd = (uintptr_t)start + size;
    }
    Bundle = NSBundle.mainBundle.bundleIdentifier;
    StatePath = [DeviceFolder() stringByAppendingPathComponent:@"Library/mobile-control/clock.json"];
    if (getenv("TZ")) OriginalZone = strdup(getenv("TZ"));
    Load();
    Queue = dispatch_queue_create("dev.local.mobilecontrol.clock", DISPATCH_QUEUE_SERIAL);
    int token;
    uint32_t status = notify_register_dispatch("dev.local.mobilecontrol.clock", &token, Queue, ^(int which) { Changed(); });
    Turn = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(Turn, ^{
        SignificantTimeChange();
        Arm();
    });
    dispatch_source_set_timer(Turn, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    dispatch_resume(Turn);
    dispatch_async(dispatch_get_main_queue(), ^{ Arm(); });
    Say(@"in %@: %@; state in %@; notify %u", Bundle, Describe(Current()), StatePath, status);
}
