# mobile-control

Drives an installed iPhone or iPad app, on a device or a simulator, from the
Mac: taps, typing, swipes, timed multi-finger gestures, screenshots, the
accessibility tree and screen OCR. The target app needs no source and no
re-signing. A signed XCUITest runner does the work on the device, and the
`mobile-control` CLI, or its MCP server, sends it commands.

## Requirements

- macOS 14 or later, with Xcode 26 (checked with 26.6) and XcodeGen for
  development (`brew install xcodegen`).
- For a device: paired with Xcode, Developer Mode on, Settings → Developer →
  Enable UI Automation on, unlocked, and an Apple Development team to sign the
  runner.

## Install

```sh
git clone https://github.com/jkzh40/mobile-control.git ~/Developer/tools/mobile-control
~/Developer/tools/mobile-control/bin/install    # links ~/.local/bin/mobile-control
mobile-control configure --device "Jack's iPad" --team ABCDE12345
```

The link points at `bin/mobile-control`, which rebuilds the CLI when its
sources change. The runner builds on first use for each device. The
configuration lives in `$XDG_CONFIG_HOME/mobile-control/config.json`
(`~/.config` by default). `--device` and `--team` override it per command.

## Sessions

A session is one XCUITest run on the device: the runner listens on a TCP port
and serves commands until it is stopped.

```sh
mobile-control session start            # about 10 s on a device
mobile-control screenshot com.apple.Preferences   # about 0.6 s in a session
mobile-control session stop
mobile-control session status
```

- A command uses the device's session when it has one. Without one, it starts
  a session and stops it after, which costs the start each time.
- A session ends after 30 minutes without a request (`--idle-timeout`), so a
  session whose CLI died does not hold the device.
- `--video` records the screen for the session. The recording lands in the
  artifacts directory when the session stops.
- A device is reached through the tunnel Xcode keeps open while it tests, as
  `<UDID>.coredevice.local`. A simulator is reached on localhost.

## Commands

Each command prints a JSON report and exits 1 when a step failed.

```sh
mobile-control devices [--available-only] [--json]
mobile-control apps [query] [--json]
mobile-control tree <bundle-id> [--max-depth 8]
mobile-control tap <bundle-id> --type button --id login.submit
mobile-control tap-at <bundle-id> 0.5 0.5 --space normalized
mobile-control element-at <bundle-id> 64 108 --space pixels   # what is at a point
mobile-control type <bundle-id> "person@example.com" --type textField --id login.email
mobile-control type <bundle-id> "more text"          # into the focused element
mobile-control key <bundle-id> return               # return, delete, tab or space
mobile-control wait <bundle-id> --type button --label Done [--gone]
mobile-control exists <bundle-id> --type searchField
mobile-control press <bundle-id> --label Photo --seconds 2
mobile-control home <bundle-id> --current-state
mobile-control swipe <bundle-id> up
mobile-control drag <bundle-id> 600 2100 600 600 --space pixels --velocity 1500
mobile-control screenshot <bundle-id>
mobile-control describe <bundle-id>
mobile-control audit <bundle-id>
mobile-control see <bundle-id>                      # Apple Vision: text, controls, icons
mobile-control find <bundle-id> --text Continue     # or --reference icon.png
mobile-control run plan.json
```

- Before its action, a shortcut brings the app forward, launching it when it
  is not running. `--fresh-launch` terminates and launches it, and
  `--current-state` leaves it as it is.
- `--screenshot` adds a screenshot after the last step.
- `key` leaves out escape and the arrow keys: XCTest types them only from a
  hardware keyboard, and without one they report success and do nothing.
- `element-at` reports the elements at a point, outermost first: the path
  from the app down to the smallest element whose frame contains it, the
  last listed among equal sizes. It reads frames, not the accessibility
  system's hit test, so an element under an overlay with no smaller child of
  its own can win. `hittable` is the deepest element's, when it has an
  identifier or label to find it by. A screenshot's pixels convert with
  `--space pixels`.
- `--output DIR` chooses the artifacts directory. The default is a new
  timestamped directory under `$XDG_STATE_HOME/mobile-control/artifacts`.
  Each step's file is named `NN-<step id>.<extension>`, in step order.

## Plans

A plan is a JSON file of steps run in one session, stopping at the first that
fails. The report lists every step played, the failed one with its error.
[Examples/](Examples/) holds plans that the tests check.

```json
{
  "version": 2,
  "bundleIdentifier": "com.example.app",
  "initialState": "launch",
  "launchArguments": ["-flag"],
  "launchEnvironment": {},
  "waitsForIdle": true,
  "commands": [
    {"id": "email", "action": "type", "selector": {"type": "textField", "identifier": "login.email"}, "text": "a@b.c"},
    {"id": "submit", "action": "tap", "selector": {"type": "button", "identifier": "login.submit"}, "timeout": 10}
  ]
}
```

- `initialState`: `activate` keeps the running app, `launch` starts it fresh
  with the launch arguments and environment, `none` leaves it as it is.
- `waitsForIdle: false` stops XCTest waiting for the app to idle before and
  after each action, once the app has started. Use it while the app animates
  or renders, where each action would otherwise wait seconds.
