# Simulator stand-ins

A stand-in fills a gap that every Simulator has: no network recording, a
clock that only the Mac sets, no battery or Low Power Mode, no Bluetooth.
The stand-ins come from [everlof/attrapp](https://github.com/everlof/attrapp)
at commit `56adc6d`. Each one has an issue: network (#155), clock (#156),
phone and pad state (#157) and Bluetooth (#158). This page holds the
architecture they share (#154).

## Parts and owners

A stand-in has up to three parts. Each part has one owner.

| Part | What it does | Owner |
| --- | --- | --- |
| Controller | Sets the state from the Mac: `simctl spawn` (`notifyutil`, `defaults`, `log config`), or a state file in the simulator's data folder | `MobileControlCore`, as a simulator step in `DeviceSteps`, like `biometric` |
| Library | Goes into the app under test with `DYLD_INSERT_LIBRARIES`. It reads the state and answers the framework the app calls | `StandIns/<name>/` |
| Host | A process on the Mac that the library reaches over TCP. Only Bluetooth has one | `StandIns/bluetooth/host`, a sidecar that Core does not start or stop |

The rules:

1. A controller that needs only `simctl` is a `DeviceSteps` case. It works
   in plans, the CLI and MCP, and needs no library. Low Power Mode, thermal
   state, memory warnings and the network recording switch are such steps.
2. A library lives in `StandIns/<name>/`, outside the runner and the host
   app. `StandIns/build` builds it for the iOS Simulator into
   `.build/stand-ins/<name>.dylib`. The runner and the host app never link
   it. A library is Objective-C or C. It is a new runtime boundary: it runs
   inside the app under test, so it can use neither Core nor
   `MobileControlKit`.
3. Core owns one launch contract: `"standIns": ["network"]` in a plan, or
   in a `launch` step. `StandInLibraries` resolves each name to its library,
   builds it when a file in its folder is newer, and joins the libraries into
   `DYLD_INSERT_LIBRARIES` with `:` after any value the launch's environment
   gives. A launch with stand-ins fails on a device. The second library that
   ships reshapes the contract if it needs to.
4. A state file that Core writes and a library reads is a contract in two
   languages. A Swift test compares Core's writer with a fixture in
   `StandIns/<name>/`. The library's check on a simulator reads the same
   fixture.
5. A plan names a Bluetooth host by its address in the launch environment.
   Core starts no host. When a plan needs Core to own the host's lifecycle,
   that change moves it into the session.

`StandIns/probe` is the library that proves the route. It logs at load and
puts the label `mobile-control-probe loaded` in the app's key window.
[Examples/stand-in-probe.json](../Examples/stand-in-probe.json) waits for
that label in Settings:

```sh
StandIns/build probe
mobile-control run Examples/stand-in-probe.json --device "iPhone 17 Pro" \
    --var PROBE="$PWD/.build/stand-ins/probe.dylib"
```

A new Xcode or runtime that stops the route fails that plan.

## Network recording

CFNetwork keeps a HAR 1.2 entry for each request of a process: headers,
bodies, timings and the server's address. It logs each entry as JSON to the
unified log, subsystem `com.apple.CFNetwork`, category `HAR`. It does so when
three things hold:

1. Its preference `har-capture-global` in `com.apple.CFNetwork` is a later
   date. It reads the simulator's preferences again on the notification
   `com.apple.CFNetwork.har-capture-update`.
2. The log keeps the category. The runtime's logging profile turns it off.
3. The process has `get-task-allow`. A simulator app lacks it.
   `StandIns/network` answers yes when CFNetwork, and only CFNetwork, asks.

`networkRecording` with `enabled: true` sets the first two, writes when it
started, and tells running apps. `har` reads the log since then with
`log show` and writes `NN-<id>.har`. `enabled: false` undoes the first two.

```sh
Examples/apps/build Fetch
mobile-control install .build/apps/Fetch.app --device "iPhone 17 Pro"
mobile-control run Examples/network-har.json --device "iPhone 17 Pro"
mobile-control network record true      # the same steps from the shell
mobile-control network har dev.local.mobilecontrol.fetch
```

[Examples/network-har.json](../Examples/network-har.json) launches the
Fetch app with the stand-in, loads `https://example.com/` and writes a HAR
with that request, its status 200 and its body.

- TLS is untouched. CFNetwork logs the body after it decrypts it for the app,
  so certificate pinning still runs.
- An entry keeps a body up to 1 MiB, `har-body-size-limit`. CFNetwork's own
  default is 1 KiB. `content.size` keeps the whole size. A 5.3 MB text
  response logs 1.1 MB in 36 lines at 1 MiB, and 5.8 MB in 178 lines with
  no cut. `log show` reads either in 0.9 s.
- A binary body is base64 with `encoding: base64`.
- Each entry has `_process`, the name of the process that logged it. With a
  `bundleIdentifier`, `har` keeps the app's entries and those that another
  process, such as `nsurlsessiond`, made for it.
- A recording ends after a day without `enabled: false`.
- `har` fails when it finds no request. An app launched without the stand-in
  gets no entries. So do loads in Safari or a web view, which WebKit's
  networking process makes.

### On a device

A development-signed app has `get-task-allow`, so a device needs no library.
mobile-control cannot set the preference there, so `networkRecording` and
`har` fail on a device and name the device route: a run with Instruments'
Network template (docs/plans.md § Traces), then a HAR export of its trace.

```sh
mobile-control run plan.json --device <UDID> --trace Network
mkdir -p har
xcrun xctrace export --input <the report's trace> --har --output har
```

- The plan's app must be development-signed, as for any `--trace`.
- `xctrace export --har` fails when the output folder does not exist.
- Without `--no-prompt`, which `--trace` passes, `xctrace record` with this
  template waits for Enter at a privacy prompt.

On an 11-inch iPad Pro (4th generation), iPadOS 27.2.1, Xcode 27.2, a run
with `--trace Network` that launched a development-signed app wrote a trace
whose HAR held that app's requests, with statuses and bodies.

## Clock

A simulator app reads the Mac's clock and the Mac's time zone, and nothing
in a simulator moves either for one app. `StandIns/clock` does, in an app
launched with `standIns: ["clock"]`:

- It answers `clock_gettime`, `gettimeofday`, `time` and
  `clock_gettime_nsec_np` for `CLOCK_REALTIME` with the moved clock. `Date()`,
  `NSDate` and `CFAbsoluteTimeGetCurrent` read them.
- It turns `dispatch_walltime` and `pthread_cond_timedwait` deadlines back to
  the real clock, so wall-clock timers fire on time.
- The monotonic clocks stay the Mac's: `ContinuousClock`,
  `CACurrentMediaTime`, `DispatchTime` and mach time. Animations and timers
  run as before.
- It sets `TZ` in the app, where Foundation looks first.
- At the moved clock's midnight and at a daylight saving transition, it calls
  UIKit's handler for a significant time change, as SpringBoard's
  notification would on a phone.

A `clock` step moves the clock. It applies `reset`, `zone`, `now`, `shift`
and `rate` in that order, and the clock runs on from where it shows.

```json
{"action": "clock", "zone": "Europe/Stockholm", "now": "2027-03-28T01:59:50"}
{"action": "clock", "shift": "+1d"}
{"action": "clock", "rate": 0}
{"action": "clock", "reset": true}
```

- `now` is an ISO date. Without an offset, it is local time in the clock's
  zone, or else the Mac's.
- `shift` is a signed amount in `s`, `m`, `h`, `d` or `w`, such as `-1h30m`.
- `rate` is seconds of the app's clock per real second. `0` stops it, which
  keeps screenshots of the time stable.
- With `bundleIdentifier`, the step moves that app's own clock. Without it,
  it moves the clock of every app without its own.
- `reset` makes the changes after it start from the Mac's time, rate and
  zone. Without `bundleIdentifier`, it also ends each app's own clock. With
  `bundleIdentifier` and no other change, the app follows the clock of every
  app again, not the Mac's.
- The simulator keeps the clock across launches and boots. Reset it in
  `finally`. A shut-down simulator takes the change at its next boot.

Core writes the state to `Library/mobile-control/clock.json` in the
simulator's data folder, and posts `dev.local.mobilecontrol.clock`, on which
the library reads it again. An entry is `{offset, anchor, rate, zone}`, and
the app's clock is `real + offset + (rate - 1) * (real - anchor)` in seconds
since 1970. `StandIns/clock/clock.json` is the fixture. Core then posts what
a phone posts: `com.apple.system.clock_set` when the clock moved,
`com.apple.system.timezone` when the zone changed, and
`SignificantTimeChangeNotification`. CoreFoundation and UIKit turn them into
`NSSystemClockDidChange`, `NSSystemTimeZoneDidChange` and
`UIApplication.significantTimeChangeNotification`.

```sh
Examples/apps/build Clock
mobile-control install .build/apps/Clock.app --device "iPhone 17 Pro"
mobile-control run Examples/clock-summer-time.json --device "iPhone 17 Pro"
mobile-control clock --zone Europe/Stockholm --now 2027-03-28T01:59:50   # the same step from the shell
mobile-control clock --reset
```

[Examples/clock-summer-time.json](../Examples/clock-summer-time.json)
launches the Clock app with the stand-in and sets Stockholm ten seconds
before daylight saving time begins. The app shows 01:59:5x at UTC+01:00,
then 03:00:00 at UTC+02:00, and counts two significant time changes: the
step's and the transition's.

With Xcode 27.2, the plan passes on an iPhone 17 Pro and an 11-inch iPad
Pro (M5) simulator with iOS 26.5, and a 13-inch iPad Pro (M5) simulator with
iOS 27.0. On the iPhone 17 Pro:

- After `shift: "+1d"`, the app's wall clock counted 86,406 s since launch
  and `CACurrentMediaTime` counted 6 s.
- The status bar keeps the Mac's time, since SpringBoard has no library. Set
  it with a `statusBar` step's `time`.
- The runner has no library, so `waitStable` and the idle wait keep real
  time. With `rate` 0 and 60, `waitStable` returned in 1.0 s and 0.3 s.
- TLS checks a certificate against the app's clock. A year ahead, a load of
  `https://example.com/` failed with a TLS error, as its certificate expires
  in February 2027. Thirty days ahead, it loaded. An app that pins a
  certificate was not tried.

A device has no route: an app there loads only a library that its team
signed into its bundle. `clock` fails on a device and names Settings >
General > Date & Time.

## Phone and pad state

A simulator has Low Power Mode and a thermal state, but no control sets
them. Its UIKit has no battery: `batteryLevel` is always -1 and
`batteryState` is unknown. A `deviceState` step sets them from the Mac:

```json
{"action": "deviceState", "lowPowerMode": true}
{"action": "deviceState", "thermalState": "serious"}
{"action": "deviceState", "batteryLevel": 12, "batteryState": "discharging"}
{"action": "deviceState", "memoryWarning": true}
{"action": "deviceState", "reset": true}
```

| Field | How | What the app sees | Library |
| --- | --- | --- | --- |
| `lowPowerMode` | The simulator's `notifyutil` sets and posts `com.apple.system.lowpowermode` | `ProcessInfo.isLowPowerModeEnabled` and `NSProcessInfoPowerStateDidChange`. The status bar's battery turns yellow | No |
| `thermalState` | It sets `com.apple.system.thermalpressurelevel`: `nominal` 0, `fair` 10, `serious` 20, `critical` 30 | `ProcessInfo.thermalState` and `thermalStateDidChangeNotification` | No |
| `memoryWarning` | Core touches the file that CoreSimulator names in `SIMULATOR_MEMORY_WARNINGS`, as Simulator.app's menu item does | `didReceiveMemoryWarningNotification`, in every process of the simulator | No |
| `batteryLevel`, `batteryState` | It sets `com.apple.system.powersources.percent`, packed as IOKit's `IOPSGetPercentRemaining` reads it | `UIDevice.batteryLevel`, `batteryState` and their notifications, with monitoring on | `StandIns/battery` |

- The step applies `reset`, `lowPowerMode`, `thermalState`, the battery,
  then `memoryWarning`. It returns the state the simulator then holds, such
  as `Low Power Mode on, thermal state serious, battery 12% discharging`.
- `batteryState` is `charging`, `charged` or `discharging`, as in
  `statusBar`. Without it, the battery is discharging, or charged at 100.
  The app reads them as `.charging`, `.full` and `.unplugged`.
- The battery leaves the status bar as it is. Set the status bar's battery
  with a `statusBar` step.
- `reset` turns Low Power Mode off, the thermal state to nominal and the
  battery to none, which the app reads as -1 and unknown.
- An app launched after Low Power Mode turned on reads it as on, so that
  step may come before the launch.
- The simulator keeps the state until it shuts down. A boot starts with
  none of it. Reset it in `finally`.
- notifyd drops a state that no process registers for. attrapp saw a battery
  set before any app read it disappear. The step reads the states back and
  fails when the battery did not hold. Then launch the app with
  `standIns: ["battery"]` first. With iOS 27.0 the battery held without an
  app.
- On an 11-inch iPad Pro (M5) simulator with iOS 27.0, `serious` and
  `critical` end the runner: runningboardd's thermal condition ends
  testmanagerd's assertion. The app keeps running and sees the state. The
  steps after it fail with `cannot reach the runner` until the state is
  `nominal` or `fair` again. The iPhone 17 Pro simulator keeps the runner at
  each level.

```sh
Examples/apps/build DeviceState
mobile-control install .build/apps/DeviceState.app --device "iPhone 17 Pro"
mobile-control run Examples/device-state.json --device "iPhone 17 Pro"
mobile-control run Examples/memory-warning.json --device "iPhone 17 Pro"
mobile-control device-state --low-power-mode true --thermal-state serious   # the same step from the shell
mobile-control device-state --reset
```

Examples/apps/DeviceState shows the four states and prints each change.
[Examples/device-state.json](../Examples/device-state.json) launches it
with the battery stand-in, turns Low Power Mode on, sets the thermal state
to fair and the battery to 12 %, checks each label, and resets the state in
`finally`. It uses `fair`, since `serious` ends the runner on an iPad
simulator.
[Examples/memory-warning.json](../Examples/memory-warning.json) launches
it with console, sends a memory warning and checks the count. The step's
`console` holds the app's line `Memory warning 1`.

With Xcode 27.2 and iOS 27.0, both plans pass on an iPhone 17 Pro and an
11-inch iPad Pro (M5) simulator.

A device has no route. `deviceState` fails on a device and names Settings >
Battery for Low Power Mode.

## Bluetooth

A simulator's CoreBluetooth reports `unsupported`. `StandIns/bluetooth`
gives an app launched with `standIns: ["bluetooth"]` the central role. A
host on the Mac plays the peripherals over TCP:

- `[CBCentralManager alloc]` returns the library's subclass. An app's own
  subclass is left alone.
- The app gets subclasses of `CBPeripheral`, `CBMutableService` and
  `CBMutableCharacteristic`, so its code runs unchanged.
- `CBManager.authorization` answers allowed always.
- The process shares one TCP connection among its managers. Each manager
  gets only its own events.
- The manager's state is unknown until the host says hello, then powered
  on. It turns powered off when the connection fails or closes, and each
  connected peripheral disconnects.

`MOBILE_CONTROL_BLUETOOTH` in the launch environment names the host as
`host:port`. Without it, the library uses `127.0.0.1:5810`. Core starts no
host, so start one before the plan:

```sh
StandIns/bluetooth/host/peripherals.py &            # the strap in heart-rate-strap.json, on 127.0.0.1:5810
StandIns/bluetooth/host/conformance.py              # 18 checks of the protocol against the running host
Examples/apps/build Pulse
mobile-control install .build/apps/Pulse.app --device "iPhone 17 Pro"
mobile-control run Examples/bluetooth-heart-rate.json --device "iPhone 17 Pro"
```

`StandIns/bluetooth/host/` holds the host's side:

| File | What it is |
| --- | --- |
| [PROTOCOL.md](../StandIns/bluetooth/host/PROTOCOL.md) | The protocol, version 1: JSON lines over TCP. The app sends `op`s, the host sends `event`s. Characteristics are named by GATT handle. Errors are ATT and `CBError` codes |
| `peripherals.py` | A host that plays the peripherals of a JSON file and prints each line in and out with its time |
| `heart-rate-strap.json` | Pulse Strap: a heart rate that moves between 64 and 82 bpm each second, sensor location Chest, a control point, battery 90 % |
| `conformance.py` | Checks any host against the protocol |

A host in another language needs only PROTOCOL.md. A bridge can forward the
requests to a device's own firmware on the Mac.

Examples/apps/Pulse is a heart-rate monitor written as such apps are. It
has a restore identifier and the `bluetooth-central` background mode. It
lists the straps it finds, and a tap on one connects, subscribes to the heart
rate, reads the sensor location and battery, and enables a write to the
control point.
[Examples/bluetooth-heart-rate.json](../Examples/bluetooth-heart-rate.json)
waits for Bluetooth to be on, taps Pulse Strap, and reads the heart rate,
sensor location and battery from the tree. It then writes the control point
and waits for the answer.

With Xcode 27.2, the plan passes on an iPhone 17 Pro simulator with iOS
26.5 and a 13-inch iPad Pro (M5) simulator with iOS 27.0, with
`peripherals.py` on this Mac. `peripherals.py` passes `conformance.py`. On
the iPhone 17 Pro:

- Without the stand-in, Pulse shows `Bluetooth: not supported`.
- Pointed at a port where no host listens, it shows `Bluetooth: off`.
- The restore identifier and the background mode do not break the library.
  The library ignores the restore identifier and never calls
  `willRestoreState`. After 20 s at the Home Screen, the app was still
  connected and showed a new rate 1.2 s after it came back.

Limits:

- Central role only. An app that advertises with `CBPeripheralManager` gets
  nothing.
- No pairing, security, descriptors, L2CAP channels or state restoration.
- A host listens on `127.0.0.1`. Anyone who reaches its port can use its
  peripherals.
- `peripherals.py` plays fixed values and `heartRate` only. A receiver that
  streams framed messages, such as a GDL 90 ADS-B receiver over Bluetooth
  LE, needs a host that replays recorded frames on a notifying
  characteristic. Such a host was not built. Receivers that send GDL 90
  over Wi-Fi do not use CoreBluetooth, so this stand-in does not apply to
  them.

A device has its own radio, so there the stand-in would matter only to play
repeatable peripherals. A device has no route for the library (see
[Injection routes](#injection-routes)). A launch with `standIns` fails on a
device and names that.

## Code from attrapp

Copy attrapp's library files at commit `56adc6d` into `StandIns/<name>/`.
Keep the MIT notice at the top of each file, and rename its `ATTRAPP_`
variables and `attrapp` paths to `MOBILE_CONTROL_` and `mobile-control`.
attrapp's controllers are Python. Reimplement them in Swift in Core. Each
copied library adds its private calls and its origin to
[internals.md](internals.md). The Bluetooth host stays Python, as attrapp
wrote it. It runs on the Mac outside Core, and the protocol lets a host in
any language replace it.

## Injection routes

Checked with Xcode 27.2 and the iOS 27.0 simulator runtime on an iPhone 17
Pro and an 11-inch iPad Pro (M5) simulator, and on an 11-inch iPad Pro (4th
generation) with iPadOS 27.2.1.

| Route | Simulator | Device |
| --- | --- | --- |
| The runner: `launchEnvironment` through `XCUIApplication` | Loads | Loads in a development-signed app that carries the library |
| `launchConsole`: `simctl launch` with `SIMCTL_CHILD_` variables, or `devicectl --environment-variables` | Loads | Loads in a development-signed app that carries the library |

On a simulator the library is any path on the Mac, since a simulator app
reads the Mac's file system. Only the launched app loads it. The runner and
later launches without the variable do not. The runner route works, so a
stand-in does not need `launchctl setenv`, which reaches every process
the simulator launches afterwards.

On a device, dyld loads the library only when all of these hold:

1. The app has `get-task-allow`, as a Debug build does. Settings ignores the
   variable.
2. The library is signed by the app's team. A library signed by another team,
   or ad hoc, is skipped without an error, and the app starts without it.
3. The library is inside the app's bundle, such as
   `@executable_path/Frameworks/probe.dylib`. Putting it there changes the
   bundle, so the app must be built or signed again with it. A library in
   the app's data container was not tried.

mobile-control never signs an app again, so its stand-ins stay
simulator-only. The launch contract fails on a device and says so. An app's
own Debug build could carry a library, but no stand-in needs that yet.

## Checks

`bin/check` runs `StandIns/build` and `Examples/apps/build`, so a library that stops compiling with a
new Xcode fails the check. It also starts `peripherals.py` on a free port and runs `conformance.py`
against it. A library that looks up private API at run time
breaks its stand-in's plan, not the build, when an Xcode removes that API.
