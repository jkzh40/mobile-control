---
name: mobile-control
description: >-
  Drive installed iPhone and iPad apps on physical devices and simulators from
  the Mac: tap, type, swipe, drag, pinch and other timed multi-finger gestures,
  rotation, simulated location, screenshots, the accessibility tree and its
  custom actions (a row's Delete or Flag), screen OCR, crash reports, app
  logs and screen recordings. Use when a task needs to operate or inspect an
  iOS app on a device or simulator, replay gestures for a benchmark, or check
  what an app shows. Backed by the mobile-control CLI and its MCP server.
---

# mobile-control

The `mobile-control` CLI (on PATH, a link into `~/Developer/tools/mobile-control`)
drives an installed app through a signed XCUITest runner. Its MCP server is
`mobile-control mcp`.

## Choose the interface

- **MCP tools**: for interactive work. The server's instructions and tool
  descriptions explain the workflow. Output is compact: trees as text with
  refs, screenshots as 1024 px JPEG.
- **CLI**: for plans in files, artifacts in a chosen directory, and anything
  a shell script repeats. `~/Developer/tools/mobile-control/README.md`
  § Commands lists the commands.

## Workflow

1. Find the device and the app: `mobile-control devices --available-only`,
   then `mobile-control apps <query> --device <UDID>`. The stderr line
   `using <device>: …` names the device each command chose.
2. Run `mobile-control session start --device <UDID>` before more than one
   command, and `mobile-control session stop` at the end.
3. Read the screen with `tree` (`--interactive` narrows it). Act on a ref
   from the latest tree: `tap <bundle-id> --ref e12`. Without a ref, select
   by `--id`, then `--label`, with `--type`.
4. Batch a path whose screens you know, such as tab, then menu, then row,
   into one plan, `steps` command or `run_steps` call. Read the tree once
   at the end.
5. Read each action's `changes` instead of calling `tree` again. Check
   `status`, `appExited`, `crash` and `logErrors` in every result. A tap
   that changed nothing lists the controls inside its element in `hint`:
   tap one of those instead of guessing coordinates.
   To read an app's `print` output, start it with `--console`: each
   result's `console` lists the new lines, and
   `logs/<bundle-id>.console` in the session directory holds all.
6. `mobile-control journal` summarizes the session.
   `journal --export-plan plan.json` turns it into a replayable plan.
7. When a step fails or the app crashes, `mobile-control report` writes a
   bug bundle in the session directory: `repro.json`, `clip.mp4` when a
   recording ran, the screen, logs and `report.md` for the issue.

## Gotchas

- A command without `--device` uses the one running session's device. With
  several sessions, it uses the configured device's session or fails. With
  none, it starts a session on the configured device that ends after 60 s
  without a request.
- A device must be unlocked, paired, with Developer Mode and Settings →
  Developer → Enable UI Automation on. `mobile-control activate-device
  --device <UDID>` says whether it is reachable and unlocked. A session start on a locked device
  prints `<device> is locked: unlock it to continue` and waits up to 240 s.
  Ask the user to unlock it: it cannot be done remotely.
- Relaunch an app with a plan whose `"initialState"` is `"launch"`, not with
  `xcrun simctl launch` or `devicectl`. The run after an outside relaunch
  reports `appExited` on its first step.
- Force-close an app with a `forceClose` step, not `show appSwitcher` and a
  drag. It swipes the app's cards away, so an app in front enters the
  background first. `terminate` ends the process with no lifecycle events.
- Wait with `wait-stable` or `wait`, not fixed pauses. `wait-stable` also
  waits while an activity indicator shows.
- A `tapAt`, `drag` or `gesture` whose coordinates came from a screenshot
  takes its path as `"screenshot"`. It then fails instead of acting where
  the screen moved.
- A row's Delete or Flag behind a swipe is an accessibility custom action.
  `tree --actions` lists them, and `accessibility-action <bundle-id> Delete
  --ref e12` performs one without the swipe.
- Set a picker wheel or a slider with `adjust`, not a drag: `adjust
  <bundle-id> --to "25 min" --type pickerWheel --index 1`, or `--position
  0.5` on a slider. A wheel's row text can differ from the value it shows.
- Check how a whole screen looks with an `assertScreen` step and a baseline
  PNG. Its first run writes the baseline and fails. Mask the status bar and
  anything live with `mask`, and rewrite baselines with `run
  --update-baselines`.
- Find truncated text, overlapping controls and controls off the screen
  with an `assertLayout` step. Play its plan in each locale, pseudolanguage,
  appearance, orientation and text size with `run plan.json --matrix
  matrix.json`. The plan needs `"initialState": "launch"`, since the locale
  and text size are launch arguments.
- Time how quickly the screen answers a tap with `"measure": true` on the
  step, or `run --measure`. The result's `measurement` gives `response` and
  `settled` in seconds from the touch. `"maximumResponse": 0.25` fails a
  slower step. A step's `seconds` include XCTest's waits.
- Tell a flaky plan from a flaky app with `run plan.json --repeat 10`. It
  reports each step's failure rate, errors, and the median and range of
  its `seconds`, `response` and `settled`. On a simulator, `--memory
  --no-fresh-launch` adds the app's footprint after each repeat, its
  growth a repeat, and what `leaks` finds.
- Profile a plan's workload with `run plan.json --trace "Time Profiler"`
  on a device. It writes `trace.trace` and `trace-steps.json`, each step's
  start and end on the trace's timeline. The app must be
  development-signed.
- Show what a change does on screen: play the plan with `run plan.json
  --screenshot-each --output runs/base` on each build, then `diff
  runs/base runs/change`. It lists the steps whose tree or screenshot
  changed, and writes `diff.md` with both screenshots and the diff image
  of each, for a pull request comment. Give each step an `id`: a step
  without one is matched by its position, so an added step hides the
  later ones from the diff.
- Find the commit that broke a plan with `git bisect run
  ~/Developer/tools/mobile-control/bin/bisect-plan --project App.xcodeproj
  --scheme App plan.json` in the app's repository. It builds, installs and
  plays the plan at each commit, and skips a commit that does not build.
- Test a flow between two devices, such as a message that one sends and
  the other receives, with one plan whose `devices` names both. Each step
  names its `device`, and the steps play in order across them. A `wait` on
  the receiver after the sender's action synchronises them.
- Check a whole screen with one `assertTree` step, not many `assert` steps.
  `tree <bundle-id> --template` prints a starting template. Delete the lines
  that may change, and write `/regex/` for a label that varies.
- Find the screens that crash, log errors or fail the audit with `crawl
  <bundle-id> --max-depth 2 --deny "Wi-Fi|Bluetooth"`. It writes
  `crawl/graph.json` and a plan per screen. It taps buttons, so deny labels
  that change what the device keeps, such as Dark.
- Check an app's deep links with `deep-links <bundle-id> --urls links.txt`.
  `deep-links --from-app App.app` prints its schemes and domains to start
  links.txt. Each link reports the app in front, a crash, the screen's
  titles, audit issues and log errors.
- XCTest drops the time between fingers. For exact timing, write a plan with
  `gesture` steps and `"waitsForIdle": false`, separated by `pause` steps.

## Reference

The pages are in `~/Developer/tools/mobile-control/docs/`.

| When | Read |
| --- | --- |
| Writing or debugging a plan, selectors, variables, assertions | `plans.md` |
| Timed gestures, alerts, permissions, simulator controls, installs | `system.md` |
| Reading tree lines, `changes` or failure context | `reports.md` |
| A game, map or screen the tree does not describe | `vision.md` |
| Session choice, the journal, app logs, recordings | `sessions.md` |
| Crawling an app's screens, fingerprints, the graph | `crawl.md` |
| Checking an app's deep links | `deep-links.md` |