- A step's `id` names its result and files. A step without one gets its
  position and action, for example `3-tap`.

| Action | Fields | Does |
| --- | --- | --- |
| `wait`, `waitGone` | `selector`, `timeout` (5) | Wait for an element to exist, or to stop existing |
| `exists` | `selector` | Report the element now |
| `tap`, `doubleTap` | `selector`, `timeout` | Tap the element once it exists |
| `press` | `selector`, `timeout`, `seconds` (1) | Long-press it |
| `type` | `text`, optional `selector` and `timeout` | Tap the element and type, or type into the focused element |
| `key` | `key` | Press return, delete, tab or space on the focused element's keyboard |
| `swipe` | `direction`, optional `selector` | Swipe up, down, left or right |
| `tapAt` | `x`, `y`, `space` | Tap a coordinate |
| `elementAt` | `x`, `y`, `space` | The elements at a coordinate, outermost first |
| `drag` | `x`, `y`, `endX`, `endY`, `space`, `pressSeconds` (0.05), `velocity` (fast), `holdSeconds` (0) | One-finger drag. `velocity` is slow, default, fast or points per second |
| `gesture` | `touches`, `space` | Timed finger paths. See [Timed gestures](#timed-gestures) |
| `pause` | `seconds` | Sleep in the runner |
| `screenshot`, `describe` | — | Save the screen as PNG, or XCUITest's debug description |
| `tree` | `maxDepth` | The accessibility tree |
| `audit` | — | Apple's accessibility audit. Each issue fails the step |
| `launch`, `activate`, `target`, `terminate` | `bundleIdentifier` (and `arguments`, `environment` for launch) | Switch or restart the app later steps act on |
| `idleWaits` | `enabled` | Turn XCTest's idle waits off or back on |
| `home` | — | Press Home |

A selector is `{"type", "identifier", "label", "value", "index"}`, each
optional. `type` is an XCUIElement type name such as `button`, `staticText`
or `textField`. Prefer an identifier, then a label. `space` is `points` (the
default), `normalized` (0 to 1 across the app) or `pixels` (of a full-screen
screenshot). Points and normalized coordinates follow the app's interface
orientation.

## Timed gestures

A `gesture` step plays every finger as one synthesized event, with exact times
inside it. A finger is a list of samples `{"x", "y", "t"}`, `t` in seconds
from the gesture's start, not decreasing. The first sample presses the finger
down, the last lifts it, and XCTest moves it along the samples between.
Fingers whose times overlap touch together: two fingers that move apart pinch.
[Examples/pinch.json](Examples/pinch.json) pinches Maps.

What XCTest does with the timeline:

1. Time when no finger touches is dropped: the next finger presses at once.
   Put a `pause` step between gestures that must wait.
2. Time a finger rests without moving is dropped, so it would lift at its
   last speed and fling. The runner keeps a rest by moving the finger a
   quarter point back and forth at 60 Hz.
3. UIKit starts a pinch or pan after the fingers move a few points, and
   counts its scale or translation from there. A pinch that must reach an
   exact zoom starts its fingers a little closer together.
4. A `gesture` step returns 0.1 to 0.45 s after its last sample on an iPad
   Pro (M2), more on the first gesture after the app starts, which maps the
   app's coordinates to the screen's. The runner assumes the device does not
   rotate after that.

## MCP server

`mobile-control mcp` serves the tools over the Model Context Protocol on
standard input and output: `list_devices`, `list_apps`, `start_session`,
`stop_session`, `run_steps`, `screenshot`, `tree`, `element_at` and `see`. Screenshots come
back as images. A tool that drives a device starts a session when the device
has none, and the sessions the server started stop when its input closes.

```json
{"mcpServers": {"mobile-control": {"command": "/Users/you/.local/bin/mobile-control", "args": ["mcp"]}}}
```

## Private XCTest APIs

Three things use undocumented parts of XCUIAutomation.framework, found by
name at run time. An Xcode that changes them fails the step with an error
naming what is missing.

- `gesture`: `XCPointerEventPath` and `XCSynthesizedEventRecord`.
- `idleWaits` and `waitsForIdle`: `XCUIApplicationProcess`'s two
  `waitForQuiescenceIncludingAnimationsIdle:` methods, replaced with ones
  that return at once.
- `XCUIApplication`'s `interfaceOrientation`, for the gesture's event.

## Layout

| Path | Holds |
| --- | --- |
| `Sources/MobileControlKit` | The plan, command, result and wire types the CLI and the runner share |
| `Sources/MobileControlCore` | Devices, runner builds, sessions and step runs, for the CLI and the MCP server |
| `Sources/MobileControlCLI` | The commands and the MCP server |
| `Sources/MobileVision` | Screenshot OCR and element candidates with Apple Vision |
| `iOS/MobileControlRunner` | The XCUITest runner: the command server and what each command does |
| `iOS/MobileControlHost` | The host app that carries the signed runner |
| `project.yml` | The XcodeGen spec of `MobileControl.xcodeproj`, which is committed |

## Development

```sh
bin/check     # swift-format, swift test, the project against project.yml, an unsigned runner build
```

After editing `project.yml`, run `xcodegen generate` and commit the project.
Device behaviour has no automated test: check a change to the runner with a
plan on a device.
