# MobileControl

A standalone XCUITest automation tool for controlling installed iPhone and
iPad apps by bundle identifier. The target app does not need to be built from
source or re-signed. MobileControl's support host and XCTest runner are signed
with your development identity.

MobileControl uses public `XCUIAutomation` APIs to query accessibility elements,
tap, type, swipe, wait for state, capture screenshots, export the accessibility
tree, and run Apple's accessibility audit.

## Requirements

- macOS with full Xcode installed
- Swift 6 or newer (included with current Xcode releases)

Physical-device automation additionally requires an iPhone or iPad paired with
Xcode, Developer Mode enabled, and an Apple Development signing identity and
team. A free Personal Team is normally sufficient for local use, although its
provisioning expires more often than a paid developer account's provisioning.
Simulator automation does not require device pairing or a signing team.

## Setup and destination discovery

The `bin/mobile-control` bootstrap builds the native Swift CLI in release mode on
first use, then executes that binary directly. The CLI is implemented with
Swift Argument Parser; Python is not used.

List the iOS destinations Xcode knows about:

```sh
./bin/mobile-control devices
./bin/mobile-control devices iphone --available-only
```

Device searches match names and UDIDs case-insensitively. Ambiguous searches
report their candidates so you can retry with a full name or UDID. Add `--json`
for stable machine-readable output. Boot a matched simulator by name or UDID
(or use the configured default) with:

```sh
./bin/mobile-control activate-device "iPad (A16)"
./bin/mobile-control wake
```

For physical devices, activation verifies that the device is reachable and
unlocked. Apple does not expose public command-line control to power on or
unlock a physical iPhone or iPad, so a locked device must be handled manually.
Discovery and activation do not change the configured default.

Save a default device or simulator name or UDID and development team ID:

```sh
./bin/mobile-control configure \
  --device "Jack's iPhone" \
  --team ABCDE12345
```

The global configuration is stored at
`$XDG_CONFIG_HOME/mobile-control/config.json`, falling back to
`~/.config/mobile-control/config.json` when `XDG_CONFIG_HOME` is unset. Device
values may be UDIDs or unambiguous names and are stored as stable UDIDs. You can
pass `--device` and `--team` to individual commands to override their configured
defaults.

Build the runner (and sign it when targeting a physical device):

```sh
./bin/mobile-control build
```

For a physical device, keep it unlocked on the first run and accept any trust or
automation prompts. If command-line automatic signing cannot initialize your
account, open **Xcode → Settings → Accounts**, sign in with the Apple ID
associated with the configured team, and let Xcode manage an Apple Development
certificate. Then open `MobileControl.xcodeproj`, select the
`MobileControlHost` target, and choose your team under **Signing & Capabilities**
once. The CLI passes the configured team to both the host and test runner
builds. If the team identifier changes, rerun
`./bin/mobile-control configure --team NEW_TEAM_ID`.

## Find an app's bundle identifier

List every installed app on the configured device:

```sh
./bin/mobile-control apps
```

Search by app name or bundle identifier, or select a different device:

```sh
./bin/mobile-control apps settings
./bin/mobile-control apps com.example --device DEVICE_NAME_OR_UDID
```

Add `--json` to receive a stable JSON array for use in scripts. The bundle
identifier shown by this command is the value used by `XCUIApplication`, for
example `com.apple.Preferences` for Settings.

## Quick commands

Dump the accessibility tree:

```sh
./bin/mobile-control tree com.apple.Preferences --max-depth 8
```

Tap by stable accessibility identifier:

```sh
./bin/mobile-control tap com.example.app \
  --type button --id login.submit
```

Tap by exact label when no identifier is exposed:

```sh
./bin/mobile-control tap com.apple.Preferences \
  --type staticText --label General
```

Type into a field:

```sh
./bin/mobile-control type com.example.app person@example.com \
  --type textField --id login.email
```

Other shortcuts:

```sh
./bin/mobile-control swipe com.example.app up
./bin/mobile-control screenshot com.example.app
./bin/mobile-control see com.example.app
./bin/mobile-control find com.example.app "Sign In"
./bin/mobile-control audit com.example.app
```

### Screen vision

`see` captures the current full-device screen through the existing XCUITest
runner, analyzes the exported image locally with Apple Vision, and prints JSON
containing OCR text, rectangle-based control candidates, contour-based icon
candidates, pixel frames and centers, and normalized frames:

