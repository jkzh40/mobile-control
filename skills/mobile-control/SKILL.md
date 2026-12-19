---
name: mobile-control
description: >-
  Drive installed iPhone and iPad apps on physical devices and simulators from
  the Mac: tap, type, swipe, drag, pinch and other timed multi-finger gestures,
  rotation, simulated location, screenshots, the accessibility tree and its
  custom actions (a row's Delete or Flag), screen OCR, crash reports, app
  logs and screen recordings. Use when a task needs to operate or inspect an
  iOS app on a device or simulator, replay gestures for a benchmark, or check
  what an app shows. Backed by the mobile-control MCP server and its CLI.
---

# mobile-control

The `mobile-control` MCP server drives an installed app through a signed
XCUITest runner. The `mobile-control` CLI (on PATH, a link into
`~/Developer/tools/mobile-control`) runs the same steps from a shell.

## Choose the interface

- **MCP tools**: for interactive work, whenever the harness offers the
  `mobile_control` server, also through codemode. Results are compact: trees
  as text with refs, each action's `changes`, and screenshots as images in
  the same result. The tool schemas and descriptions list every step and
  field.
- **CLI**: only for plan files, artifacts in a chosen directory, scripts and
  CI, or a harness without MCP. See § CLI.

Do not run `mobile-control --help`, or search `docs/` and `Examples/`, to
learn a step: the `run_steps` description lists every step and its fields.
A pinch is a `gesture` step with one `touches` path per finger. A GPS
route is a `locationRoute` step. A simulator app's HTTP traffic is a `networkRecording`
step, a `launch` with `standIns: ["network"]`, the app's requests, then a
`har` step. On a device, run a plan on a development-signed app with
`--trace Network`, then `xcrun xctrace export --har` its trace into an
existing folder. A simulator app's clock and time zone move with a `clock` step
after a `launch` with `standIns: ["clock"]`. Reset it in `finally`. A
simulator's Low Power Mode, thermal state, memory warnings and battery are a
`deviceState` step. The app reads the battery only after a `launch` with
`standIns: ["battery"]`. Reset it in `finally`. A simulator app gets
Bluetooth peripherals after a `launch` with `standIns: ["bluetooth"]` and
`MOBILE_CONTROL_BLUETOOTH` in its environment, from a host you start first,
such as `StandIns/bluetooth/host/peripherals.py`.

## Reach the tools

- Declared tools, as in Claude Code: call `mcp__mobile_control__run_steps`
  and the others directly.
- Codemode, as in pi: the tools are not declared. Call them from a
  `codemode` script as `tools.mcp__mobile_control__<tool>`. A result is the
  MCP `CallToolResult`: print its text and pass its images to `image()`.
  `describeTool("mcp__mobile_control__run_steps")` returns a tool's schema.
- In a script, do not call `tree` after `run_steps`, and do not slice or
  drop the `run_steps` text. End the script with the whole result, read
  its `changes`, and decide on the next call. Leave `reportsChanges` on.

```js
const r = await tools.mcp__mobile_control__run_steps({
  bundleIdentifier: "com.example.App",
  steps: [
    { action: "tap", selector: { ref: "e12" } },
    { action: "tap", selector: { label: "Settings", type: "button" } },
    { action: "waitStable" },
    { action: "screenshot" },
  ],
});
for (const c of r.content) c.type === "image" ? image(c) : text(c.text);
```

## Workflow

1. Find the app with `list_apps` and a query. Pass `device` with the UDID
   from `list_devices` when more than one device is available.
2. Read the screen once with `tree` (`interactive: true` narrows it).
3. Act with `run_steps` on refs from the latest tree: `{"action": "tap",
   "selector": {"ref": "e12"}}`. Without a ref, select by `identifier`,
   then `label`, with `type`. Batch a path whose screens you know, such as tab, then
   menu, then row, into one call.
4. Read each action's `changes` instead of calling `tree` again. After a
   tap that opens a screen, `changes.screen` lists the elements on the
   new screen with their refs. Call `tree` only when lines were omitted,
   or `changes.settled` is false and `changes.unsettled` shows a load: an
   activity indicator, or elements that came and went. An element that
   moves for good, such as a map's position, does not need a `tree`.
   A tap that changed nothing lists the controls inside its element in
   `hint`: tap one of those instead of guessing coordinates.
   An action that changed pixels its `changes` do not explain, such as a
   pinch on a chart or a map, returns `pixels` and a JPEG of the region:
   read it instead of taking a screenshot.
5. Check `status`, `appExited`, `crash` and `logErrors` in every result.
   A failed step's `context` holds the interactive tree and the elements
   near its selector: act on it before reading the tree again.
6. When you need pixels, such as a chart, a map or a colour, end the batch
   with a `screenshot` step, or call `screenshot` with a `ref` or `region`
   to crop it. The image comes back in the same result.
7. A tool starts the device's session when it has none. The server stops
   the sessions it started when it exits.
8. Mark a flow with `journal` and `mark` `{"start": name}` and `{"stop":
   name}`. `journal` with `exportPlan` and `marked` turns it into a
   replayable plan for `run_plan`.
9. When a step fails or the app crashes, `report` writes a bug bundle:
   `repro.json`, `clip.mp4` when a recording ran, the screen, logs and
   `report.md` for the issue.

## CLI

Use it for plans in files, artifacts in a chosen directory, scripts and
harnesses without MCP. `~/Developer/tools/mobile-control/README.md`
§ Commands lists the commands.

1. `mobile-control devices --available-only` and `mobile-control apps
   <query> --device <UDID>` find the device and the app. The stderr line
   `using <device>: …` names the device each command chose.
2. Run `mobile-control session start --device <UDID>` before more than one
   command, and `mobile-control session stop` at the end. A command without
   a session starts one that ends after 60 s without a request.
3. `tree`, `tap <bundle-id> --ref e12`, `steps <bundle-id> '<JSON steps>'`
   and `run plan.json` print a JSON report. Read its `changes`, `error`,
   `context` and `hint`. Do not discard them with `>/dev/null`, `2>&1 |
   grep` or `| head`: they replace the next `tree`.
4. To read an app's `print` output, start it with `--console`: each
   result's `console` lists the new lines, and
   `logs/<bundle-id>.console` in the session directory holds all.
5. `mobile-control journal` summarizes the session. `journal --export-plan
   plan.json` turns it into a replayable plan. `mobile-control report`
   writes the bug bundle.

## Gotchas

- Without `device`, a tool or command uses the one running session's
  device. With several sessions, it uses the configured device's session or
  fails.
- A device must be unlocked, paired, with Developer Mode and Settings →
  Developer → Enable UI Automation on. `mobile-control activate-device
  --device <UDID>` says whether it is reachable and unlocked. A session
  start on a locked device prints `<device> is locked: unlock it to
  continue` and waits up to 240 s. Ask the user to unlock it: it cannot be
  done remotely.
- Relaunch an app with `initialState` `"launch"`, not with `xcrun simctl
  launch` or `devicectl`. The run after an outside relaunch reports
  `appExited` on its first step.
- Force-close an app with a `forceClose` step, not `show appSwitcher` and a
  drag. It swipes the app's cards away, so an app in front enters the
  background first. `terminate` ends the process with no lifecycle events.
- Wait with `waitStable` or `wait`, not `pause`. `waitStable` also waits
  while an activity indicator shows.
- A `tapAt`, `drag` or `gesture` whose coordinates came from a screenshot
  takes its path as `"screenshot"`. It then fails instead of acting where
  the screen moved.
- A row's Delete or Flag behind a swipe is an accessibility custom action.
  `tree` with `actions: true` lists them, and an `accessibilityAction` step
  with `name` and the row's selector performs one without the swipe.
- Set a picker wheel or a slider with an `adjust` step, not a drag: `value`
  `"25 min"` on a `pickerWheel`, or `position` 0.5 on a slider. A wheel's
  row text can differ from the value it shows.
- Check a whole screen with one `assertTree` step, not many `assert` steps.
  `tree` with `template: true` returns a starting template. Delete the
  lines that may change, and write `/regex/` for a label that varies.
- Check how a whole screen looks with an `assertScreen` step and a baseline
  PNG. Its first run writes the baseline and fails. Mask the status bar and
  anything live with `mask`, and rewrite baselines with `run_plan` and
  `updateBaselines`.
- Find truncated text, overlapping controls and controls off the screen
  with an `assertLayout` step. Play its plan in each locale,
  pseudolanguage, appearance, orientation and text size with `mobile-control
  run plan.json --matrix matrix.json`. The plan needs `"initialState":
  "launch"`, since the locale and text size are launch arguments.
- Time how quickly the screen answers a tap with `"measure": true` on the
  step, or `measure` on `run_plan`. The result's `measurement` gives
  `response` and `settled` in seconds from the touch. `"maximumResponse":
  0.25` fails a slower step. A step's `seconds` include XCTest's waits.
- Tell a flaky plan from a flaky app with `mobile-control run plan.json
  --repeat 10`. It reports each step's failure rate, errors, and the median
  and range of its `seconds`, `response` and `settled`. On a simulator,
  `--memory --no-fresh-launch` adds the app's footprint after each repeat,
  its growth a repeat, and what `leaks` finds.
- Profile a plan's workload with `trace` `"Time Profiler"` on `run_steps`,
  or `mobile-control run plan.json --trace "Time Profiler"`, on a device.
  It writes `trace.trace` and `trace-steps.json`, each step's start and end
  on the trace's timeline. The app must be development-signed.
- Show what a change does on screen: play the plan with `run_plan` and
  `screenshotEach` on each build, then `diff_runs` on the two run
  directories. It lists the steps whose tree or screenshot changed, and
  writes `diff.md` with both screenshots and the diff image of each, for a
  pull request comment. Give each step an `id`: a step without one is
  matched by its position, so an added step hides the later ones from the
  diff.
- Find the commit that broke a plan with `git bisect run
  ~/Developer/tools/mobile-control/bin/bisect-plan --project App.xcodeproj
  --scheme App plan.json` in the app's repository. It builds, installs and
  plays the plan at each commit, and skips a commit that does not build.
- Test a flow between two devices, such as a message that one sends and
  the other receives, with one plan whose `devices` names both. Each step
  names its `device`, and the steps play in order across them. A `wait` on
  the receiver after the sender's action synchronises them.
- Find the screens that crash, log errors or fail the audit with `crawl`
  and `maxDepth` 2, denying labels such as `"Wi-Fi|Bluetooth"`. It writes
  `crawl/graph.json` and a plan per screen. It taps buttons, so deny labels
  that change what the device keeps, such as Dark.
- Check an app's deep links with `deep_links` and `urls`. `deep_links` with
  `fromApp` returns a built app's schemes and domains to start the list.
  Each link reports the app in front, a crash, the screen's titles, audit
  issues and log errors.
- XCTest drops the time between fingers. For exact timing, write a plan with
  `gesture` steps and `"waitsForIdle": false`, separated by `pause` steps.

## Reference

The pages are in `~/Developer/tools/mobile-control/docs/`. Read them for a
plan file or a result you cannot interpret, not to learn a step's fields.

| When | Read |
| --- | --- |
| Writing or debugging a plan, selectors, variables, assertions | `plans.md` |
| Timed gestures, alerts, permissions, simulator controls, installs | `system.md` |
| Reading tree lines, `changes` or failure context | `reports.md` |
| A game, map or screen the tree does not describe | `vision.md` |
| Session choice, the journal, app logs, recordings | `sessions.md` |
| Crawling an app's screens, fingerprints, the graph | `crawl.md` |
| Checking an app's deep links | `deep-links.md` |
