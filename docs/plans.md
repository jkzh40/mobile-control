# Plans

A plan is a JSON file of steps run in one session. It stops at the first step
that fails, then plays its `finally` steps. The report lists every step
played, and the failed one has its error. [Examples/](../Examples/) holds
plans that the tests decode.

```json
{
  "version": 27,
  "bundleIdentifier": "com.example.app",
  "initialState": "launch",
  "launchArguments": ["-flag"],
  "launchEnvironment": {},
  "launchConsole": false,
  "waitsForIdle": true,
  "reportsChanges": false,
  "failureContext": "tree",
  "commands": [
    {"id": "email", "action": "type", "selector": {"type": "textField", "identifier": "login.email"}, "text": "a@b.c"},
    {"id": "submit", "action": "tap", "selector": {"type": "button", "identifier": "login.submit"}, "timeout": 10, "reportsChanges": true}
  ],
  "finally": [
    {"action": "clearLocation"}
  ]
}
```

A plan has no conditions or loops. A flow that needs them is a script that
calls `steps` or `run`. A key that the plan, the action or the selector does
not take fails the plan before it runs, so a misspelled key cannot fall back
to a default. The error names the keys the action takes, and an unknown
action's error names the actions.

## Plan fields

- `initialState`: `activate` keeps the running app. `launch` starts it fresh
  with the launch arguments and environment. `none` leaves it as it is.
- `standIns` with `initialState: launch`, such as `["network"]`, names the
  [simulator stand-ins](stand-ins.md) the app loads. The Mac builds each
  library and adds it to the app's `DYLD_INSERT_LIBRARIES`, after any value
  `launchEnvironment` gives. A launch with stand-ins fails on a device.