```sh
./bin/mobile-control see com.example.app --no-build
./bin/mobile-control see com.example.app \
  --language en-US --minimum-text-height 0.004
```

Games and other continuously rendering apps may never report an idle state to
XCUITest. Once such an app is visible, bypass activation and capture it directly:

```sh
./bin/mobile-control see com.example.game --current-screen --no-build
```

Frames use screenshot pixels with a top-left origin, matching `tap-at --space
pixels`. The JSON includes the screenshot path under `image.path`, so callers can
retain or inspect the exact input used for recognition.

`find` ranks visible OCR labels with case-, punctuation-, and
diacritic-insensitive fuzzy matching:

```sh
./bin/mobile-control find com.example.app "Continue" --no-build
```

It can also compare detected control and icon crops with a reference image using
Vision feature prints:

```sh
./bin/mobile-control find com.example.app \
  --reference ./ReferenceIcons/settings.png --limit 5 --no-build
```

Pass both a text query and `--reference` to combine the evidence. Reference-image
matching ranks candidates proposed by rectangle and contour detection; it is not
a whole-screen sliding template matcher. Use `--no-controls` or `--no-icons` to
skip those stages, and `--fast` when OCR latency matters more than accuracy.

Press Home with the included one-action plan:

```sh
./bin/mobile-control run Examples/go-home.json
```

Capture what an action produced by adding `--screenshot`, `--video`, or both:

```sh
./bin/mobile-control tap com.example.app \
  --type button --id login.submit \
  --screenshot --video \
  --output /tmp/login-submit
```

`--screenshot` appends a full-device-screen capture after the requested action.
`--video` retains Xcode's screen recording for the complete XCTest session. Both
flags work with shortcut commands and JSON plans. The output JSON contains
stable paths under its `artifacts` object:

```json
{
  "artifacts": {
    "directory": "/tmp/login-submit",
    "resultBundle": "/tmp/login-submit/Result.xcresult",
    "screenshots": ["/tmp/login-submit/screenshot.png"],
    "videos": ["/tmp/login-submit/recording.mp4"]
  }
}
```

iOS may obscure screenshots or recordings of protected and privacy-sensitive
system content. The original attachments remain available in `Result.xcresult`.

A recording is scoped to one CLI invocation. MobileControl does not currently
support a detached `record start` / `record stop` pair across independent
commands because Xcode owns recording for the lifetime of one XCTest session.
Use a JSON plan to execute and record a multi-action workflow. Add explicit
`screenshot` actions inside the plan to capture intermediate states; the
`--screenshot` flag captures the final state.

### Coordinate interaction

Tap an exact logical point, screenshot pixel, or normalized location:

```sh
# XCTest logical points; this iPhone reports a 402x874-point screen.
./bin/mobile-control tap-at com.example.app 201 437 \
  --space points --screenshot --no-build

# Pixels from screenshot.png; this iPhone captures 1206x2622 pixels.
./bin/mobile-control tap-at com.example.app 603 1311 \
  --space pixels --screenshot --no-build

# Device-independent normalized coordinates, each ranging from 0 through 1.
./bin/mobile-control tap-at com.example.app 0.5 0.5 \
  --space normalized --screenshot --no-build
```

Swipe between exact coordinates:

```sh
./bin/mobile-control swipe-from com.example.app \
  603 2100 603 600 \
  --space pixels \
  --press-duration 0.05 \
  --velocity fast \
  --screenshot --video --no-build
```

Point coordinates use the app's top-left as `(0, 0)`. Pixel coordinates use
the top-left of the current full-device screenshot and are converted to logical
points on-device. Normalized coordinates use `(0, 0)` at the top-left and
`(1, 1)` at the bottom-right. Out-of-bounds coordinates fail instead of
silently tapping another surface.

Shortcuts activate an existing app process by default, preserving its current
state. Add `--fresh-launch` to terminate and relaunch it. Add `--no-build` after
the first successful build to skip rebuilding the test runner.

## Automation plans

For real workflows, execute several operations in one XCTest session. This is
much faster than starting a runner for every individual action:

```sh
./bin/mobile-control run Examples/login-workflow.json
```

A plan has this shape:

