---
name: mobile-control
description: >-
  Drive installed iPhone and iPad apps on physical devices and simulators from
  the Mac: tap, type, swipe, drag, pinch and other timed multi-finger gestures,
  rotation, simulated location, screenshots, the accessibility tree, screen
  OCR, crash reports, app logs and screen recordings. Use when a task needs to
  operate or inspect an iOS app on a device or simulator, replay gestures for
  a benchmark, or check what an app shows. Backed by the mobile-control CLI
  and its MCP server (mcp__mobile-control).
---

# mobile-control

The `mobile-control` CLI (on PATH, a link into `~/Developer/tools/mobile-control`)
drives an installed app through a signed XCUITest runner.
`~/Developer/tools/mobile-control/README.md` lists the commands and their
shared options. The rest of the reference is in `docs/` beside it. Read
`docs/plans.md` and the Timed gestures section of `docs/system.md` before
writing a plan.

## Choose the interface

- **MCP tools** (`mcp__mobile-control__*`): `tree`, `run_steps`, `run_plan`,
  `screenshot`, `element_at`, `see`, `find`, `compare`, `wait_for_screen`,
  `watch`, `location`, `journal`, `start_recording`, `stop_recording`,
  `clip_video`, `list_devices`, `list_apps`, `start_session`,
  `stop_session`. Output is compact: trees as text with
  refs, screenshots as 1024 px JPEG. Prefer them for interactive work.
- **CLI**: for plans in files, artifacts in a chosen directory, and anything
  a shell script repeats.

## Rules

1. Find the device and the app first: `mobile-control devices --available-only`,
   then `mobile-control apps <query> --device <UDID>`. The stderr line
   `using <device>: …` names the device each command chose.
2. Start a session before more than one command:
   `mobile-control session start --device <UDID>`. Each command then takes a
   fraction of a second instead of seconds. Stop it with
   `mobile-control session stop`. A script that runs one command per line
   runs `session start` before its commands and `session stop` after them.
3. A command without `--device` uses the one running session's device. With
   several sessions, it uses the configured device's session or fails. With
   none, it starts a session on the configured device that the next
   commands reuse, and that ends after 60 s without a request. Pass
   `--device` when two sessions run or when no session runs.
4. Read the screen with `tree`: one line per element, with a ref such as
   `e12`. Narrow it with `--interactive`, `--root e12` or `--max-elements`.
   Take a screenshot only for what the tree does not show: rendered content,
   colour, images. Crop it to a ref with the MCP `screenshot` tool. A
   `tapAt`, `drag` or `gesture` whose coordinates came from a screenshot
   takes its path as `"screenshot"`, and fails instead of acting where the
   screen moved since.
5. Act on a ref from the latest tree: `mobile-control tap <bundle-id> --ref e12`,
   or `{"selector": {"ref": "e12"}}` in `run_steps`. A ref names exactly the
   element the tree showed. Fall back to `--id`, then `--label`, with a type.
6. Read each action's `changes` (`added` lines, `changed` attributes by ref,
   `moved` groups for scrolls, `removed` refs) instead of
   calling `tree` again. Call `tree` when `changes.settled` is false or lines
   were `omitted`. Never discard an action's output: it carries the result.
7. Check `status`, `appExited`, `crash` and `logErrors` in every result. A
   crash fails the step and includes the report's top frames.
   Relaunch an app with a plan whose `"initialState"` is `"launch"`, with
   `launchArguments` when it needs them, not with `xcrun simctl launch` or
   `devicectl`. The run after an outside relaunch reports `appExited` on its
   first step.
8. Wait with `wait-stable` (or `waitStable`) or `wait --id`, not fixed pauses.
   Both settle only when no activity indicator shows.
9. Batch a path whose screens you know into one `run_steps` call or plan,
   such as tab, then menu, then row. Read the tree once at the end.
10. For gestures with exact timing, write a plan with `gesture` steps and
    `"waitsForIdle": false`, and separate gestures with `pause` steps. XCTest
    drops the time between fingers.
11. A device must be unlocked, paired, with Developer Mode and Settings →
    Developer → Enable UI Automation on. `mobile-control activate-device
    --device <UDID>` says whether it is reachable and unlocked. A session start
    on a locked device prints `<device> is locked: unlock it to continue` and
    waits up to 240 s. Ask the user to unlock it then: it cannot be done
    remotely.
12. At the end, `mobile-control journal` summarizes the session (failures,
    crashes, log errors). `journal --export-plan plan.json` turns it into a
    replayable plan.

## Common commands

| Task | Command |
| --- | --- |
| Accessibility tree | `mobile-control tree <bundle-id>` (`--json` for every attribute) |
| Tap, type | `mobile-control tap <bundle-id> --ref e12`, `mobile-control type <bundle-id> "text" --ref e7` |
| Type into the focused field, press a key | `mobile-control type <bundle-id> "text"`, `mobile-control key <bundle-id> return` (return, delete, tab, space) |
| Wait for the screen | `mobile-control wait-stable <bundle-id>`, `mobile-control wait <bundle-id> --id done [--gone]` |
| What is at a point in a screenshot | `mobile-control element-at <bundle-id> <x> <y> --space pixels` |
| Screenshot, OCR | `mobile-control screenshot <bundle-id>`, `mobile-control see <bundle-id>` (`--icons` is slower) |
| Swipe, drag | `mobile-control swipe <bundle-id> up`, `mobile-control drag <bundle-id> 0.5 0.8 0.5 0.3 --space normalized` |
| Rotate | `mobile-control orientation <bundle-id> landscapeLeft` |
| Simulated location | `mobile-control location set --latitude 30.19 --longitude -97.67`, `location route --waypoint a,b --waypoint c,d --speed 20`, `location clear` |
| Fresh launch with arguments | a plan with `"initialState": "launch"` and `launchArguments`, run by `mobile-control run plan.json` |
| Record the screen | simulator: `mobile-control record start` / `record stop`, or `--video` on a command; device: `session start --video`; cut with `mobile-control clip <video> <from> <to>` |
| Device app log | `mobile-control session start --device-log`; the log lands in the session directory at `session stop` |