- `launchConsole: true` with `initialState: launch` writes the app's
  standard output and standard error to the session's console file. See
  [App consoles](sessions.md#app-consoles). A plan with it and another
  `initialState` fails before it runs.
- `waitsForIdle: false` stops XCTest waiting for the app to idle before and
  after each action, once the app has started. Use it while the app animates
  or renders, where each action would otherwise wait seconds. Each run sets
  idle waits from its own `waitsForIdle`, so a run without it waits again.
  With idle waits on, the wait for animations stops after 3 s, where
  XCTest's waits up to 60 s. An app, or SpringBoard, whose animations never
  end costs 3 s per action.
- `reportsChanges: true` makes each step that acts on the app report its
  [`changes`](reports.md#changes). A step's own `reportsChanges` overrides it.
- `failureContext` (default `none`) sets what a failed step adds as its
  [`context`](reports.md#context): `tree`, `screenshot` or `none`. A step's
  own `failureContext` overrides it.
- `finally` lists steps played after the commands, whether they succeed or
  fail. Use it to undo a change the device keeps, such as `clearLocation`,
  `appearance` or `orientation`. Every finally step plays, even after one
  fails. They also play when a step cannot run at all, such as when the
  connection to the runner breaks. The report lists them
  in `finally`, and the run succeeds only when they do.
- `devices` names the devices a plan drives in one run, such as
  `{"sender": "${SENDER}", "receiver": "iPhone 17"}`. Each value is a
  device name or UDID, and takes variables. See
  [Plans across devices](#plans-across-devices).

### Language and region

`launchArguments` set the app's language and region for one launch, on a
device or a simulator, without changing the system's:

```json
{
  "version": 27,
  "bundleIdentifier": "com.example.app",
  "initialState": "launch",
  "launchArguments": ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"],
  "commands": [
    {"action": "wait", "selector": {"label": "Paramètres"}}
  ]
}
```

## Step options

- `id` names the step's result and files. Without one, a step gets its
  position and action, such as `3-tap`, and a finally step
  `finally-1-clearLocation`. The plan fails before it runs when two steps
  share an id, or a step takes an id of the prologue: `launch`, `activate`,
  `target` or `idle-waits`.
- `"optional": true` reports a failure as `skipped`, with its error, and the
  plan goes on. Use it for a sheet or prompt that shows only sometimes. A
  step whose app exited still fails.
- `"retry": {"times": 2, "delay": 0.5}` plays a failed step up to `times`
  more, `delay` seconds (default 0.5) after each failure. It retries only when
  the action did not run and the app did not exit. The result lists the
  earlier errors in `attempts`.
  These actions take a retry: `wait`, `waitGone`, `exists`, `assert`,
  `assertTree`, `assertLayout`, `tap`, `doubleTap`, `press`, `waitStable`, `find`, `compare` and `waitScreen`.
  Others do not, since a partial `type`, `gesture` or `drag` changes the
  screen and a repeat would type or move twice.
- `"retry": {"times": 2, "whenUnchanged": true}` on a `tap`, `doubleTap` or
  `press` also plays the step again when its action ran and its
  [`changes`](reports.md#changes) settled with nothing added, changed or
  removed. The app ignored the tap, as Settings on an iPad does during a
  rotation. The step needs its changes: a plan whose step does not report
  them fails before it runs. `attempts` lists each play without changes,
  and the last play's result stands, so a step that never changes the
  screen still succeeds. A play whose result has a
  [`hint`](reports.md#hint) is not repeated: the same tap would miss the
  controls it names again. A tap whose effect does not show in the tree
  within the settle window, such as one that starts a network request,
  taps twice. [Examples/tap-after-rotation.json](../Examples/tap-after-rotation.json)
  taps during a rotation.
- `"screenshot": "shot.png"` on a `tapAt`, `drag` or `gesture` names the
  screenshot its coordinates came from. See
  [Coordinates from a screenshot](#coordinates-from-a-screenshot).
- `"reportsPixels": false` on an action that reports
  [`pixels`](reports.md#pixels) saves its two captures of the screen. Its
  `changes` stay.
- `"measure": true` on a `tap`, `doubleTap`, `press`, `tapAt` or `gesture`
  times the screen's response to its touch. `"maximumResponse": 0.25` also
  fails the step when the response is slower. See
  [Response times](#response-times).
- `"device": "sender"` plays the step on a device of the plan's `devices`.
  In a plan with `devices`, every step names one. In a plan without, none
  does.

## Running plans

```sh
mobile-control run login.json checkout.json --junit report.xml
```

- `run` plays its plans one after another in one session and exits 1 when
  any fails. It prints the report, or an array of reports for several plans.
  With several, `--output DIR` gets a directory per plan, named by position
  and file name, such as `1-login`.
- `--junit report.xml` writes a JUnit report: a `testsuite` per plan and a
  `testcase` per step played, finally steps included.
  1. A failed step has a `failure` with its error, earlier attempts and
     context tree.
  2. A skipped step has `skipped`.
  3. Each testcase's `system-out` lists the step's measurement, files,
     context screenshot, crash report and log errors.
  4. The suite's `system-out` lists the run's directory, videos and trace.
- `--update-baselines` rewrites the baseline of each `assertScreen` step
  whose screen differs from it. See [Screen baselines](#screen-baselines).
- `--measure` measures each `tap`, `doubleTap`, `press`, `tapAt` and
  `gesture`, as `"measure": true` does. See [Response times](#response-times).
- `--matrix matrix.json` plays each plan once in each combination of the
  matrix's locales, pseudolanguages, appearances, orientations and content
  sizes. See [Sweeps](#sweeps).
- `--repeat 10` plays each plan 10 times and reports each step's failure
  rate and timing spread. See [Repeats](#repeats).
- `--screenshot-each` captures the screen and the tree after each step, for
  `diff`. See [Diffing runs](#diffing-runs).
- `--trace "Time Profiler"` records an Instruments trace of the plan's app
  while it runs. See [Traces](#traces).
- Ctrl-C (SIGINT) or SIGTERM stops a run of the CLI or the MCP server at the
  next step. The current step finishes, the finally steps play, a session the
  run started stops, and the process ends with the signal. A second signal
  ends the process at once. A process killed another way plays no finally
  steps.

## Actions

| Action | Fields | Does |
| --- | --- | --- |
| `wait`, `waitGone` | `selector`, `timeout` (5) | Wait for an element to exist, or to stop existing |
| `exists` | `selector` | Report the element now |
| `assert` | `selector`, `timeout` (0), and expectations: `exists`, `value`, `label`, `valueContains`, `labelContains`, `enabled`, `selected`, `hittable`, or `count` | Fail unless the element meets each expectation, or the selector matches `count` elements, within `timeout`. See [Assertions](#assertions) |
| `assertTree` | `template` or `path`, `timeout` (0) | Fail unless the tree matches the template within `timeout`. See [Tree templates](#tree-templates) |
| `assertScreen` | `path`, `mask`, `space`, `maximumDifference` (0.001), `timeout` (0) | Fail unless the screen matches the baseline image at `path` within `timeout`. See [Screen baselines](#screen-baselines) |
| `assertLayout` | `ignore`, `languages`, `fast`, `minimumTextHeight`, `overlay` | Fail on truncated text, overlapping controls and controls off the screen. See [Layout checks](#layout-checks) |
| `tap`, `doubleTap` | `selector`, `timeout` | Tap the element once it exists, is enabled and nothing covers its centre, or text or an image on the screen. See [How actions find elements](reports.md#how-actions-find-elements) |
| `press` | `selector`, `timeout`, `seconds` (1) | Long-press it |
| `type` | `text`, optional `selector`, `timeout` and `clear` | Tap the element and type, or type into the focused element. `clear: true` empties the field first. See [Emptying a field](#emptying-a-field) |
| `key` | `key` | Press return, delete, tab or space on the focused element's keyboard |
| `hideKeyboard` | — | Tap the iPad keyboard's hide key. See [Hiding the keyboard](#hiding-the-keyboard) |
| `accessibilityAction` | `selector`, `name`, `timeout` (5) | Perform one of the element's accessibility actions, such as a row's Delete. See [Accessibility actions](#accessibility-actions) |
| `adjust` | `selector`, `value` or `position`, `timeout` (5) | Scroll a picker wheel to the row `value`, or slide a slider to `position`, from 0 to 1. See [Picker wheels and sliders](#picker-wheels-and-sliders) |
| `swipe` | `direction`, optional `selector` | Swipe up, down, left or right |
| `scrollTo` | `selector`, `direction` (up), `maxSwipes` (10) | Swipe until the element shows. See [Scrolling to an element](#scrolling-to-an-element) |
| `tapAt` | `x`, `y`, `space` | Tap a coordinate |
| `elementAt` | `x`, `y`, `space` | The elements at a coordinate, outermost first |
| `drag` | `x`, `y`, `endX`, `endY`, `space`, `pressSeconds` (0.05), `velocity` (fast), `holdSeconds` (0) | One-finger drag. `velocity` is slow, default, fast or points per second |
| `gesture` | `touches`, `space` | Timed finger paths. See [Timed gestures](system.md#timed-gestures) |
| `pause` | `seconds` | Sleep in the runner |
| `waitStable` | `quiet` (0.3), `timeout` (5) | Wait until the tree holds still for `quiet` seconds with no activity indicator. Fail at `timeout` |
| `orientation` | `orientation` | Rotate to portrait, portraitUpsideDown, landscapeLeft, landscapeRight, faceUp or faceDown |
| `location` | `latitude`, `longitude` | Simulate the location, from the Mac |
| `locationRoute` | `waypoints` (`[{latitude, longitude}]`), `speed` (m/s), `interval` (s, 1) or `distance` (m) | Simulate movement along a route, from the Mac |
| `clearLocation` | — | Return to the real location |
| `install` | `path` | Install a .app or .ipa from the Mac |
| `uninstall` | `bundleIdentifier` | Remove an app and its data |
| `resetApp` | `bundleIdentifier`, optional `path` | Uninstall the app and install it again |
| `screenshot`, `describe` | — | Save the screen as PNG, or XCUITest's debug description |
| `tree` | `maxDepth`, `actions` (false) | The accessibility tree. `actions: true` adds each element's accessibility actions |
| `audit` | — | Apple's accessibility audit. Each issue fails the step |
| `launch`, `activate`, `target` | `bundleIdentifier` (and `arguments`, `environment`, `console`, `standIns` for launch) | Switch or restart the app later steps act on. `"console": true` launches it from the Mac with its output in the session's [console file](sessions.md#app-consoles). `standIns` works as the plan's field |
| `terminate` | — | End the app's process at once. The app gets no lifecycle events |
| `forceClose` | — | Swipe the app's cards away in the app switcher, then go Home. An app in front at the step enters the background and gets `applicationWillTerminate`. A suspended app gets no callbacks. See [Force-closing an app](system.md#force-closing-an-app) |
| `idleWaits` | `enabled` | Turn XCTest's idle waits off or back on |
| `button` | `button` | Press home, volumeUp, volumeDown, action or camera. A device without the button fails the step |
| `show` | `surface` | Show appSwitcher, notificationCenter, controlCenter or spotlight. See [System navigation](system.md#system-navigation) |
| `openURL` | `url` | Open a URL as the system does: a web page in Safari, a deep link in its app. Its output's text names the apps in front after it |
| `siri` | `text` | Ask Siri, as if the text were spoken |
| `appearance` | `appearance` | Switch the system to light or dark |
| `alert` | `button`, `timeout` (5) | Tap the button with this exact label on the front alert. See [Alerts and permissions](system.md#alerts-and-permissions) |
| `permission` | `service`, `access`, `bundleIdentifier` | Grant, revoke or reset an app's access to a service, on a simulator. `reset` without `bundleIdentifier` resets every app |
| `push` | `bundleIdentifier`, `payload` or `path` | Deliver a push notification, on a simulator. See [Simulator controls](system.md#simulator-controls) |
| `statusBar` | `time`, `batteryLevel`, `batteryState`, `wifiBars`, `cellularBars`, `operatorName`, or `clear` | Override a simulator's status bar, or clear the overrides |
| `clipboard` | optional `text` | Set a simulator's clipboard, or without `text` read it |
| `biometric` | `event` | Enroll a simulator in Face ID or Touch ID, or answer its prompt |
| `keychain` | `reset: true` | Remove every item from a simulator's keychain |
| `addMedia` | `paths` | Add photos, videos and contacts to a simulator's library |
| `contentSize` | `size` | Set a simulator's preferred content size. Undo it in `finally` |
| `increaseContrast` | `enabled` | Turn a simulator's Increase Contrast on or off. Undo it in `finally` |
| `networkRecording` | `enabled` | Turn CFNetwork's HAR recording in a simulator on or off. Undo it in `finally`. See [Network recording](stand-ins.md#network-recording) |
| `har` | optional `bundleIdentifier` | Write the requests recorded since `networkRecording` turned on as `NN-<id>.har`: the app's, or every process's |
| `clock` | `reset`, `zone`, `now`, `shift`, `rate`, optional `bundleIdentifier` | Move the wall clock and time zone of simulator apps launched with `standIns: ["clock"]`. Undo it in `finally` with `reset: true`. See [Clock](stand-ins.md#clock) |
| `deviceState` | `reset`, `lowPowerMode`, `thermalState`, `batteryLevel`, `batteryState`, `memoryWarning` | Set a simulator's Low Power Mode, thermal state and battery, or send its apps a memory warning. Only apps launched with `standIns: ["battery"]` read the battery. Undo it in `finally` with `reset: true`. See [Phone and pad state](stand-ins.md#phone-and-pad-state) |
| `see` | `overlay`, and the reading fields | Read the screen with Apple Vision. See [Vision](vision.md) |
| `find` | `text` or `reference` or both, `region`, `space`, `limit` (10), `minimumScore` (0.45, for text), `minimumTemplateScore` (0.8), `scaleMin` (0.75), `scaleMax` (1.5), `overlay`, and the reading fields | Find text or an image on the screen. Fails when nothing matches |
| `compare` | `reference`, `region`, `space`, `minimumScore` (0.8), `overlay` | Score a region against an image. Fails below `minimumScore` |
| `waitScreen` | `text`, `gone`, `minimumScore` (0.8), `quiet` (0.3), `longest` (2), `timeout` (10), and the reading fields | Wait on the screen's pixels. Fails at `timeout` |
| `runPlan` | `path`, `variables` | Play another plan's steps in place. See [Plans that run plans](#plans-that-run-plans) |

- The reading fields set how Apple Vision reads the screen: `fast` (false),
  `languages`, `minimumTextHeight` (0.006 of the height), `controls` (true),
  `icons`, `objects` and `barcodes` (false).
- A relative `reference` path, and the `path` of `install`, `resetApp`,
  `push`, `assertTree` and `assertScreen`, resolve against the plan file's
  directory.
- `space` is `points` (the default), `normalized` (0 to 1 across the app) or
  `pixels` (of a full upright screenshot). Points and normalized coordinates
  follow the app's interface orientation.
- `key` has no escape or arrow keys. XCTest types them only from a hardware
  keyboard, and without one they report success and do nothing.

## Selectors

A selector is `{"ref": "e12"}`, a [screen selector](vision.md#screen-selectors),
or the fields below. Every field is optional, but a selector needs a `type`
other than `any` or one of the text fields. Prefer a ref from a fresh tree,
then an identifier, then a label.

| Field | Matches |
| --- | --- |
| `type` | The XCUIElement type name, such as `button`, `staticText` or `textField` |
| `identifier`, `label`, `value` | The exact identifier, label or value. `identifier` matches only the identifier, unlike XCUITest's `matching(identifier:)` |
| `identifierPrefix` | The start of the identifier |
| `labelContains`, `valueContains` | Text the label or value holds, ignoring case |
| `labelMatches`, `valueMatches` | A regular expression the whole label or value matches |
| `within` | A selector for an ancestor of the element |
| `index` | The match at this index, from 0, in tree order |

```json
{"type": "button", "label": "Delete", "within": {"type": "cell", "labelContains": "Draft"}}
{"type": "staticText", "labelMatches": "[0-9]+ items"}
```

- Every given field must match. XCUITest's query and the snapshot that
  `tap`, `doubleTap`, `press`, `type` and `assert` read evaluate the same
  `NSPredicate`, so both find the same elements.
- `within` takes no `ref`, `text` or `image`, and may nest its own `within`.
  Its first match, or the one at its `index`, is the ancestor.
- A regular expression that does not compile fails the plan before it runs.
- The shortcuts take `--id`, `--id-prefix`, `--label`, `--label-contains`,
  `--label-matches`, `--value`, `--value-contains` and `--value-matches`.
  `--within-type`, `--within-id` and `--within-label` build `within`.

## Emptying a field

`type` adds to what the field holds. With `clear: true` it empties the
focused field before it types. Without `text`, it only empties the field.

```json
{"action": "type", "selector": {"identifier": "Name"}, "text": "New name", "clear": true}
{"action": "type", "clear": true}
```

- The runner presses Command-A and delete. Deletes from the cursor would
  leave the text after it: a tap puts the cursor where it lands, in UIKit
  and SwiftUI fields alike.
- The step fails when the field still holds text after the keys, and the
  error shows the value. A secure field shows one dot per character. A
  field that shows its placeholder counts as empty.
- With a secret in `text`, the runner turns off XCTest's debug log before
  it reads the field.

## Hiding the keyboard

The keyboard covers the lower part of the screen after a `type`.
`hideKeyboard` hides it without acting in the app.

```json
{"action": "hideKeyboard"}
```

- It taps the key labelled `Hide keyboard`, which the iPad keyboard has at
  its lower right. XCTest's private `dismissKeyboard` finds the key by the
  same label. The field keeps its text. The label is matched in English,
  so the step may fail on a device in another language.
- It succeeds once a snapshot shows no keyboard, within 2 s of the tap.
  Without a keyboard it succeeds at once and does nothing.
- An iPhone keyboard has no hide key, so the step fails there. The error
  lists the keyboard's keys named by a word, such as `return` or `Done`,
  with their refs. Mark the step `optional` in a plan that also runs on an
  iPhone.
- The other ways act in the app. On iPadOS 27.2.1 in Settings, a tap beside
  the search field opened the row under it and left the keyboard up.
  `key return` pressed the keyboard's `search` key, which hid the keyboard
  there and may submit a form in another app. A swipe
  down on the search results hid the keyboard, because Settings hides it
  on scroll, but a swipe also scrolls, and an app that does not hide the
  keyboard on scroll keeps it.

## Accessibility actions

Some elements offer accessibility custom actions, which VoiceOver lists in
its rotor: a Reminders or Mail row's Delete and Flag, which a swipe
reveals. `accessibilityAction` performs one by name, without the gesture.

```json
{"action": "tree", "actions": true}
{"action": "accessibilityAction", "selector": {"type": "cell", "labelContains": "Milk"}, "name": "Delete"}
```

- A tree with `actions: true` ends a line with the element's actions, as
  `actions=Indent,Delete,Flag,"Show Details"`. A name with a space, a comma
  or a quote keeps its quotes. A child that repeats its shown parent's
  actions leaves them out: a row's children report the row's actions as
  their own. The JSON tree has `actions` on every element that has any.
- The tree reads the actions one element at a time, 2 to 3 ms an element
  on an iPad Pro. A tree of 250 elements took 0.65 s instead of 0.17 s. A
  snapshot that asks for the actions took more than 40 s for 401 elements,
  so other trees and the snapshots behind `changes` leave them out.
- The step waits up to `timeout` for a snapshot that shows the element. It
  reads the element's actions and fails, without acting, when none has
  `name`. The error lists the element's actions.
- It needs no point on the screen, so an element under another element or
  the keyboard still takes its action. It waits for the app to idle before
  and after, as a tap does, and reports `changes` like any action. A
  journal exports it with the selector it resolved.

## Picker wheels and sliders

`adjust` sets a picker wheel to one of its rows, or a slider to a position
from 0 to 1, and fails unless the element reaches it.

```json
{"action": "adjust", "selector": {"type": "pickerWheel", "index": 1}, "value": "25 min"}
{"action": "adjust", "selector": {"type": "slider", "label": "Screen brightness"}, "position": 0.5}
```

- `value` is a row's text. It can differ from the value the tree shows:
  Clock's alarm wheel shows `="7 o’clock"` for the row `7`. When no row has
  the text, the step fails with the value the wheel reached and the rows.
- A picker wheel has no identifier or label, so a selector names it by
  `type` and `index`. A journal exports a step on a ref the same way.
- A date picker in wheel style is a set of picker wheels, such as hour,
  minute and AM or PM. Each takes its own `adjust`. A compact date picker
  shows as buttons, such as `"Dec 17, 2026"` and `"1:00 PM"`. A tap on the
  time shows its wheels. A tap on the date shows an inline calendar of
  buttons, which `adjust` does not set: tap a day. Its month and year
  button shows two wheels.
- XCTest scrolls a wheel row by row with its accessibility actions. It took
  0.2 s on an iPad Pro.
- A slider moves with a finger on its thumb. Each slide turns 25 points away
  from the target first, so that the slider follows the whole way back. A
  slide moves the thumb a few points further than the finger: 9 to 15 points
  on Settings' brightness slider. The step slides again, less the overshoot
  it saw, until the position is within 0.005, at most four times. On an
  iPad Pro, that took two slides and about 3.7 s. XCTest's own
  `adjust(toNormalizedSliderPosition:)` drags fast once, and ended up to
  0.15 away from the target. A slide works in portrait and in landscape.
- The step fails when the selector matches neither a picker wheel nor a
  slider, or the element does not reach the target. It reports `changes` like
  any action, and its output is the element read after the step.

## Scrolling to an element

`scrollTo` swipes until a snapshot shows the element. It finds a row below the
fold, or in a lazy list that creates rows as they near the screen.

```json
{"action": "scrollTo", "selector": {"type": "button", "label": "Privacy & Security", "within": {"type": "collectionView"}}, "direction": "up"}
```

- It swipes the selector's `within` element, or else the app, in
  `direction`. `up` shows what is below.
- An element shows when its frame's centre lies inside the app and the
  `within` element.
- It fails after `maxSwipes`, or after a swipe that left the tree unchanged
  at the end of the content. The error gives the swipe count.
- Its output is the element with its ref. It takes no screen selector and no
  `retry`, since a repeat would swipe again.

## Coordinates from a screenshot

A coordinate read from a screenshot goes stale when the screen moves. A
scroll, a sheet or a turn puts something else under the finger, and the tap
succeeds on it. A `tapAt`, `drag` or `gesture` step with a `screenshot` checks
first:

```json
{"action": "tapAt", "x": 1180, "y": 840, "space": "pixels", "screenshot": "/path/to/03-find.png"}
```

- The step captures the screen. It compares a square around each press point
  with the same square of the screenshot: a tap's point, a drag's start, and
  each finger's first sample. The square's side is 8% of the screen's short
  edge.
- It fails without touching when a square's mean grey difference is 10 or
  more out of 255. It also fails when the screen's shape differs from the
  screenshot's, because the device turned or the screenshot is cropped. The
  error names the point and writes the current screen as
  `NN-<step id>-now.png`.
- The screenshot may be full size or scaled, such as the JPEG of MCP
  `screenshot`. Pixels are those of a full screenshot. Points and normalized
  coordinates count from the screen's top-left, as they do in an app that
  fills the screen.
- On an iPad Pro with iPadOS 27.2.1, the check took about 0.25 s. A JPEG of a
  still screen differed from its PNG by 5 or less. Text in a list scrolled by
  28 points differed by 14.5 or more. A blank area that moved, such as the
  empty part of a scrolled row, can look the same and pass.
- With a secret, the current screen is masked as a screenshot is before the
  comparison.
- A relative path resolves against the plan file's directory. `--from-screenshot`
  on `tap-at` and `drag` resolves against the current directory.

## Variables and secrets

`${NAME}` in a plan's strings is a variable. `run --var NAME=value` gives its
value, or else the environment does. `steps` takes `--var` too. MCP
`run_plan` and `run_steps` take `variables`, over the server's environment.
Shortcuts take their strings as given.

```json
{"action": "type", "selector": {"type": "secureTextField", "identifier": "login.password"}, "text": "${PASSWORD}"}
```

```sh
PASSWORD=hunter2 mobile-control run Examples/login-workflow.json --var EMAIL=person@example.com
```

- A name is letters, digits and `_`, and does not start with a digit.
- A variable goes in any string: `text`, selector fields, `url`, bundle
  identifiers, launch arguments and environment. Numbers, booleans and
  options such as `orientation` take none.
- A plan that uses a variable without a value fails before it runs.
- The journal records each step as the plan wrote it, with `${NAME}`, so an
  exported plan keeps the variables. It keeps the literal values that
  shortcuts and literal steps typed.

### Secrets

A result can show a variable's value. The changes and the tree after a `type`
show the typed text unless the field is secure. An error names the filled selector. `see`
and `find` return the text they read. `--secret NAME`, on `run` and `steps`,
or MCP `secrets`, replaces the value with `${NAME}` in every string of each
result, in the report and the journal.

With a secret, each image a step writes is masked: step screenshots, failure
context screenshots, the screenshots of `see`, `find` and `compare`, each
scene of `waitScreen`, and the baseline, actual and diff images of
`assertScreen`.

- The step reads the tree after the capture, 0.1 to 0.2 s on a device. It
  fills black the frames of elements whose identifier, label, title, value or
  placeholder holds the value.
- Vision reads the masked image, so `find` and `waitScreen` do not find the
  value.
- When the tree cannot be read, such as for an app not in front, the step
  fails and writes no image.
- A `describe` file and a `har` file show the value as `${NAME}`, also where
  a URL, a form body or a JSON string encodes it. A body that CFNetwork
  logged as base64 still shows it.
- Text no element holds, such as text drawn in a game, still shows.
- `watch`, `record` and `frames` take no secrets.

A run with a secret takes no `--video` and no launch with console. It fails
before any step plays, with an error that names the secret. A console of an
earlier launch that still runs fails it too, unless the run's first step
launches that app without console. A recording keeps up to 60 frames a second,
and a tree read per frame cannot keep up, so no mask covers each frame. This
holds even when the value goes
only into a secure field.

A `type` step whose text holds a secret types it as one event that XCTest
does not log. From that step to the end of the session, the runner turns off
XCTest's debug log, which shows the value of each element XCTest reads. So
the session's `xcodebuild.log` and `Session.xcresult` do not record the
value. The step needs the keyboard focus within 2 s and fails without it.
A `type` step with `clear: true` needs it too.

A secret the app itself logs is not replaced in two places. The app's log,
`logs/<bundle-id>.ndjson`, keeps the app's lines as written. The running
session's state keeps the messages of the log errors results listed, until
the session stops.

## Plans that run plans

A `runPlan` step plays another plan file's steps in its place, in the same
session. A flow such as a login can live in one file:

```json
{"id": "login", "action": "runPlan", "path": "flows/login.json", "variables": {"EMAIL": "${EMAIL}"}}
```

- `path` resolves against the calling plan's directory, or the current
  directory for `steps` and standard input.
- The called plan's `initialState` plays as its first step, then its
  commands. The caller's idle waits hold, and the called plan's
  `waitsForIdle` does not apply. Its `reportsChanges` and `failureContext`
  apply to its steps.
- A call that leaves another app current, such as a sign-in in Safari, ends
  with a `target` of the caller's app, with the id `<call id>/return`. Later
  steps act on the caller's app, but the other app stays in front. Add an
  `activate` before a step that reads the caller's elements. Such a step on
  an app in the background fails at once:
  see [How actions find elements](reports.md#how-actions-find-elements).
- Each called step's id gets the call's id and a slash in front, such as
  `login/submit`. Its files use a dash instead: `NN-login-submit.png`.
- The call's `variables` set the called plan's variables, and may name the
  caller's. A variable the call does not set takes the run's value.
- These fail before any step runs: a plan that runs itself, directly or
  through others, and a called plan with `finally` steps. Give such steps to
  the caller.
- A `runPlan` step takes no `optional` or `retry`. A finally step cannot run
  a plan.
- The journal records the called steps, not the `runPlan` step, so an export
  is flat.

[Examples/login-workflow.json](../Examples/login-workflow.json) runs
[Examples/flows/login.json](../Examples/flows/login.json).

## Plans across devices

Some flows need two devices: a message sent on one arrives on the other. A
plan's `devices` names them, and each step's `device` says where it plays:

```json
{
  "version": 27,
  "bundleIdentifier": "com.apple.mobilesafari",
  "devices": {"sender": "${SENDER}", "receiver": "iPhone 17"},
  "commands": [
    {"device": "receiver", "action": "openURL", "url": "http://192.168.4.23:8765/"},
    {"device": "sender", "action": "openURL", "url": "http://192.168.4.23:8765/"},
    {"device": "sender", "action": "type", "selector": {"type": "textField", "label": "Message"}, "text": "Hello"},
    {"device": "sender", "action": "tap", "selector": {"type": "button", "label": "Send"}},
    {"device": "receiver", "action": "wait", "selector": {"label": "Hello"}, "timeout": 10}
  ]
}
```

1. `run` starts or reuses a session on each device before the first step
   plays.
2. The prologue plays on each device, in the order of the devices' names.
   Its ids start with the device's name and a slash, such as
   `receiver/activate`.
3. The steps play in the plan's order. Each waits for the step before it,
   whatever that step's device. A `wait` on one device after an action on
   the other synchronises them.
4. The `finally` steps play on their devices, as in any plan, even when one
   device's runner broke. Those on the broken device fail, and the run
   reports the first error.
5. A `runPlan` step plays the called plan's steps on the step's device. A
   called plan has no `devices`.
6. The report has `devices`, each device's UDID by its name, in place of
   `device`. Each result names its `device`. Every device's files go into
   one directory: `--output`, or a new directory under
   `$XDG_STATE_HOME/mobile-control/artifacts`.
7. `--junit` writes one `testsuite`, and each testcase's name starts with
   its device, such as `receiver: 5-wait`.
8. Each session's journal records its own steps. Each step entry has its
   device's name, `planDevice`, and every device's journal, `planDevices`.
   `journal --export-plan --run ID` or `--last-run` on either session reads
   the other journals and rebuilds the whole plan.
   See [Exporting a plan](sessions.md#exporting-a-plan).

A plan with `devices` runs alone, without `--device`, `--matrix`,
`--repeat`, `--video` or `--screenshot`. The MCP tool `run_plan` runs it
without `device`.

[Examples/two-devices/message-across-devices.json](../Examples/two-devices/message-across-devices.json)
sends a message from one device to another through
[Examples/two-devices/board.py](../Examples/two-devices/board.py), a page
both devices load from the Mac. The receiver opens `/reset`, which clears
the last run's message:

```sh
Examples/two-devices/board.py &
mobile-control run Examples/two-devices/message-across-devices.json \
  --var SENDER=00008112-001164281A78A01E --var RECEIVER=2A774DC6-8886-4296-99BA-544C51AA9934 \
  --var BOARD=192.168.4.23:8765 --var MESSAGE="Hello from the iPad"
```

`BOARD` is the Mac's address on the devices' network. The example spells
the variable in its URL `$%7BBOARD%7D`, since a URL's host cannot hold
braces.

## Assertions

`assert` checks what the steps before it produced, so that a batch's `ok`
means something. It reads snapshots until one meets every expectation. At
`timeout` it fails with each unmet expectation and its actual value.

```json
{"action": "assert", "selector": {"type": "switch", "identifier": "wifi"}, "value": "1", "enabled": true}
{"action": "assert", "selector": {"type": "cell"}, "count": 3}
{"action": "assert", "selector": {"identifier": "error"}, "exists": false, "timeout": 2}
```

- An attribute expectation needs the element to exist. `exists: false` takes
  no other expectation.
- `count` counts the selector's matches in the whole tree. It takes no other
  expectation, ref or index.
- `value`, `label`, `enabled` and `selected` are read from the snapshot.
  `valueContains` and `labelContains` match as the selector fields of the
  same names do.
- `hittable` finds the element again through XCUITest's query, by type and
  identifier or label.
- The `exists` action only reports and never fails.

## Tree templates

`assertTree` checks a screen's structure in one step, against a template of
the tree: what the screen must show, not a copy of it.

```json
{"action": "assertTree", "path": "settings-sidebar.template", "timeout": 2}
{"action": "assertTree", "template": "cell\n button \"About\"\ncell\n button /Update$/"}
```

- `template` holds the template's text. `path` names a file that holds it,
  which resolves against the plan file's directory. The Mac reads the file
  when the run starts, and the journal keeps the step with its path. `${NAME}`
  fills in `template` and `path`, but not in the file.
- [Template lines](reports.md#tree-templates) are compact tree lines without
  refs and frames. Start from `tree --template`, or MCP `tree` with
  `template: true`, on the screen as it should be. Then delete the lines
  that may change, and loosen a label or a value to a regular expression.
- A template matches the tree's lines, every element the tree shows, not the
  interactive ones only. A template from `tree --template --interactive`
  matches too, since a line's element may be any descendant of its parent
  line's element.
- The step reads snapshots until one matches, as `assert` does. At `timeout`
  it fails with the first template line without a match, once the lines
  before it match:
  `assertTree within 1.0 s: template line 13 has no match: button "Bluetooth, Off" #com.apple.settings.bluetooth`.
  With a tree `failureContext`, `nearby` lists the elements whose label or
  identifier is close to that line's.
- A template leaves out frames, which differ across devices. It has no size
  check.
- A journal exports the step as written.

[Examples/settings-structure.json](../Examples/settings-structure.json)
checks Settings' sidebar and General's rows.

## Screen baselines

`assertScreen` checks that a whole screen looks as it did: it compares the
upright screenshot with a baseline PNG, pixel by pixel.

```json
{"action": "assertScreen", "path": "baselines/settings-general.png", "space": "normalized", "timeout": 1,
 "mask": [{"region": {"x": 0, "y": 0, "width": 1, "height": 0.035}},
          {"selector": {"identifier": "com.apple.settings.bluetooth"}}]}
```

- `path` names the baseline, which resolves against the plan file's
  directory. A plan names one baseline per step. Baselines differ by device
  model and orientation, so a plan run on several devices puts a variable
  in the path: `"baselines/${DEVICE}/home.png"`.
- `mask` lists what changes on its own, such as a clock, an avatar or a
  live map. `{"selector": ...}` covers every element the selector matches in
  the tree, or the one its `index` or `ref` names. `{"region": ...}` covers a
  region in `space`: points (the default), normalized or pixels. The status
  bar is not in the app's tree, so a region covers its clock. The step fills
  the masks black in the screen, as it covers secrets, and leaves their
  pixels out of the comparison. A baseline it writes records its masks in
  the PNG's description. The comparison also leaves out those pixels, so a
  masked element that moved or resized since does not fail the step.
- A pixel differs when its red, green or blue differs by more than 10% of
  the range. The step fails when the share of pixels that differ, outside
  the masks, is above `maximumDifference` (0.1%). A text caret or a
  spinner then fails the step: mask it.
- The step takes screenshots until one matches, or until `timeout`. Each
  takes about 0.5 s on an iPad Pro, with the tree read for a selector mask.
- The output is `{"kind": "screenCompared", "screenCompared": {...}}`: the
  `baseline`, the `difference` as a share, `differingPixels`,
  `comparedPixels` outside the masks, and `masked`, the count of frames the
  masks filled.
- On failure the step writes `NN-<id>-actual.png`, the screen with the masks
  filled, and `NN-<id>-diff.png`, the screen faded with differing pixels red
  and masks black. The error names both, and the output's `actual` and
  `diff` hold their paths:
  `the screen differs from the baseline in 96.48% of its pixels (3636731 of 3769440), above 0.10%: actual …-actual.png, diff …-diff.png`.
- A missing baseline fails the step, which writes the screen, masks filled,
  as the baseline. Check it, and run the plan again.
- A baseline of another size or orientation fails the step with both sizes:
  `the baseline is 1668x2388 pixels (portrait), the screen 2388x1668 pixels (landscape)`.
- `run --update-baselines` (`updateBaselines` in MCP `run_plan`) rewrites a
  baseline when its step would fail, and the step passes with
  `wroteBaseline: true`.
- On a simulator, set the status bar with a `statusBar` step before the
  first `assertScreen`, and clear it in `finally`. On a device, mask the
  status bar.
- `assertScreen` takes no `retry`: a retry would pass on the baseline its
  first attempt wrote.

[Examples/settings-screen.json](../Examples/settings-screen.json) checks
Settings' General screen.

## Layout checks

`assertLayout` checks the screen for the bugs a locale, a text size or an
orientation brings out. It reads the tree and OCR on one screenshot, and
fails with each finding:

```json
{"action": "assertLayout", "ignore": [{"type": "button", "identifier": "clearText"}], "overlay": true}
```

1. **Truncated:** an OCR line ends in an ellipsis that cuts an element's
   label, value or placeholder short. Of the elements whose frames meet the
   line, the finding names the smallest whose text has a word that starts
   with the line's last word. OCR can read a row's title and its value as
   one line, and a field can draw its placeholder past its frame, so the
   line's position alone does not name the element. A text that ends in an
   ellipsis of its own, such as `Loading…`, is not truncated. A
   `staticText` wholly on the screen is also truncated when OCR in its
   frame shows only the start of its label, at most 90% of its letters, as
   a clipped label does.
2. **Overlap:** the frames of two interactive elements intersect, and
   neither holds the other. A clear button inside a search field, or a
   switch inside its cell, is held. Only elements that scroll together
   count: elements in the same scrolling element (a table, collection view,
   scroll view, web view or text view), or both outside any. A row passes
   under the navigation bar as the list scrolls.
3. **Off screen:** an interactive element outside any scrolling element
   crosses an edge of the screen. A list's rows run past the screen as it
   scrolls, and an element wholly off the screen belongs to a view kept
   there, such as a hidden sidebar.

- Interactive elements are those `tree --interactive` shows. A keyboard is
  left out.
- `ignore` lists selectors whose elements, and their descendants, every
  check leaves out: an overlap the design means, or a label that differs
  from its text on purpose.
- `languages`, `fast` and `minimumTextHeight` read the text as
  [see](vision.md) does. A [sweep](#sweeps) sets `languages` from its locale.
- Small targets are left to `audit`, which runs every type of Apple's
  accessibility audit: its `hitRegion` type reports a hit area that is too
  small.
- The output is `{"kind": "layout", "layout": {...}}`: `findings`, each with
  its `kind` (`truncated`, `overlap` or `offScreen`), its `elements` (ref,
  type, label, identifier, value, placeholder and frame in points), `shown`,
  the OCR line of a truncation, and `edges`, the edges an element off the
  screen crosses. `textsChecked` and `elementsChecked` count what the
  checks looked at. The error lists the first ten findings:

  ```
  2 layout findings:
  - e1001 textField placeholder="Timer Timer" @690,1082,61.5x28 shows "Beschreibung Beschreibung Tim..."
  - e1007 staticText "system:Radial system:Radial" @485.5,1135,244x27.5 shows "Ton Ton system:Radial system:... ›"
  ```
- `overlay: true` writes `NN-<id>-overlay.png`, the screenshot with each
  finding's elements boxed, and the output's `overlay` holds its path.
- The step takes about 0.7 s on an iPad Pro. Wait for the screen first
  with `waitStable`: text that animates in reads as cut. A banner over the
  app, such as a notification, can read as a truncated element under it.
  Mark the step `optional` to report its findings and go on.

## Sweeps

`run --matrix` plays a plan once in each combination of a matrix's values,
in one session, to find what breaks under a locale or a text size nobody
tried:

```sh
mobile-control run Examples/settings-layout.json --matrix Examples/matrices/settings-pseudo.json --junit sweep.xml
```

```json
{
  "locale": ["de_DE", "ar"],
  "pseudo": ["none", "doubleLength", "rightToLeft"],
  "appearance": ["light", "dark"],
  "orientation": ["portrait", "landscapeLeft"],
  "contentSize": ["large", "accessibility-extra-extra-extra-large"]
}
```

A matrix lists one or more axes, each with its values. The combinations
take the axes in this order:

| Axis | Values | Takes effect through |
| --- | --- | --- |
| `locale` | Locale identifiers, such as `de_DE` or `zh-Hans_CN` | Launch arguments `-AppleLanguages (de) -AppleLocale de_DE`. The language is the part before `_` |
| `pseudo` | `none`, `doubleLength`, `rightToLeft` | Launch arguments `-NSDoubleLocalizedStrings YES`, or `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` |
| `appearance` | `light`, `dark` | An `appearance` step after the prologue |
| `orientation` | as the `orientation` step | An `orientation` step after the prologue |
| `contentSize` | as the `contentSize` step | Launch argument `-UIPreferredContentSizeCategoryName`, which UIKit apps honour. On a simulator, also a `contentSize` step before the launch, which the system and SwiftUI apps follow |

- A matrix with `locale`, `pseudo` or `contentSize` needs a plan with
  `initialState` `launch`: the launch arguments follow the plan's own. The
  run fails before any step plays otherwise.
- The setup steps belong to the prologue, with ids `matrix-contentSize`,
  `matrix-appearance` and `matrix-orientation`.
- Each combination gets a directory named by its values, joined by `-`,
  such as `de_DE-rightToLeft`, inside `--output` or a new directory in the
  session's. Several plans add a directory per plan, such as
  `1-login/de_DE-rightToLeft`.
- `--junit` writes a `testsuite` per plan and combination, named by both:
  `Examples/settings-layout.json de_DE-rightToLeft`.
- The run prints an array of reports, one per plan and combination, in
  plan order. Each report's `combination` holds its values.
- Each `assertLayout` without `languages` reads the locale's language,
  then English, when Vision reads that language. Vision reads English
  without `languages`.
- Each `assertScreen` compares with a baseline in a directory named by the
  combination, beside the plan's: `baselines/home.png` becomes
  `baselines/de_DE-dark/home.png`.
- The device keeps the last combination's appearance, orientation and, on
  a simulator, content size. Undo them in `finally`, which plays after each
  combination.

[Examples/settings-layout.json](../Examples/settings-layout.json) checks the
layout of Settings' General and About screens.
[Examples/matrices/settings-pseudo.json](../Examples/matrices/settings-pseudo.json)
sweeps it over German, German at double length and German right to left.

## Repeats

`run --repeat N` plays each plan N times in one session, to tell a flaky
plan from a flaky app, and to benchmark it:

```sh
mobile-control run Examples/measure-settings.json --repeat 10 --measure --junit repeats.xml
```

- Each repeat starts from a fresh launch: an `activate` or `target` start
  becomes a `launch`. `--no-fresh-launch` plays the first repeat as
  written, and the later ones activate the app it left running.
- Each repeat gets a directory `repeat-<n>`, inside `--output` or a new
  directory in the session's, with its `report.json`. Several plans add a
  directory per plan, such as `1-login/repeat-3`.
- `--junit` writes a `testsuite` per plan and repeat, such as
  `Examples/measure-settings.json repeat 3`.
- The run exits 1 when any repeat fails. `--repeat` and `--matrix` exclude
  each other.

The run prints a report per plan, an array for several plans:

| Field | Holds |
| --- | --- |
| `repeats`, `passed` | The repeats played, and those without a failed step |
| `steps` | Per step id, in the order the repeats first played them: `played`, `failed`, `skipped`, `failureRate` (failed over played, absent when no repeat played the step), `errors` with their counts, the most frequent first |
| `steps[].seconds`, `response`, `settled` | `samples`, `median`, `minimum` and `maximum` over the plays that passed, since a failure's `seconds` hold its timeout. `response` and `settled` come from measured steps |
| `runs` | Per repeat: `succeeded`, `failedStep`, `artifacts` and `footprint` |
| `memory` | With `--memory`. See below |

A step that a failure before it left out counts in neither `played` nor
`failed`. A step that no repeat reached keeps its place in `steps`, with
`played` 0 and no `failureRate`.

### Memory

On a simulator, `--memory` reads the app's footprint with `footprint`
after each repeat, and runs `leaks` on it after the last. A simulator's app
is a process of the Mac, and a device's is not, so `--memory` fails on a
device before any step plays.

```sh
mobile-control run loop.json --repeat 6 --no-fresh-launch --memory --device "iPad (A16)"
```

- `memory.footprints`: bytes after each repeat, `null` where the app had
  exited. Each repeat's `footprint.json` holds footprint's report.
- `memory.growthPerRepeat`: the least-squares slope of the footprints over
  the repeats, in bytes. One noisy sample moves it less than it moves the
  difference of the first and the last.
- `memory.growsEveryRepeat`: each footprint exceeds the one before.
- `memory.leaks`: the count and bytes `leaks` found, and `leaks.txt`, its
  report, beside the repeats' directories.

With a fresh launch, each footprint is a new process's, which shows how
much memory the plan's path takes. With `--no-fresh-launch`, a footprint
that grows on every repeat points to a leak.

## Bisecting

`bin/bisect-plan` finds the commit that broke a plan, with `git bisect run`.
At each commit it builds the app's scheme for the device, installs the app
and plays the plan from a fresh launch:

```sh
cd ~/Developer/MyApp
git bisect start HEAD v1.4
git bisect run ~/Developer/tools/mobile-control/bin/bisect-plan \
    --project MyApp.xcodeproj --scheme MyApp ~/plans/login.json
```

- The device is `--device`, else the device of the running session, else the
  configured device, as for any command. A simulator boots first.
- The build goes into `.git/bisect-plan` with `-allowProvisioningUpdates`,
  so each commit's build is incremental. The scheme must build one iOS app.
  `--configuration` defaults to `Debug`. `--workspace` replaces `--project`.
- The run uses the device's session, or starts one that ends after
  `--idle-timeout` seconds (1800) without a request. So one session serves
  every commit.
- `--attempts N` plays a flaky plan up to N times. The commit is good at the
  first pass, and bad when every attempt fails.
- Keep the plan outside the repository, or the bisect plays each commit's
  own version of it.

The script exits 0 when the plan passes and 1 when it fails. It exits 125
when the build fails, so the bisect skips the commit. It exits 128, which
aborts the bisect, on a usage error, an `xcodebuild: error:` such as an
unknown scheme or destination, a device that is not ready, a failed install,
or a run that fails before a step.

## Diffing runs

`diff` compares two runs of one plan step by step, such as the base build's
and the change's, so that a reviewer sees what changed on screen:

```sh
mobile-control run login.json --screenshot-each --output runs/base
mobile-control install build/Change.app
mobile-control run login.json --screenshot-each --output runs/change
mobile-control diff runs/base runs/change --output runs/diff
```

- `--screenshot-each` writes `NN-<id>-after.png` and `NN-<id>-after.json`
  after each step past the prologue: the screen, and the tree with the
  screenshot's scale. A screenshot that fails leaves no capture and a note.
  A tree that fails, as when the app is not running, leaves the capture
  without a tree. Secrets are hidden in both.
- `diff` reads the two directories and builds nothing. It matches steps by
  id, so a skipped optional step does not shift the steps after it. A step
  only one run captured is listed in `onlyInA` or `onlyInB`.
- Give each step an `id`. A step without one is named by its position, so
  a step added to the plan moves every later step without an id to
  `onlyInA` or `onlyInB`, and `diff` compares none of them.
- A step changed when its tree gained, lost or changed an element, or when
  a larger share of its screenshot than `--maximum-difference` (0.001)
  differs, or when the screenshots' sizes differ.
- Elements match by identifier, then by type and label, first among the
  elements under ancestors with the same identifiers, then anywhere. A
  matched element changes in its type, label, identifier, value,
  placeholder, enabled or selected state, or in a frame edge or side that
  moved more than `--frame-tolerance` points (2). Elements come from the
  compact tree, as [tree templates](#tree-templates) read them.
- The screenshots compare upright, pixel by pixel, as `assertScreen`
  compares a [baseline](#screen-baselines). `--mask` takes an `assertScreen`
  mask, `{"region": {...}}` in `--space` or `{"selector": {...}}`, and
  leaves its pixels out of both screenshots. A selector finds its elements
  in each step's tree.
- A device's status bar shows the time, which the app's tree does not
  hold. On an 11-inch iPad Pro, a changed minute and date differed in 0.15%
  of the pixels, above the default maximum. Mask the status bar of runs
  minutes apart: `--mask '{"region": {"x": 0, "y": 0, "width": 834,
  "height": 24}}'` in portrait. A simulator's `statusBar` step fixes the
  time instead.
- `--output` (default `diff`) must be empty or new. For each changed step
  it gets `NN-<id>-a.png`, `NN-<id>-b.png` and `NN-<id>-diff.png`, the
  difference with differing pixels red. `diff.md` has a section per
  changed step with its tree changes and the three images by file name.
  Upload the images with the github-upload skill and replace the names with
  the URLs to post it on a pull request.
- `diff` prints the report. As diff(1) does, it exits 0 when nothing
  changed, 1 when a step changed or only one run has it, and 2 when it
  cannot compare the runs, as when a directory holds no captures or
  `--output` is not empty.

| Field | Holds |
| --- | --- |
| `maximumDifference` | The share of a screenshot's pixels that may differ |
| `compared` | The steps both runs captured |
| `changed` | Per changed step: `id`, `tree` with `added`, `removed` and `changed` lines, `screen` with `difference`, `differingPixels` and `comparedPixels`, `screenChanged`, true when `difference` is above `maximumDifference`, `sizeMismatch`, `treeMissing`, and `images` |
| `unchanged`, `onlyInA`, `onlyInB` | Step ids |
| `markdown` | The path of `diff.md` |

## Response times

A measured step reports how quickly the screen answered its touch, as a user
sees it. Its `seconds` cannot: they include XCTest's waits.

```json
{"action": "tap", "selector": {"identifier": "com.apple.settings.general"}, "measure": true, "maximumResponse": 0.25}
```

1. The Mac starts the session's frames stream before the step and waits for
   its first frame, which shows the screen before the touch.
2. The runner stamps the step's first synthesized touch with the device's
   uptime, the clock of each frame's capture time.
3. Once the step succeeds, the Mac follows the frames until the screen
   settles, or for 5 s after the touch.

The result's `measurement` holds:

- `response`: seconds from the touch to the first frame that differs from
  the last frame before it. `null` when no frame differed within `timeout`.
- `settled`: seconds from the touch to the frame after which the screen held
  still for `quiet` seconds (0.3). A change after that quiet time, such as
  content that loads later, does not count. `null` without a response, or
  when the screen still changed at `timeout`.
- `frames`: the frames from the response to the settled frame, both
  included.
- `framesPerSecond`: the capture rate the stream reached from the frame
  before the touch to the last of those frames. The runner counts every
  capture, also the identical ones it does not send, so a response in one
  frame has a rate too. Absent without a response.
- `captureSeconds`: the longest capture of those frames. Absent without a
  response.

A frame differs as [`watch`](vision.md) decides, so JPEG noise and a blinking
caret do not count. A frame's time is when its capture finished, and its
pixels come from some time during the capture. So `response` and `settled`
can run late by one capture interval plus `captureSeconds`: on an iPad Pro,
about 17 ms plus 16 ms at 60 fps. That compares builds, but it does not
count single dropped frames. The touch time includes the
synthesized event's trip through XCTest, and a tap selects on lift, 0.05 s
after the press.

- The times count from the touch on the device's clock, so idle waits do
  not change them. They only lengthen the step's `seconds`.
- A step that fails reports no measurement. The step fails when the frames
  do not start, the stream ends, or its touch went through XCTest, which the
  runner does not stamp: an element action that XCUITest's query had to
  find. `--measure` leaves such a step unmeasured instead.
- `maximumResponse` fails the step when `response` is above it or nil:
  `the screen responded in 0.175 s, above maximumResponse 0.05 s`.
- Streaming costs the device captures during the step, and the run waits
  until the screen settles: about 0.25 s more per measured tap in Settings
  on an iPad Pro.
- `run --junit` writes the measurement in the testcase's `system-out`:
  `response 0.213 s, settled 0.387 s (quiet 0.3 s), 11 frames captured at
  58 fps, in up to 18 ms each`.

[Examples/measure-settings.json](../Examples/measure-settings.json) measures
taps in Settings.

## Traces

`run --trace <template>` records an Instruments trace of the plan's app on
a device while the plan runs. The template is any that `xcrun xctrace list
templates` names, such as `"Time Profiler"`.

```sh
mobile-control run plan.json --trace "Time Profiler"
```

1. Before the first step, `xctrace record` launches the app when the plan's
   `initialState` is `launch` or the app does not run, so startup is in the
   trace. The start step then activates the app. Otherwise xctrace attaches
   to the running app.
2. The run waits until xctrace reports that the recording has started.
3. After the last step, finally steps included, the run stops the recording
   and waits for xctrace to save it, for up to 300 s. The report's `trace`
   and the JUnit suite's `system-out` name it.

The run's directory then holds:

| File | Holds |
| --- | --- |
| `trace.trace` | The trace. Open it in Instruments, or read it with `xcrun xctrace export` |
| `trace-steps.json` | `started`, the trace's start, and per step its `id`, `action`, `status`, `prologue`, and `start` and `end` in seconds on the trace's timeline |
| `trace.txt` | xctrace's output |

A step's span runs from its first attempt to the end of its result, the
app's log and crash report included.

- xctrace attaches only to a development-signed app. A run on another app
  fails before the first step:
  `--trace needs a development-signed app, and com.apple.Preferences is not:
  xctrace cannot attach to it`.
- xctrace ends an app it launched when the recording stops.
- xctrace's command line holds the start step's launch arguments and
  environment, and `ps` shows it. A run whose launch holds a secret's value
  fails before the first step.
- The trace records on a device, not a simulator.
- A session with a device log refuses a trace: a Time Profiler recording
  failed to start while the device log recorded on the same iPad.
- A `launch` step inside the commands ends the traced process.
- With `--repeat` or `--matrix`, each run records its own trace into its
  directory.
- A plan with `devices` takes no `--trace`.
- MCP `run_steps` takes `trace`, the template.
