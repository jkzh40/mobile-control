# mobile-control

Drives an installed iPhone or iPad app, on a device or a simulator, from the
Mac: taps, typing, swipes, timed multi-finger gestures, rotation, simulated
location, screenshots, live frames, screen recordings, the accessibility tree,
screen OCR, crash reports and app logs. The target app needs no source and no
re-signing.
A signed XCUITest runner does the work on the device, and the
`mobile-control` CLI, or its MCP server, sends it commands.

## Requirements

- macOS 14 or later, with Xcode 26 or 27 (checked with 27.2) and XcodeGen for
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
sources change. The configuration lives in
`$XDG_CONFIG_HOME/mobile-control/config.json` (`~/.config` by default).
`--device` and `--team` override it per command.

A command without `--device` chooses its device in this order, and names it
on standard error:

1. One session runs: its device.
2. Several sessions run: the configured device when it has one of them.
   Otherwise the command fails and lists them.
3. No session runs: the configured device.

`session start` always uses `--device` or the configured device.

The runner builds when a session starts and no build matches its inputs: the
runner's sources, `MobileControlKit`, the project, the selected Xcode and the
team. One build serves every simulator. A device build serves the devices it
was built for, and builds again for a new device, which registers it with the
team. `--rebuild` builds anyway, and `mobile-control build` builds now.

## Sessions

A session is one XCUITest run on the device: the runner listens on a TCP port
and serves commands until it is stopped.

```sh
mobile-control session start            # about 4 s when the runner build is reused
mobile-control tree com.apple.Preferences    # about 0.3 s in a session
mobile-control session stop             # prints the session directory and device logs
mobile-control session status
```

