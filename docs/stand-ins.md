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
3. Core gets one launch contract, such as `"standIns": ["clock"]` in a
   plan. It resolves each name to its library, joins the libraries into
   `DYLD_INSERT_LIBRARIES` with `:` after any value the plan's
   `launchEnvironment` gives, and fails on a device. The first library that
   ships builds this contract. The second reshapes it.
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

## Code from attrapp

Copy attrapp's library files at commit `56adc6d` into `StandIns/<name>/`.
Keep the MIT notice at the top of each file, and rename its `ATTRAPP_`
variables and `attrapp` paths to `MOBILE_CONTROL_` and `mobile-control`.
attrapp's controllers are Python. Reimplement them in Swift in Core. Each
copied library adds its private calls and its origin to
[internals.md](internals.md).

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

`bin/check` runs `StandIns/build`, so a library that stops compiling with a
new Xcode fails the check. A library that looks up private API at run time
breaks its stand-in's plan, not the build, when an Xcode removes that API.