```json
{
  "version": 1,
  "bundleIdentifier": "com.example.app",
  "initialState": "launch",
  "launchArguments": [],
  "launchEnvironment": {},
  "commands": [
    {
      "id": "wait-for-email",
      "action": "wait",
      "selector": {
        "type": "textField",
        "identifier": "login.email"
      },
      "timeout": 10
    },
    {
      "id": "enter-email",
      "action": "type",
      "selector": {
        "type": "textField",
        "identifier": "login.email"
      },
      "text": "person@example.com"
    },
    {
      "id": "submit",
      "action": "tap",
      "selector": {
        "type": "button",
        "identifier": "login.submit"
      }
    }
  ]
}
```

`initialState` accepts:

- `activate` — preserve the existing process, launching it if necessary
- `launch` — terminate and relaunch for a clean process
- `none` — do not change application state before executing commands

`waitsForIdle: false` turns off XCTest's wait for the app to idle before and
after each action, from the end of the initial state on. Use it while the app
animates or renders, where each action would otherwise wait seconds.

## Supported actions

| Action | Relevant fields | Behavior |
|---|---|---|
| `launch` | — | Terminate and launch the target app. |
| `activate` | — | Bring the app forward without resetting it. |
| `terminate` | — | Terminate the target app. |
| `wait` / `waitForExistence` | `selector`, `timeout` | Wait for a matching element. |
| `waitForNonExistence` | `selector`, `timeout` | Wait for a matching element to disappear. |
| `exists` | `selector` | Return the current element attributes. |
| `tap` / `doubleTap` | `selector`, `timeout` | Tap a matching element. |
| `press` | `selector`, `duration` | Long-press a matching element. |
| `type` / `typeText` | `selector`, `text` | Focus an element and type text. |
| `swipe` | `direction`, optional `selector` | Swipe up, down, left, or right. |
| `coordinateTap` | `x`, `y`, `coordinateSpace` | Tap device points, screenshot pixels, or normalized coordinates. |
| `coordinateSwipe` | `x`, `y`, `endX`, `endY`, `coordinateSpace`, `duration`, `velocity`, `holdDuration` | Swipe between exact device coordinates. |
| `gesture` | `touches`, `coordinateSpace` (`points` or `normalized`), `name` | Play finger paths as one synthesized event. See [Timed gestures](#timed-gestures). |
| `pause` | `duration` | Sleep in the runner for `duration` seconds. |
| `home` | — | Press the device Home button. |
| `tree` / `snapshot` | `maxDepth` | Return the structured accessibility hierarchy. |
| `description` | `name` | Attach XCUITest's debug description. |
| `screenshot` | `name` | Attach a screenshot. |
| `audit` | — | Run Apple's accessibility audit. |

## Timed gestures

A `gesture` command plays every finger in `touches` as one event, with exact
times inside it. Each finger is a list of samples `{"x", "y", "t"}`: `t` is
seconds from the gesture's start, and must not decrease. The first sample
presses the finger down, the last lifts it, and XCTest moves it along the
samples between. Fingers whose times overlap touch together: two fingers that
move apart pinch.

```json
{"action": "gesture", "coordinateSpace": "points", "touches": [
  [{"x": 547, "y": 440, "t": 0}, {"x": 447, "y": 440, "t": 0.8}],
  [{"x": 647, "y": 440, "t": 0}, {"x": 747, "y": 440, "t": 0.8}]
]}
```

Coordinates are the app's, in its interface orientation. The runner maps them
to screen points once per plan, so a plan must not rotate the device.

It relies on private XCTest classes, checked with Xcode 26.6: XCPointerEventPath,
XCSynthesizedEventRecord, and XCUIApplicationProcess's quiescence waits for
`waitsForIdle`. An Xcode that renames them fails the command with an error
naming what is missing. What XCTest does with the timeline:

1. Time when no finger touches is dropped: the next finger presses at once.
   Put a `pause` command between gestures that must wait.
2. Time a finger rests without moving is dropped, so it would lift at its
   last speed and fling. The runner keeps a rest by moving the finger a
   quarter point back and forth at 60 Hz.
3. UIKit starts a pinch or pan after the fingers move a few points, and
   counts its scale or translation from there. A pinch that should reach an
   exact zoom starts its fingers a little closer together.
4. A `gesture` command returns 0.1 to 0.45 s after its last sample on an
   iPad Pro (M2), and 0.65 s on a plan's first gesture, which maps the
   coordinates. The time between two gestures is a `pause` plus that.

## Selectors

Selectors can combine:

```json
{
  "type": "button",
  "identifier": "login.submit",
  "label": "Sign In",
  "value": "Enabled",
  "index": 0
}
```

Use the smallest stable selector possible. Preferred order:

1. `type` plus `identifier`
2. `identifier`
3. `type` plus `label`
4. `type` plus `index`

Labels may change with localization; indexes change when layouts change. The
type parser accepts common XCUI types such as `button`, `staticText`,
`textField`, `secureTextField`, `textView`, `cell`, `table`, `collectionView`,
`navigationBar`, `tabBar`, `switch`, `slider`, `image`, `webView`, and `any`.

## Results and artifacts

The CLI injects the plan into a generated `.xctestrun`, runs exactly one XCTest
method, and exports user attachments from the resulting `.xcresult` bundle.
Structured command results are printed as JSON. The full result bundle,
screenshots, tree output, and other attachments are retained under:

```text
$XDG_STATE_HOME/mobile-control/artifacts/YYYYMMDD-HHMMSS/
```

When `XDG_STATE_HOME` is unset, the CLI uses the XDG default of
`~/.local/state`, making the full default
`~/.local/state/mobile-control/artifacts/YYYYMMDD-HHMMSS/`. Relative
`XDG_STATE_HOME` values are ignored as required by the XDG Base Directory
specification. Use `--output PATH` to choose another artifact directory. Open
`Result.xcresult` in Xcode to inspect failures, device logs, screenshots, and
accessibility-audit issues. Media attachments are also copied to predictable
top-level names such as `screenshot.png`, `screenshot-2.png`, `recording.mp4`,
and `recording-2.mp4`.

## Project generation and development

The macOS CLI is a SwiftPM executable. Its `MobileControlProtocol` target owns the
shared `Codable` plan models compiled into both the CLI and the iOS UI-test
runner. Swift Argument Parser provides the subcommands, typed arguments,
generated usage, validation, and shell-completion support. The separate
`MobileVision` library target owns local screenshot OCR, candidate detection,
and matching without adding Vision dependencies to the shared iOS protocol.

The repository is organized by runtime boundary:

```text
MobileControl.xcodeproj       Generated iOS host and UI-test project
Sources/
  MobileControlCLI/           macOS command-line executable
  MobileControlProtocol/      shared Codable automation models
  MobileVision/               local Apple Vision analysis pipeline
Tests/
  MobileControlCLITests/      macOS CLI and plan-transport tests
  MobileVisionTests/          OCR, geometry, and matching tests
iOS/
  MobileControlHost/          minimal signed runner host application
  MobileControlUITests/       on-device XCUIAutomation implementation
Examples/                     batch automation plans
bin/mobile-control            release CLI bootstrap
project.yml                   XcodeGen source of truth
```

Build or test the CLI directly:

```sh
swift build
swift test
swift run mobile-control --help
```

Build the release executable used by `bin/mobile-control`:

```sh
swift build -c release
```

The checked-in Xcode project is generated from `project.yml` with XcodeGen:

```sh
xcodegen generate
```

XcodeGen is only required when changing `project.yml`; the generated project is
checked in for normal builds and use.

Compile the runner without signing by targeting the simulator:

```sh
xcodebuild \
  -project MobileControl.xcodeproj \
  -scheme MobileControl \
  -destination 'generic/platform=iOS Simulator' \
  build-for-testing CODE_SIGNING_ALLOWED=NO
```

## Boundaries

- The target app is never modified or re-signed.
- Accessibility commands can only query semantics exposed through the app's
  accessibility hierarchy. `see` and `find` can inspect otherwise opaque pixels,
  but inferred controls and icons are visual candidates rather than authoritative
  hit targets or semantic roles.
- Secure fields and security-sensitive system workflows can conceal state or
  reject automation.
- Some system UI belongs to another process, such as SpringBoard, and must be
  queried through that application's bundle identifier.
- Some continuously loading system apps may open successfully without ever
  reporting an idle state to XCUITest; batch plans should use explicit waits and
  timeouts around state-dependent elements.
- XCUITest is intended for development and testing. MobileControl is a local
  automation tool, not an App Store or production-device control mechanism.