- `session start` leaves a session running for `session stop`. A command
  uses the device's session when it has one. Without one, it starts a
  session that lingers: the commands after it reuse it, and it ends after
  60 s without a request (`--idle-timeout`). So a script that runs one
  command per line pays the start once. `record start`'s session goes on
  after the recording, for `session stop`. The MCP server stops the
  sessions it started when its input closes. See [MCP server](#mcp-server).
- `session start` and MCP `start_session` stop a lingering session and
  start one that lasts until `session stop`. A lingering session that ends
  when idle writes no `sessionStopped` entry in its journal.
- A command that names the device by UDID, or uses the configured device,
  finds a running session without listing the devices.
- A session from `session start` ends after 30 minutes without a request or
  a frames stream (`--idle-timeout`), so a session whose CLI died does not
  hold the device.
- The runner serves requests one at a time, in arrival order. It skips a
  request whose client closed the connection before it started, as a client
  does when it times out. `session stop` waits 10 s for the runner to answer,
  which it does after its current step. When the runner does not answer, or
  xcodebuild does not end within 120 s after it, `session stop` sends
  xcodebuild SIGTERM, and SIGKILL 5 s later.
- Each session has a directory under `$XDG_STATE_HOME/mobile-control/sessions`
  (`~/.local/state` by default). It holds the journal, the app logs, and one
  directory of files per command run in the session. It stays after the
  session ends.
- A device is reached through the tunnel Xcode keeps open while it tests, as
  `<UDID>.coredevice.local`. A simulator is reached on localhost.

## Commands

Each command prints a JSON report and exits 1 when a step failed. The JSON is
indented on a terminal and compact otherwise.

```sh
mobile-control devices [--available-only] [--json]
mobile-control activate-device [--device <name or UDID>]  # boot a simulator, or check a device is unlocked
mobile-control apps [query] [--device <name or UDID>] [--json]
mobile-control tree <bundle-id> [--interactive] [--root e12] [--max-elements 50] [--json]
mobile-control tap <bundle-id> --ref e12            # an element of the last tree
mobile-control tap <bundle-id> --type button --id login.submit
mobile-control tap <bundle-id> --text General       # text or --image icon.png on the screen
mobile-control tap-at <bundle-id> 0.5 0.5 --space normalized [--screenshot shot.png]   # fails if the screen moved there
mobile-control element-at <bundle-id> 64 108 --space pixels   # what is at a point
mobile-control type <bundle-id> "person@example.com" --type textField --id login.email
mobile-control type <bundle-id> "more text"          # into the focused element
mobile-control key <bundle-id> return               # return, delete, tab or space
mobile-control wait <bundle-id> --type button --label Done [--gone]
mobile-control wait-stable <bundle-id> [--quiet 0.3] [--timeout 5]
mobile-control wait-screen [--text Continue [--gone]] [--quiet 0.3] [--timeout 10]   # by pixels
mobile-control watch [--seconds 30] [--scenes N] [--no-analysis]                     # a JSON line per scene
mobile-control exists <bundle-id> --type searchField
mobile-control press <bundle-id> --label Photo --seconds 2
mobile-control swipe <bundle-id> up [--ref e12]     # the app, or an element
mobile-control scroll-to <bundle-id> --label Privacy [--within-type table] [--direction up] [--max-swipes 10]
mobile-control drag <bundle-id> 600 2100 600 600 --space pixels --velocity 1500
mobile-control orientation <bundle-id> landscapeLeft
mobile-control home                                  # System, over whichever app is in front
mobile-control button volumeUp                       # home, volumeUp, volumeDown, action or camera
mobile-control show controlCenter                    # appSwitcher, notificationCenter, controlCenter, spotlight
mobile-control open-url https://example.com          # or an app's deep link
mobile-control siri "What time is it"
mobile-control appearance dark
mobile-control alert <bundle-id> Allow [--timeout 5]   # a button on the front alert
mobile-control permission grant location <bundle-id>   # grant, revoke or reset; a simulator only
mobile-control push <bundle-id> --payload '{"aps": {"alert": "Hi"}}'   # or --file push.json; a simulator only
mobile-control status-bar --time 9:41 --battery-level 100 | --clear   # a simulator only
mobile-control clipboard "text" | clipboard          # set or read; a simulator only
mobile-control biometric match                       # enroll, unenroll, match or fail; a simulator only
mobile-control location set --latitude 30.19 --longitude -97.67
mobile-control location route --waypoint 30.19,-97.66 --waypoint 30.30,-97.70 --speed 20 [--interval 1]
mobile-control location clear
mobile-control install build/Example.app            # or an .ipa
mobile-control uninstall <bundle-id>
mobile-control reset-app <bundle-id> [--path build/Example.app]
mobile-control screenshot <bundle-id> [--ref e12 | --region x y w h] [--max-size 1024] [--jpeg]
mobile-control frames [--seconds 5] [--count N] [--quality 0.6] [--fps 60] [--output DIR]
mobile-control describe <bundle-id>
mobile-control audit <bundle-id>
mobile-control see <bundle-id> [--icons] [--objects] [--barcodes] [--overlay see.png]
mobile-control find <bundle-id> --text Continue     # or --reference icon.png [--region x y w h] [--overlay find.png]
mobile-control compare <bundle-id> --reference slot.png --region 20 30 64 64 [--minimum-score 0.8]
mobile-control record start [--quality 0.6] [--fps 60] | stop   # the screen, on demand
mobile-control clip recording.mp4 12.5 20           # seconds 12.5 to 20 of a recording
mobile-control journal [--since N] [--follow]       # the session in short, or new entries
mobile-control journal --export-plan plan.json [--mark login | --run ID | --last-run] [--keep-reads]
mobile-control journal mark start login | mark stop login   # name a range of the journal
mobile-control run plan.json [more.json …] [--var EMAIL=a@b.c] [--junit report.xml]   # - reads standard input
mobile-control steps <bundle-id> '[{"action": "doubleTap", "selector": {"ref": "e12"}}]' [--var NAME=value]
```

- `run` plays its plans one after another in one session, and exits 1 when
  any fails. It prints the report, or an array of reports for several plans.
  With several, `--output DIR` gets a directory per plan, named by its
  position and file name, such as `1-login`.
- `--junit report.xml` writes a JUnit report for CI: a `testsuite` per plan
  and a `testcase` per step played, finally steps included. A failed step
  has a `failure` with its error, its earlier attempts and its context's
  tree, and a skipped step has `skipped`. Each testcase's `system-out`
  lists the paths of the step's files, context screenshot and crash report,
  and its log errors. The suite's lists the run's directory and videos.
- `steps` runs a JSON array of steps, as a plan's `commands` are written,
  with the shortcuts' flags. It is the counterpart of MCP `run_steps`, and the
  CLI's way to `assert`, `doubleTap`, `gesture`, `pause`, `launch`,
  `activate`, `target`, `terminate`, `idleWaits` and `runPlan`, which have
  no shortcut.
- Before its action, a shortcut brings the app forward, launching it when it
  is not running. `--fresh-launch` terminates and launches it, and
  `--current-state` leaves it as it is.
- `--screenshot` adds a screenshot after the last step. `--video` records the
  run, from frames of `--video-quality`: see [Recordings](#recordings).
- `--output DIR` chooses the directory for the run's files. The default is a
  new directory in the session's. Each step's file is named
  `NN-<step id>.<extension>`, NN the step's position after the steps that
  start the app, as in a default step id.
- `key` leaves out escape and the arrow keys: XCTest types them only from a
  hardware keyboard, and without one they report success and do nothing.
- `location` runs on the Mac through devicectl, for devices and simulators,
  with or without a session. A route goes on moving while later commands run.
- `install`, `uninstall` and `reset-app` run on the Mac, through simctl on
  a simulator and devicectl on a device, with or without a session.
  `reset-app` uninstalls the app and installs it again, which clears its
  data and permissions. It installs from `--path`, or on a simulator
  without it, from a copy of the installed bundle. A device needs `--path`:
  devicectl cannot copy an installed app off the device. A path that holds
  another app fails the reset before it uninstalls. In a session, a launch
or activate of an app that is not installed fails at once, also after an
`uninstall`.
- `orientation` runs in the runner, through XCTest, for devices and
  simulators. An app that supports one orientation on a device stays in it.
- `see`, `find`, `compare` and `wait-screen` run the plan steps of the same
  names: see [Vision](#vision).
- `see` reads text and rectangular controls in about 0.5 s. `--icons` adds
  contour-based icon candidates, which take seconds more. `--objects` adds
  regions that stand out as objects, and `--barcodes` QR codes and barcodes
  with their payloads, 0.4 s more. See [Vision](#vision).
- `screenshot` writes the full PNG. `--ref` or `--region` in points crops it,
  `--max-size` fits its long edge, and `--jpeg` encodes it as JPEG, as MCP
  `screenshot` does. The result goes next to the PNG as `<name>-cropped`, and
  the report's last result names it.
- `frames` reports the stream's rate, gaps and frame sizes. `--output` writes
  each frame as a JPEG.

### Trees and refs

`tree` prints one line per element worth reading, indented one space per
shown ancestor:

```
e1 application "FliteDeckPro" @0,0,1032x1376
  e25 button "Route Info" #flightNotesButton ={"selected":"false"} @78,80,93x28
```

A line holds the ref, the type, the label, `#` and the identifier, `=` and the
value, the frame in points, and `disabled` or `selected`. A value that holds a
JSON object shows with sorted keys. An element shows when it has an
identifier, a label, a value or a placeholder, or takes input, and its frame
is not empty. Text or an image without an identifier that repeats its
parent's label is left out, and a keyboard shows as one line. `--json` prints the whole tree with every
attribute.

- A ref names an element for the session: `--ref e25`, or `{"ref": "e25"}` as
  a plan's selector. An element whose identifier no other element of its type
  has shared in the session keeps its ref while it keeps its type and identifier, wherever the app
  moves it. Any other element keeps its ref while it keeps its type and its
  label or shared identifier, its nearest uniquely identified ancestor, and
  the last uniquely identified element before it there. In a list, a row's
  text and icons keep their refs while rows above scroll away. A ref never
  names another element later in the session.
- `tap`, `doubleTap`, `press` and `type` take a snapshot, about 0.05 s on a
  simulator and 0.1 to 0.2 s on a device, find the element there by its ref or
  selector, and act at the centre of its frame. That skips XCUITest's element
  query, which takes about a second, and on iOS 27 misses some SwiftUI
  buttons that the snapshot types as buttons. When the snapshot does not show
  the element inside the app, they find it through the query, which waits
  for it: a ref by its type and identifier, or else its type and label.
  `exists` on a ref reads the snapshot. `wait`, `waitGone` and `swipe` find
  the element through the query.
- A tap at the centre of a frame, `tapAt`, and the touches of `doubleTap`
  and `press` play as one synthesized event between XCTest's idle waits.
  That skips the interruption check and the app lookups of XCTest's own
  tap, about 0.5 s a tap on a device. A system alert in front takes such a
  tap: answer it with `alert`.
- A selector built from a ref has the element's `index` among the elements it
  matches, in tree order, when the tree it came from holds more than one. A
  step on a ref reports that selector as `resolvedSelector`.
- A tap at the centre of a frame does not check that the element takes hits:
  an overlay above it takes the tap. The keyboard is the exception: a step
  whose element's centre lies under the keyboard, and is not one of the
  keyboard's keys, fails without tapping. Such a tap presses a key, or on
  an iPad, iPadOS 27.2.1, lands between keys, does nothing, and succeeds.
- A step that reads the app's elements or frame fails at once when the app
  is not in front, and says to `activate` it: every element action, `tree`,
  `describe` and `audit`. On an iPad, iPadOS 27.2.1, XCTest did not answer
  such a step within 60 s. `screenshot`, `pause`, `button`, `alert` and the
  other system steps run.

### Reports

Each step's result has its `status` (`ok`, `failed`, or `skipped` for an
optional step that failed), `seconds`, `error` when it failed, its `output`,
and the app's `appState` after it. These come when they apply:

- `changes`: after a step that acts on the app, what it changed in the tree,
  element by element, keyed by ref. An action on a ref counts from the
  snapshot it acts on. Any other step counts from the last full snapshot. The runner waits up to 2 s for the tree
  to hold still for 0.2 s with no activity indicator shown first, and
  `settled` says whether it did.
  - `added`: the tree line of each new element.
  - `changed`: each element whose attributes changed, as its identity and
    each change, for example `e24 button "Flight" #flightButton:
    value.selected "false"→"true"` or `@5,80,63x28→5,90,63x28`. A JSON value
    shows only its changed keys. Three or more elements that only moved by
    the same offset, within a point, share a line, as a scroll moves them:
    `moved 0,-556: e205 e207 e208`.
  - `removed`: the identity of each element that is gone: ref, type, label
    and identifier.

  A report lists at most 120 lines and counts the rest in `omitted`.
  Interactive calls report changes: shortcuts unless `--no-changes` is
  given, and MCP tools unless `reportsChanges` is false. A plan file reports
  them only when it or the step sets `reportsChanges`, since a replay checks
  its steps' results and the changes cost snapshots after each action.
- `timing`: where the step's seconds went. The runner reports `lookup`
  (the check that the app is in front, the snapshot the element is found
  in or the changes count from, and XCUITest's query), `action` and
  `settle` (the wait for the tree to hold still, and the changes). The Mac
  adds `transport` (the request's round trip outside the runner: the
  connection, coding, and a wait behind another request), `check` (a
  [screenshot check](#coordinates-from-a-screenshot)), `context` and
  `diagnostics` (the app's log and crash reports). A stage the step did not
  go through is left out. MCP tools leave `timing` out. The journal keeps it.
- `attempts`: the errors of the attempts before the last, of a step that
  retried. See [Plans](#plans).
- `performed`: true on a failed step whose action ran, such as a tap whose
  changes cannot be read.
- `context`: on a failed step that looks for an element or acts on the
  screen, while the app is in front, what the screen showed after it, so
  that the caller need not read it in another call. `failureContext` says
  what:
  - `tree`: `tree`, the interactive tree as compact text, at most 60 lines,
    and `nearby`, the lines of at most 5 elements the selector may have
    meant: those whose identifier or label equals the selector's, whatever
    their type, then those closest to it, ignoring case: at most 15% of
    their characters apart, or holding it, or held in it, at up to twice
    its length.
    A tree without interactive elements gives a screenshot instead.
  - `screenshot`: `screenshot`, the path of a PNG named
    `NN-<step id>-context.png`.
  - `none`: nothing.

  Interactive calls default to `tree`: shortcuts, `steps` and MCP
  `run_steps`. A plan file defaults to `none`.
- `appExited`: the app stopped since the previous step, or during this one,
  without a step that stops it. The step fails. When the exit came before the
  step, the step did not run, unless it is a step that does not need the app
  as it was: `launch`, `activate`, `terminate`, `target`, `button`,
  `openURL`, `siri`, `appearance` and `show`. Such a step runs and keeps
  `appExited`. So the prologue's
  `activate` brings forward an app relaunched outside mobile-control. The
  runner tracks the app's process, since XCTest reports an app that crashed
  as running until a query touches it.
- `crash`: the crash report of an app that exited: process, exception,
  signal, termination reason and the crashed thread's top frames. The full
  `.ips` lands in the run's directory. A simulator's reports come from
  `~/Library/Logs/DiagnosticReports`, filtered by the simulator's UDID and the
  app. A device's come through devicectl. An app that exits without crashing
  leaves no report, and the search gives up after 10 s.
- `logErrors`: on a simulator, the app's errors and faults logged since the
  previous step, repeats folded into one line with a `count`, at most 20 with
  the rest counted in `logErrorsOmitted`. See [App logs](#app-logs).

### App logs

On a simulator, the first step on an app starts `log stream` for the app's
process at the default level and above, leaving out Apple's subsystems. The
stream writes `logs/<bundle-id>.ndjson` in the session directory and ends
with the session.

A device's log needs root through `log collect`. `session start --device-log`
records it through `xctrace` instead, which needs none. xctrace records every
process, keeps the last two minutes, starts a few seconds after the session,
and can be read only once saved. When the session stops, it saves the trace,
which takes up to a minute, and writes each app's lines to
`logs/<bundle-id>.ndjson`, in the simulator's format. Their errors go to the
journal. Steps on a device report no `logErrors`.

### Screen capture

The runner captures the screen one way, for screenshots, live frames and
recordings: it asks XCTest's test daemon for the screen in an encoding, and
for the interface orientation, at once.

- A capture holds the panel's pixels as the panel is laid out, portrait on
  every iPhone and iPad. A screenshot's PNG carries an EXIF orientation tag,
  inserted without re-encoding, so viewers and ImageIO show it upright.
  `pixels` coordinates, `see`, `find` and the MCP crops are in the upright
  image.
- A `screenshot` step writes a lossless PNG: about 0.1 s on the device, half
  of what `XCUIScreen` takes.
- A frames stream runs beside the session's steps, on the session's port. The
  runner captures JPEGs at most `--fps` times a second, at `--quality`, 0.6 and
  60 by default. Each capture overlaps the send of the frame before, and one
  frame is in flight, so a slow network slows the stream instead of queueing
  frames. A capture identical to the previous frame in the same orientation is
  not sent: a still screen sends nothing.
- At the defaults an 11-inch iPad Pro streams 53 to 60 fps of 220 KB frames
  over USB or Wi-Fi, and an iPhone 17 Pro up to 100 fps with `--fps 120`.
  JPEG 0.6 keeps OCR and template matching as they are on the lossless
  capture.
- A session does not reach its idle timeout while a stream runs.

### Recordings

- A recording is an H.264 .mp4 made from the session's frames, each at the
  time the device captured it, on any device or simulator. The Mac decodes
  each JPEG in hardware and turns it upright only when the interface is not
  portrait. The first frame sets the video's size, and a frame of the other
  aspect is letterboxed into it. The average rate is about 10 Mbit/s for an
  11-inch iPad Pro. A still screen sends no frames, so the video holds a
  frame until the next one, and holds the last one until the recording
  stops.
- `record start` runs a worker process that records until `record stop`. A
  device without a session gets one, which goes on after the recording.
  The start returns once the first frame is written, and fails after 15 s
  without one. Its error counts the frames that arrived and were dropped,
  and gives the runner's capture error.
- `--video` on a command records the run into `recording.mp4` in its
  artifacts directory. A run with a `--secret` takes no `--video`: see
  [Variables](#variables).
- `clip` cuts seconds of a recording into a new file, without re-encoding.
  The journal notes when each recording started.

### Journal

Each session writes `journal.jsonl` in its directory: a timestamped line per
step with its result, its run, the app, and how far the app's log ran, and a
line per session start and stop, recording start and stop, and mark start
and stop. It is the session's record for review. An entry's sequence number
is its line, counted from 1.

- A session's start records the journal's `schema`, 2. `journal` reads only
  journals of its own schema.
- A run is one call that plays steps: a shortcut, `steps`, `run` or an MCP
  tool. Its id is the time it started, such as `20261201-130108-460`.
- `journal` summarizes the running session, or the one `--file` names: its
  failures, crashes, recordings and marks, its last runs, the most frequent
  log errors, and the last steps, each with its sequence number. The last
  line is `next: N`. `--since N` summarizes the entries after N, so an
  agent reads each entry once.
- `journal --follow` prints each new entry as a JSON line with its `seq`,
  until the session stops. `--since N` starts after entry N.
- `journal mark start <name>` and `journal mark stop <name>` name the
  entries between them. Marks nest, and do not overlap partly: a stop of a
  mark that is not open, or that has a mark open inside it, fails.

```sh
mobile-control journal mark start login
mobile-control tap com.example.app --ref e12
mobile-control journal mark stop login
mobile-control journal --export-plan login.json --mark login
```

`journal --export-plan plan.json` writes the steps whose action ran as a
plan on the first app a step acted on. A `launch` or `activate` of that app
as the first step becomes the plan's `initialState`, with the launch's
arguments and environment. Otherwise `initialState` is `none`.
[Examples/exported-general-about.json](Examples/exported-general-about.json)
is one, exported from a session with ref steps on an iPad's Settings.

- `--mark <name>` exports the steps inside the last mark of that name,
  `--run <id>` the steps of a run, and `--last-run` those of the last run.
- A step that failed after its action ran, such as a tap whose changes
  cannot be read, has `performed: true` and is kept. A step that failed
  before it acted is left out and listed.
- A prologue step stays when it changes what the replay has: an `activate`
  of an app that is not in front, a `target` of another app, `idleWaits` set
  the other way, and every `launch`.
- Read-only steps are left out: `tree`, `screenshot`, `describe`, `exists`,
  `elementAt` and `see`. `--keep-reads` keeps them.
- A step keeps `optional` and `retry`, and an optional step that was
  skipped stays: the replay may meet what it handles.
- A `waitStable` goes before a step that acts at once (`tap`, `doubleTap`,
  `press`, `type`, `key`, `swipe`, `tapAt`, `drag` or `gesture`) when the
  step before it changed the screen and its `changes` settled. The pauses
  between an agent's calls let the screen settle, and a replay has none. A
  step whose changes did not settle, or were not reported, gets no wait,
  since the screen may never hold still.
- A ref becomes the step's `resolvedSelector`. A tap on an element with
  neither an identifier nor a label becomes a tap at its centre, and other
  steps on such an element are left out and listed. A step whose selector
  needs an index is kept and listed: elements added before it shift the
  index.

## Vision

`see`, `find`, `compare` and `waitScreen` are steps that run on the Mac. The
first three ask the runner for a screenshot, write it as the step's PNG, and
decode it once for the analysis and the overlay. Their frames are in upright
screenshot pixels. To act on a match, use a
[screen selector](#screen-selectors), which the journal keeps. A step's
`overlay` writes the screenshot with a box over each result, labelled with its
id or rank, as `NN-<step id>-overlay.png`. `--overlay` on the CLI copies it to
a file, and the MCP tools return it as a JPEG.

- `see` reports what Apple Vision read: `{"kind": "seen", "seen": {...}}`.
  It fails when the analysis fails.
- `find` reports its matches, ranked by score, and fails when nothing
  matches. A text scores 1 when it equals the query, 0.92 when it holds the
  query's words, and less for part of the query's words or a close spelling.
  `waitScreen` scores text the same way.
- `compare` reports its scores, and fails below `minimumScore`, as an
  assertion for a screen without a tree.
- `waitScreen` reports the scene that ended the wait, and fails at
  `timeout`. See [Watching the screen](#watching-the-screen).
- A region is in `space`: points (the default), pixels of the upright
  screenshot, or normalized from 0 to 1 across it.
- The journal records these steps with their outputs. An exported plan
  keeps `find`, `compare` and `waitScreen`, and `see` with `--keep-reads`.

- `find --reference` finds an image anywhere on the screen, at 0.75 to 1.5
  times its size (`--scale-min`, `--scale-max`), in about 0.5 s on an 11-inch
  iPad Pro. A coarse pass correlates the reference with a smaller copy of the
  screen at each scale, by FFT, over the reference's opaque pixels. The best
  places are scored at full size within a few pixels. A match's `score` is
  the mean of its grey correlation, absolute so that dark mode's swapped
  light and dark still match, and its edge correlation, which confirms the
  outline. Matches that overlap keep the best, and `--region` limits the
  search.
- `compare` scores a known region against a reference scaled to fill it:
  `score`, the grey and edge correlations, the colour difference and Vision's
  feature-print distance.
- A reference whose opaque pixels are one shade, such as a crop of a blank
  area, fails `find` and `compare`: it would match everywhere.
- A reference with transparent pixels counts only its opaque ones. Crop
  references from an upright screenshot of the same device to match at
  scale 1.

### Watching the screen

`watch` and `wait-screen` follow the frames stream and take a scene each time
the screen changes and settles. They are the pixel counterparts of the tree's
changes, `wait-stable` and `wait`, for screens the tree does not describe.

- Each frame becomes a 64 by 64 grey signature, decoded at a fraction of the
  frame's size. A frame changes the screen when its signature differs from
  the last scene's by a mean of 1.5 grey levels, or by 12 in one of the 8 by
  8 cells, so a badge counts and JPEG noise does not. A turn counts too.
- A scene is taken once the screen holds still for `--quiet` seconds, or
  after `--longest` seconds of change. Frames that arrive meanwhile, or while
  a scene is read, are coalesced: the gate looks only at the newest frame. A
  still screen sends no frames and costs nothing.
- Each scene writes its frame as a JPEG and reads it with Apple Vision,
  about 0.1 s with `--fast` on an 11-inch iPad Pro. Its provenance gives the
  frames coalesced, the seconds waited, whether it settled, the change and
  the analysis's time.
- `waitScreen` ends at the first settled scene, or at the first that shows
  `text`, or no longer shows it with `gone`, and fails at `timeout`. It
  watches the stream at the default quality and rate.
- `watch` is not a step: it prints scenes until `--seconds` or `--scenes`,
  then a line of `totals`. A watch that fails gives its totals in the error.
  MCP `watch` returns the scenes compacted.
- The totals tell a still screen from an unchanged one: frames `received`,
  frames `superseded` by a newer one before the gate looked, frames
  `unchanged` from the last scene, `scenes` and `seconds`. The runner sends
  no frame for an identical capture, so a still screen receives none.
  `waitScreen` puts them on the scene it returns and in its timeout error.

## Plans

A plan is a JSON file of steps run in one session, stopping at the first that
fails, then its `finally` steps. The report lists every step played, the
failed one with its error.
[Examples/](Examples/) holds plans that the tests check.

```json
{
  "version": 10,
  "bundleIdentifier": "com.example.app",
  "initialState": "launch",
  "launchArguments": ["-flag"],
  "launchEnvironment": {},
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

- `initialState`: `activate` keeps the running app, `launch` starts it fresh
  with the launch arguments and environment, `none` leaves it as it is.
- `waitsForIdle: false` stops XCTest waiting for the app to idle before and
  after each action, once the app has started. Use it while the app animates
  or renders, where each action would otherwise wait seconds. Each run sets
  idle waits as its `waitsForIdle` says, so a run without it waits again.
  With idle waits on, the wait for the app's animations to end stops after
  3 s, where XCTest's waits up to 60 s. An app, or SpringBoard, whose
  animations never end then costs 3 s an action.
- `reportsChanges: true` makes each step that acts on the app report its
  `changes`. A step's own `reportsChanges` overrides it.
- `failureContext` (`none`) says what a failed step adds as its `context`:
  `tree`, `screenshot` or `none`. See [Reports](#reports). A step's own
  `failureContext` overrides it.
- `finally` lists steps played after the commands, whether they succeed or
  fail, such as a `clearLocation`, an `appearance` or an `orientation` that
  undoes a change the device keeps. Each finally step plays, even after one
  fails, and also when a step cannot run at all, such as when the
  connection to the runner breaks. The report lists their results in
  `finally`, and the run succeeds only when they do.
- Ctrl-C (SIGINT) or SIGTERM during a run of the CLI or the MCP server
  stops it at the next step: the step that plays finishes, the finally
  steps play, a session the run started stops, and the process ends with
  the signal. A second signal ends the process at once. A process killed
  another way plays no finally steps.
- `"optional": true` on a step reports its failure as `skipped`, with its
  error, and the plan goes on: for a sheet or a prompt that shows only
  sometimes. A step whose app exited still fails.
- `"retry": {"times": 2, "delay": 0.5}` plays a failed step up to `times`
  more, `delay` seconds (0.5) after each failure. It plays again only when
  its action did not run and its app did not exit, and its result lists
  the earlier errors in `attempts`. `wait`, `waitGone`, `exists`, `assert`,
  `tap`, `doubleTap`, `press`, `waitStable`, `find`, `compare` and
  `waitScreen` take a retry. Other actions do not: a partial `type`,
  `gesture` or `drag` changes the screen, and a repeat would type or move
  twice.
- `"screenshot": "shot.png"` on a `tapAt`, `drag` or `gesture` names the
  screenshot its coordinates came from. See
  [Coordinates from a screenshot](#coordinates-from-a-screenshot).
- A plan has no conditions or loops. A flow that needs them is a script
  that calls `steps` or `run`.
- A step's `id` names its result and files. A step without one gets its
  position and action, for example `3-tap`, and a finally step
  `finally-1-clearLocation`. Two steps with one id, or a step
  with the id of a step the plan starts with (`launch`, `activate`, `target`,
  `idle-waits`),
  fail the plan before it runs.
- A key that the plan, the step's action or the selector does not take fails
  the plan before it runs, so a misspelled key does not fall back to a
  default.

| Action | Fields | Does |
| --- | --- | --- |
| `wait`, `waitGone` | `selector`, `timeout` (5) | Wait for an element to exist, or to stop existing |
| `exists` | `selector` | Report the element now |
| `assert` | `selector`, `timeout` (0), and expectations: `exists`, `value`, `label`, `valueContains`, `labelContains`, `enabled`, `selected`, `hittable`, or `count` | Fail unless the element meets each expectation, or the selector matches `count` elements, within `timeout`. See [Assertions](#assertions) |
| `tap`, `doubleTap` | `selector`, `timeout` | Tap the element once it exists, or text or an image on the screen |
| `press` | `selector`, `timeout`, `seconds` (1) | Long-press it |
| `type` | `text`, optional `selector` and `timeout` | Tap the element and type, or type into the focused element |
| `key` | `key` | Press return, delete, tab or space on the focused element's keyboard |
| `swipe` | `direction`, optional `selector` | Swipe up, down, left or right |
| `scrollTo` | `selector`, `direction` (up), `maxSwipes` (10) | Swipe the selector's `within` element, or the app, until the element shows. See [Scrolling to an element](#scrolling-to-an-element) |
| `tapAt` | `x`, `y`, `space` | Tap a coordinate |
| `elementAt` | `x`, `y`, `space` | The elements at a coordinate, outermost first |
| `drag` | `x`, `y`, `endX`, `endY`, `space`, `pressSeconds` (0.05), `velocity` (fast), `holdSeconds` (0) | One-finger drag. `velocity` is slow, default, fast or points per second |
| `gesture` | `touches`, `space` | Timed finger paths. See [Timed gestures](#timed-gestures) |
| `pause` | `seconds` | Sleep in the runner |
| `waitStable` | `quiet` (0.3), `timeout` (5) | Wait until the tree holds still for `quiet` seconds and shows no activity indicator; fail at `timeout` |
| `orientation` | `orientation` | Rotate to portrait, portraitUpsideDown, landscapeLeft, landscapeRight, faceUp or faceDown |
| `location` | `latitude`, `longitude` | Simulate the location, from the Mac |
| `locationRoute` | `waypoints` (`[{latitude, longitude}]`), `speed` (m/s), `interval` (s, 1) or `distance` (m) | Simulate movement along a route, from the Mac |
| `clearLocation` | — | Return to the real location |
| `install` | `path` | Install a .app or .ipa from the Mac |
| `uninstall` | `bundleIdentifier` | Remove an app and its data |
| `resetApp` | `bundleIdentifier`, optional `path` | Uninstall the app and install it again from `path`, or on a simulator from its installed bundle |
| `screenshot`, `describe` | — | Save the screen as PNG, or XCUITest's debug description |
| `tree` | `maxDepth` | The accessibility tree |
| `audit` | — | Apple's accessibility audit. Each issue fails the step |
| `launch`, `activate`, `target`, `terminate` | `bundleIdentifier` (and `arguments`, `environment` for launch) | Switch or restart the app later steps act on |
| `idleWaits` | `enabled` | Turn XCTest's idle waits off or back on |
| `button` | `button` | Press home, volumeUp, volumeDown, action or camera. A device without the button fails the step |
| `show` | `surface` | Show appSwitcher, notificationCenter, controlCenter or spotlight. See [System navigation](#system-navigation) |
| `openURL` | `url` | Open a URL as the system does: a web page in Safari, a deep link in its app |
| `siri` | `text` | Ask Siri, as if the text were spoken |
| `appearance` | `appearance` | Switch the system to light or dark |
| `alert` | `button`, `timeout` (5) | Tap the button with this exact label on the front alert, SpringBoard's or the app's. See [Alerts and permissions](#alerts-and-permissions) |
| `permission` | `service`, `access`, `bundleIdentifier` | Grant, revoke or reset an app's access to a service, on a simulator |
| `push` | `bundleIdentifier`, `payload` or `path` | Deliver a push notification, on a simulator. See [Simulator controls](#simulator-controls) |
| `statusBar` | `time`, `batteryLevel`, `batteryState`, `wifiBars`, `cellularBars`, `operatorName`, or `clear` | Override what a simulator's status bar shows, or clear the overrides |
| `clipboard` | optional `text` | Set a simulator's clipboard, or without `text` read it |
| `biometric` | `event` | Enroll a simulator in Face ID or Touch ID, or answer its prompt |
| `see` | `overlay`, and the reading fields | Read the screen with Apple Vision, on the Mac |
| `find` | `text` or `reference` or both, `region`, `space`, `limit` (10), `minimumScore` (0.45, for text), `minimumTemplateScore` (0.8), `scaleMin` (0.75), `scaleMax` (1.5), `overlay`, and the reading fields | Find text or an image on the screen. Fails when nothing matches |
| `compare` | `reference`, `region`, `space`, `minimumScore` (0.8), `overlay` | Score a region against an image. Fails below `minimumScore` |
| `waitScreen` | `text`, `gone`, `minimumScore` (0.8), `quiet` (0.3), `longest` (2), `timeout` (10), and the reading fields | Wait on the screen's pixels. Fails at `timeout` |
| `runPlan` | `path`, `variables` | Play another plan's steps in place. See [Plans that run plans](#plans-that-run-plans) |

The reading fields say how Apple Vision reads the screen: `fast` (false),
`languages`, `minimumTextHeight` (0.006 of the height), `controls` (true),
`icons`, `objects` and `barcodes` (false). A relative `reference` path, and
the `path` of `install`, `resetApp` and `push`, resolve against the plan
file's directory.

A selector is `{"ref"}`, or the fields below, each optional, with at least
a type other than `any` or one of the text fields, or a screen selector: see
[Screen selectors](#screen-selectors). `type` is an XCUIElement type name such as
`button`, `staticText` or `textField`. Prefer a ref from a fresh tree, then an
identifier, then a label. `space` is `points` (the default), `normalized` (0
to 1 across the app) or `pixels` (of a full-screen screenshot, upright). Points
and normalized coordinates follow the app's interface orientation.

| Field | Matches |
| --- | --- |
| `type` | The element type |
| `identifier`, `label`, `value` | The exact identifier, label or value. `identifier` matches only the identifier, not the label or value as XCUITest's `matching(identifier:)` does |
| `identifierPrefix` | The start of the identifier |
| `labelContains`, `valueContains` | Text the label or value holds, ignoring case |
| `labelMatches`, `valueMatches` | A regular expression the whole label or value matches |
| `within` | A selector for an ancestor: the element is one of its descendants |
| `index` | The match at index, from 0, in tree order |

```json
{"type": "button", "label": "Delete", "within": {"type": "cell", "labelContains": "Draft"}}
{"type": "staticText", "labelMatches": "[0-9]+ items"}
```

- Every field given must match. The runner's XCUITest query and the
  snapshot that `tap`, `doubleTap`, `press`, `type` and `assert` read
  evaluate one `NSPredicate`, so both find the same elements.
- `within` takes no `ref`, `text` or `image`, and may have its own
  `within`. Its first match, or the one at its `index`, is the ancestor.
- A regular expression that does not compile fails the plan before it
  runs.
- The shortcuts take `--id`, `--id-prefix`, `--label`, `--label-contains`,
  `--label-matches`, `--value`, `--value-contains`, `--value-matches`, and
  `--within-type`, `--within-id` and `--within-label` for `within`.

### Scrolling to an element

`scrollTo` swipes until a snapshot shows the selector's element, for a row
below the fold or a lazy list that creates rows as they near the screen:

```json
{"action": "scrollTo", "selector": {"type": "button", "label": "Privacy & Security", "within": {"type": "collectionView"}}, "direction": "up"}
```

- It swipes the selector's `within` element, or the app, in `direction`:
  `up` shows what is below.
- An element shows when its frame's centre lies inside the app and the
  `within` element. One the tree holds outside them does not count.
- It fails after `maxSwipes`, or at a swipe after which the tree did not
  change, the end of the content, with the swipe count.
- Its output is the element, with its ref. It takes no screen selector and
  no `retry`: a repeat would swipe again.

### Coordinates from a screenshot

A coordinate read from a screenshot goes stale when the screen moves: a
scroll, a sheet or a turn puts something else under the finger, and the tap
succeeds on it. A `tapAt`, `drag` or `gesture` step with a `screenshot`
checks first:

```json
{"action": "tapAt", "x": 1180, "y": 840, "space": "pixels", "screenshot": "/path/to/03-find.png"}
```

- The step captures the screen, and compares a square around each point
  where a finger presses with the same square of the screenshot: a tap's
  point, a drag's start and each finger's first sample. The square's side
  is 8% of the screen's short edge.
- It fails without touching when a square's mean grey difference is 10 or
  more, of 255, or when the screen's shape differs from the screenshot's:
  the device turned, or the screenshot is cropped. The error names the
  point and the screen now, written as `NN-<step id>-now.png`.
- The screenshot is a full one or scaled, such as the JPEG of MCP
  `screenshot`. Pixels are those of a full screenshot. Points and
  normalized coordinates count from the screen's top-left, as they do in an
  app that fills the screen.
- On an iPad Pro, iPadOS 27.2.1, the check took about 0.25 s. A JPEG of a
  still screen differed from its PNG by 5 or less, and text in a list
  scrolled by 28 points by 14.5 or more. A blank area that moved, such as
  the empty part of a scrolled row, can look the same and pass.
- With a secret, the screen now is covered as a screenshot is before the
  comparison. An exported plan leaves the screenshot out: a replay has no
  screenshot of its own. A relative path resolves against the plan file's
  directory, and `--screenshot` on `tap-at` and `drag` against the current
  one.

### Screen selectors

On a screen the tree does not describe, such as a game, a map or a canvas, a
selector names text or an image on the screen instead:

```json
{"action": "tap", "selector": {"text": "Continue"}}
{"action": "wait", "selector": {"image": "icons/play.png", "region": {"x": 0, "y": 600, "width": 400, "height": 200}}, "timeout": 10}
```

- `text` matches as `find --text` does, and `image` is a reference image, as
  `find --reference` takes it, relative to the plan file. A selector has one
  of them, and no `ref`, `type`, `identifier`, `label` or `value`.
- `minimumScore` (0.8) is the lowest text or template score that counts.
  `region` in `space` limits the search. `index` picks among the matches,
  best first.
- `tap` acts at the centre of the match, in the screenshot's pixels.
  `doubleTap` and `press` play a one-finger gesture there, in points.
- `wait` and `waitGone` find the target on new screenshots, about half a
  second each on a device, until it shows or is gone, and fail at
  `timeout`. `exists` reports the matches.
- These steps run on the Mac, as `find` does, and report the matches as
  their output. The journal and an exported plan keep the selector, not the
  pixels. A failed one's `context` is a screenshot.
- `type`, `swipe`, `scrollTo` and `assert` take no screen selector.
- The shortcuts `tap`, `press`, `wait` and `exists` take `--text` or
  `--image`, with `--minimum-score`, `--region x y w h`, `--region-space` and
  `--index`, under the same rules. `--image` is relative to the current
  directory.

[Examples/settings-by-text.json](Examples/settings-by-text.json) walks an
iPad's Settings by the text on the screen.

### Variables

`${NAME}` in a plan's strings is a variable. `run --var NAME=value` gives
its value, or else the environment does. `steps` takes `--var` too, and MCP
`run_plan` and `run_steps` take `variables` over the server's environment.
Shortcuts take their strings as given.

```json
{"action": "type", "selector": {"type": "secureTextField", "identifier": "login.password"}, "text": "${PASSWORD}"}
```

```sh
PASSWORD=hunter2 mobile-control run Examples/login-workflow.json --var EMAIL=person@example.com
```

- A name is letters, digits and `_`, not starting with a digit. A variable
  goes in any string: a `text`, a selector's field, a `url`, a bundle
  identifier, the launch arguments and environment. A number, a boolean or
  an option such as `orientation` takes none.
- A plan that uses a variable without a value fails before it runs.
- The journal records each step as the plan wrote it, with `${NAME}`, so
  an export of the plan's run keeps the variables. An export keeps the
  literal values that shortcuts and literal steps typed.
- A result can show a value: the changes and the tree after a `type`
  show the typed text unless the field is secure, an error names the
  filled selector, and `see` and `find` return the text they read.
  `--secret NAME`, on `run` and `steps`, or MCP `secrets` replaces the
  variable's value with `${NAME}` in every string of each result, in the
  report and the journal.
- With a secret, each screenshot a step writes, the screenshot of a failed
  step's context, the screenshot of `see`, `find` and `compare`, and each
  scene of `waitScreen` cover the elements whose identifier, label, title,
  value or placeholder holds the value: the step reads the tree after the
  capture, 0.1 to 0.2 s on a device, and fills their frames black. It reads
  the covered image, so `find` and `waitScreen` do not find the value.
  When the tree cannot be read, such as for an app not in front, the step
  fails and writes no image. A `describe` file shows the value as
  `${NAME}`. Text no element holds, such as text drawn in a game, still
  shows. `watch`, `record` and `frames` take no secrets.
- A run with a secret takes no `--video`, and fails before any step plays
  with an error that names the secret. A recording keeps every frame, up
  to 60 a second, and a tree read per frame cannot keep up, so no mask
  covers each frame. This holds when the value goes only into a secure
  field too.
- A `type` step whose text holds a secret's value types it as one event
  that XCTest does not log. From that step to the end of the session, the
  runner turns off XCTest's debug log, which shows the value of each
  element XCTest reads. So the session's `xcodebuild.log` and
  `Session.xcresult` do not record the value. The step needs the keyboard
  focus within 2 s, and fails without it.

### Plans that run plans

A `runPlan` step plays another plan file's steps in its place, in the same
session, so that a flow such as a login lives in one file:

```json
{"id": "login", "action": "runPlan", "path": "flows/login.json", "variables": {"EMAIL": "${EMAIL}"}}
```

- `path` resolves against the calling plan's directory, or the current one
  for `steps` and standard input.
- The called plan's `initialState` plays as its first step, then its
  commands. The caller's idle waits hold: the called plan's `waitsForIdle`
  does not apply. Its `reportsChanges` and `failureContext` apply to its
  steps.
- A call that leaves another app current, such as a sign-in in Safari,
  ends with a `target` of the caller's app, with the id `<call id>/return`.
  The caller's later steps act on its own app, and the other app stays in
  front. Bring the caller's app forward with an `activate` before a step
  that reads its elements. Such a step on an app in the background fails at
  once, since XCTest does not answer for it: see [Trees and refs](#trees-and-refs).
- Each called step's id gets the call's id and a slash before it, such as
  `login/submit`. Its files are named by that id, the slash a dash:
  `NN-login-submit.png`.
- The call's `variables` give the called plan's variables their values,
  which may name the caller's variables. A variable the call does not give
  takes the run's value.
- A plan that runs itself, directly or through others, fails before any
  step runs. So does a called plan with `finally` steps: give them to the
  plan that calls it. A `runPlan` step takes no `optional` or `retry`, and a
  finally step does not run a plan.
- The journal records the called steps, not the `runPlan` step, so an
  export is flat.

[Examples/login-workflow.json](Examples/login-workflow.json) runs
[Examples/flows/login.json](Examples/flows/login.json).

### Assertions

`assert` checks what the steps before it produced, so that a batch's `ok`
means something. It reads snapshots until one meets every expectation, and
fails at `timeout` with each expectation that the last one did not meet and
its actual value.

```json
{"action": "assert", "selector": {"type": "switch", "identifier": "wifi"}, "value": "1", "enabled": true}
{"action": "assert", "selector": {"type": "cell"}, "count": 3}
{"action": "assert", "selector": {"identifier": "error"}, "exists": false, "timeout": 2}
```

- An expectation of an attribute needs the element to exist. `exists: false`
  takes no other expectation.
- `count` counts the elements the selector matches, in the whole tree, and
  takes no other expectation, ref or index.
- `value`, `label`, `enabled` and `selected` are read from the snapshot.
  `valueContains` and `labelContains` hold when the value or label holds
  the text, ignoring case, as the selector fields of the same names match.
  `hittable` finds the element again through XCUITest's query, by its type
  and identifier or label.
- `exists` the action stays a report, which never fails.

## System navigation

`button`, `show`, `openURL`, `siri` and `appearance` act on the system,
whichever app is in front. They run after the app exited, and report no
changes.

- `show` plays the surface's gesture on the upright screen, so it reaches
  the same edge in every orientation: Notification Center down from the
  top-left corner, Control Center down from the top-right corner, the App
  Switcher up from the bottom edge with a rest before the lift, and
  Spotlight down from the middle of the home screen, after Home.
- SpringBoard holds the App Switcher, Notification Center and Control
  Center: read and tap them with `tree com.apple.springboard
  --current-state`. Spotlight is `com.apple.Spotlight`.
- XCTest decides which buttons a device has. The Simulator has no volume or
  camera buttons. XCTest reports an action button on an iPad Pro 11-inch
  (4th generation), whose press takes about 6 s.
- The App Switcher gesture is for devices without a Home button.

## Alerts and permissions

```json
{"action": "alert", "button": "Allow While Using App", "timeout": 10}
{"action": "permission", "service": "location", "access": "grant", "bundleIdentifier": "com.example.app"}
```

- `alert` looks for an alert in SpringBoard, which shows permission
  prompts, and in the app the step acts on while it is in front, every
  0.2 s until `timeout`. It taps the button whose label equals `button`,
  and returns the alert as it was. An alert without that button fails the
  step with the buttons it has. No alert fails it too: make the step
  `optional` for a prompt that shows only sometimes.
- An alert means an element of type `alert`. Safari's page dialogs are
  not: tap their buttons with a selector.
- `permission` runs `simctl privacy` on the Mac, with or without a
  session. `access` is `grant`, `revoke` or `reset`, which prompts again
  at the next use. `service` is `all`, `calendar`, `contacts-limited`,
  `contacts`, `location`, `location-always`, `photos-add`, `photos`,
  `media-library`, `microphone`, `motion`, `reminders` or `siri`.
  `grant` and `revoke` need a `bundleIdentifier`. simctl terminates a
  running app for some changes. On a device the step fails: answer the
  app's prompt with `alert`.

## Simulator controls

`push`, `statusBar`, `clipboard` and `biometric` run simctl on the Mac,
with or without a session, and fail on a device.

```json
{"action": "push", "bundleIdentifier": "com.example.app", "payload": {"aps": {"alert": {"title": "Hi", "body": "There"}}}}
{"action": "statusBar", "time": "9:41", "batteryLevel": 100, "batteryState": "charged", "wifiBars": 3, "cellularBars": 4}
{"action": "clipboard", "text": "${CODE}"}
{"action": "biometric", "event": "match"}
```

- `push` delivers `payload`, an object with an `aps` key, or the JSON file
  at `path`, through `simctl push`. An app that the simulator has not
  authorized for notifications fails the step.
- `statusBar` sets the fields given through `simctl status_bar override`,
  for screenshots: `time` (such as 9:41, or an ISO date that sets the date
  too), `batteryLevel` (0 to 100), `batteryState` (`charging`, `charged` or
  `discharging`), `wifiBars` (0 to 3), `cellularBars` (0 to 4) and
  `operatorName`. `clear: true` removes the overrides: put it in `finally`.
- `clipboard` with `text` sets the clipboard through `simctl pbcopy`.
  Without it, the step's output is the clipboard's text,
  `{"kind": "text", "text": ...}`.
- `biometric` posts the notifications of the Simulator's Face ID or Touch
  ID menu. `enroll` and `unenroll` set whether the simulator has a face or
  a finger enrolled, as an app's `canEvaluatePolicy` reads it. `match` and
  `fail` answer the prompt in front: put the step after the one that makes
  the app ask. A failed match leaves the prompt up for another try. While
  the prompt shows, a step that reads the app's elements fails: read the
  prompt with `waitScreen` or `find`.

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
   Pro (M2), more on the first gesture in each interface orientation, which
   maps the app's coordinates to the screen's.

## MCP server

`mobile-control mcp` serves the tools over the Model Context Protocol on
standard input and output: `list_devices`, `list_apps`, `start_session`,
`stop_session`, `run_steps`, `run_plan`, `screenshot`, `tree`, `element_at`,
`see`, `find`, `compare`, `wait_for_screen`, `watch`, `location`,
`start_recording`, `stop_recording`, `clip_video` and `journal`.
A tool that drives a device uses the device's session, and starts one when
the device has none. The server stops the sessions it started when its
input closes, and leaves running the ones it found. `stop_session` stops the device's
session whoever started it.

Each tool's arguments decode into one type: a step's command, an inline plan
for `run_steps`, or a request for the others. A key the tool does not take
fails the call. An argument left out takes the default of the command, the
plan or the CLI.

The output is shaped for a model:

- Results are compact JSON. A report leaves out the prologue steps that
  succeeded, the `activate` or `launch` and the `idle-waits` before the
  steps, and gives each step's `seconds` to the millisecond. The journal
  keeps them. A prologue step with `appExited` stays.
- `tree` returns the compact text with refs, with `interactive`, `root`
  and `maxElements` filters. `format: "json"` returns every attribute.
- `run_steps` reports each action's `changes` unless `reportsChanges` is
  false, and returns trees as compact text unless `treeFormat` is `json`. A
  failed step's `context` is the tree unless `failureContext` says
  otherwise. A context screenshot comes back as a JPEG. `variables` fill
  the steps' `${NAME}`.
- `run_plan` runs a plan file as CLI `run` does, with `variables` for its
  `${NAME}`, and returns `succeeded`, the count of steps played with the
  finally steps, the first `failed` step with its error and context, and the
  last command's `changes`. The full report goes to `report.json` in the
  run's directory, and `report` gives its path. `verbose` returns every
  result, as `run_steps` does.
- `see`, `find`, `compare` and `wait_for_screen` run the steps of
  [Vision](#vision), with the same fields and defaults. With `overlay`, the
  first three add the screenshot with their boxes, as a JPEG.
- What `see`, `find` and `wait_for_screen` read, and the screen steps and
  screen selectors of `run_steps`, comes back as
  `{"kind": "compactReading", "text": ...}`: the screenshot's path and size,
  then one line per element, `id kind "label" @x,y,widthxheight` in pixels,
  with its confidence below 1. A `find` line starts with the match's rank,
  score and centre, where `tapAt` in pixels taps it. The journal keeps the
  full output.
- `watch` follows the screen as CLI `watch` does, for `seconds` (up to 60) or
  `scenes` (up to 20), both required. Each scene comes back as its `time`,
  its `text` and `controls` as `label @x,y,widthxheight` in pixels, and its
  frame's file, then the totals. `images` adds up to 4 frames spread over
  the scenes, as JPEGs. It takes the reading fields of `see`: `fast` reads
  each scene sooner, and `controls: false` leaves the `controls` list out.
- `journal` takes the CLI's options as `since`, `exportPlan`, `run`,
  `lastRun`, `marked` and `keepReads`. `mark: {"start": name}` or
  `{"stop": name}` starts or stops a mark.
- Screenshots come back as JPEG, scaled to 1024 px on the long edge
  (`maxSize`), and `screenshot` crops to a `ref` or a `region` in points. The
  full PNG stays in the session directory.

```json
{"mcpServers": {"mobile-control": {"command": "/Users/you/.local/bin/mobile-control", "args": ["mcp"]}}}
```

## Private XCTest APIs

Ten things use undocumented parts of XCTest's frameworks, found by
name at run time in `EventSynthesis.m`. An Xcode that changes them fails the
step with an error naming what is missing.

- `gesture`, and a tap at a point: `XCPointerEventPath` and
  `XCSynthesizedEventRecord`.
- A tap at a point waits for the app to idle as XCTest's own tap does:
  `XCUIApplication`'s `currentProcess` and its
  `waitForQuiescenceIncludingAnimationsIdle:isPreEvent:`.
- `type` with a secret: `XCPointerEventPath`'s `initForTextInput` and
  `typeText:atOffset:typingSpeed:shouldRedact:`, in an
  `XCSynthesizedEventRecord`.
- `type` with a secret: XCTest's debug log, which the result bundle keeps,
  turned off for the rest of the session with `XCSetDebugLogger` and
  `XCTASSetDebugLogger`.
- Snapshots of the app's elements: `XCUIDevice`'s `accessibilityInterface`
  and its `requestSnapshotForElement:attributes:parameters:error:` with
  `XCElementSnapshot`'s `axAttributesForElementSnapshotKeyPaths:isMacOS:`,
  which ask only for the attributes the tree reads. The frames go into the
  app's interface orientation through `XCElementSnapshot`'s
  `hostingAndOrientationTransformedRect:error:` and
  `userOrientationTransformedEventSynthesisRect:error:`, probed once per
  `windowContextID` and `displayID`, with the app's `currentProcess` as the
  `dataSource` and the app as the `application`. An Xcode without them takes
  XCTest's snapshot instead, 30 to 80 % slower, in which SpringBoard's frames
  stay in the portrait layout in landscape.
- Idle waits: `XCUIApplicationProcess`'s two
  `waitForQuiescenceIncludingAnimationsIdle:` methods, replaced when the
  session starts. The replacements wait for the event loop through XCTest's
  own wait, then for animations through `_supportsAnimationsIdleNotifications`
  and `_notifyWhenAnimationsAreIdle:`, for at most 3 s while the process is
  `foreground`. `idleWaits` and `waitsForIdle` false make them return at
  once. An Xcode without them fails the session start.
- `XCUIApplication`'s `interfaceOrientation`, for the gesture's event and
  the touch mapping.
- `XCUIApplication`'s `processID`, to tell that the app exited.
- `XCUIDevice`'s `accessibilityInterface` and its `activeApplications`, to
  tell that the app is in front before a step reads its elements.
- Screen capture: `XCTRunnerDaemonSession`'s `requestScreenshotWithRequest:withReply:`
  with an `XCTScreenshotRequest` and an `XCTImageEncoding`, its
  `getInterfaceOrientationWithReply:`, and `XCUIScreen`'s `displayID`.

## Layout

| Path | Holds |
| --- | --- |
| `Sources/MobileControlKit` | The plan, command, result and wire types the CLI and the runner share, the vision results, element refs and the compact tree |
| `Sources/MobileControlCore` | Devices, runner builds, sessions, step runs and the screen steps, frame streams, watched screens, recordings, the journal, crash reports and app logs, for the CLI and the MCP server |
| `Sources/MobileControlCLI` | The commands and the MCP server |
| `Sources/MobileVision` | Upright screen images, screenshot OCR, element candidates and barcodes with Apple Vision, template matching and region comparison with Accelerate, and overlays, in Kit's `Frame` and `Point` |
| `iOS/MobileControlRunner` | The XCUITest runner: the command server, the screen capture and frame streams, and what each command does |
| `iOS/MobileControlHost` | The host app that carries the signed runner |
| `project.yml` | The XcodeGen spec of `MobileControl.xcodeproj`, which is committed |
| `skills/mobile-control` | The agent skill that teaches the CLI and the MCP tools |

## Development

```sh
bin/check     # swift-format, swift test, the project against project.yml, unsigned runner builds for devices and the Simulator
```

After editing `project.yml`, run `xcodegen generate` and commit the project.
Device behaviour has no automated test: check a change to the runner with a
plan on a device.
