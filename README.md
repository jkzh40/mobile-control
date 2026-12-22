# mobile-control

Drive an installed iPhone or iPad app, on a device or a simulator, from the
Mac. The app needs no source and no re-signing. A signed XCUITest runner does
the work on the device. The `mobile-control` CLI, or its MCP server, sends it
commands.

It taps, types, swipes and plays timed multi-finger gestures. It rotates the
device and simulates location. It reads the accessibility tree, screenshots,
screen OCR, crash reports and app logs, and it streams and records the screen.

## Compared with other tools

- **Devices and simulators alike.** Maestro, XcodeBuildMCP, ios-simulator-mcp
  and AXe drive only simulators. mobile-control runs the same commands on both.
- **Vision on the Mac.** OCR, image search, region comparison and scene
  watching are built in. mobile-mcp has none, and Appium needs a plugin.
- **Timed multi-finger gestures**, such as a pinch. mobile-mcp's tools have
  none.
- **Replayable plans.** The session journal exports a plan that `run` plays
  back, with variables, secrets and JUnit reports. `crawl` maps an app's
  screens and writes a plan per screen. A plan's `devices` drives two
  devices in one run, its steps in order across them. `run --matrix`
  sweeps a plan over locales, pseudolanguages, appearances, orientations
  and text sizes, and `assertLayout` finds truncated text and overlapping
  controls. `run
  --repeat` measures a plan's flakiness, its timing spread and, on a
  simulator, the app's memory growth.
- **Taps that check the screen.** A tap at coordinates from a stale
  screenshot fails. So does a tap on an element that another element
  covers, the keyboard included, or that is disabled.
- **One Swift binary** with no Node, Appium, go-ios or telemetry.

Median of 10 runs in Settings on an 11-inch iPad Pro (M2), iPadOS 27.2.1,
Xcode 27.2. A step returns once the app is idle.

| Operation | mobile-control | Published figure elsewhere |
| --- | --- | --- |
| Accessibility tree | 0.19 s | mobilecli `dump ui`: 0.96–1.16 s [^dump] |
| Tap an element | 0.46 s | WebDriverAgent `/wda/tap`: 0.92 s [^tap] |
| Lossless screenshot | 0.13 s | `XCUIScreen`: twice as long |
| Screen stream | 53–60 fps at JPEG quality 0.6 | WebDriverAgent MJPEG: 10 fps at quality 0.25 by default [^mjpeg] |
| Press that leaves an icon menu open | 5.0 s | `XCUIElement.press`: 62 s |

An iPhone 17 Pro streams 100 fps with `--fps 120`. The other tools' figures
come from other devices, so the comparison is indicative, not head to head.

[^dump]: iPhone, iOS 26.5. [mobilecli#432](https://github.com/mobile-next/mobilecli/pull/432)
[^tap]: iPhone 15 Plus, iOS 27.2, default settings. [appium-ios#87](https://github.com/appium/appium-ios/pull/87)
[^mjpeg]: [Appium XCUITest driver: MJPEG stream](https://appium.github.io/appium-xcuitest-driver/latest/guides/mjpeg/)

## Requirements

- macOS 14 or later with Xcode 26 or 27 (checked with 27.2).
- XcodeGen for development: `brew install xcodegen`.
- For a device: paired with Xcode, unlocked, with Developer Mode on and
  Settings → Developer → Enable UI Automation on. An Apple Development team
  signs the runner.

## Install

```sh
git clone https://github.com/jkzh40/mobile-control.git ~/Developer/tools/mobile-control
~/Developer/tools/mobile-control/bin/install    # links the CLI into ~/.local/bin and the skill into ~/.agents/skills
mobile-control configure --device "Jack's iPad" --team ABCDE12345
```

The link points at `bin/mobile-control`, which rebuilds the CLI when its
sources change. When `~/.agents/skills` exists, `bin/install` also links the
agent skill there. The configuration lives in
`$XDG_CONFIG_HOME/mobile-control/config.json` (`~/.config` by default).
`--device` and `--team` override it per command.

A session start builds the runner when no build matches its inputs: the
runner's sources, `MobileControlKit`, the project, the selected Xcode and the
team. One build serves every simulator. A device build serves the devices it
was built for. A new device triggers a build, which registers the device with
the team. `--rebuild` forces a build, and `mobile-control build` builds now.

## Quick start

```sh
mobile-control devices --available-only
mobile-control apps settings
mobile-control session start                             # about 4 s with a reused build
mobile-control tree com.apple.Preferences --interactive  # about 0.3 s in a session
mobile-control tap com.apple.Preferences --ref e12       # a ref from the last tree
mobile-control run Examples/inspect-settings.json
mobile-control session stop
```

A command without a session starts one that the commands after it reuse. It
ends after 60 s without a request. See [Sessions](docs/sessions.md).

## Commands

Each command prints a JSON report and exits 1 when a step fails. The JSON is
indented on a terminal and compact otherwise.

### Devices, sessions and apps

```sh
mobile-control devices [query] [--available-only] [--json]
mobile-control activate-device [--device <name or UDID>]  # boot a simulator, or check a device is unlocked
mobile-control apps [query] [--device <name or UDID>] [--json]
mobile-control session start [--device-log] [--narrate] [--idle-timeout 1800] | stop | status
mobile-control build [--device <name or UDID>]            # build and sign the runner now
mobile-control install build/Example.app                  # or an .ipa
mobile-control uninstall <bundle-id>
mobile-control reset-app <bundle-id> [--path build/Example.app]
```

### Read the app

```sh
mobile-control tree <bundle-id> [--interactive] [--root e12] [--max-elements 50] [--actions] [--json]
mobile-control tree <bundle-id> --template > screen.template  # a starting template for assertTree
mobile-control element-at <bundle-id> 64 108 --space pixels  # what is at a point
mobile-control exists <bundle-id> --type searchField
mobile-control describe <bundle-id>
mobile-control audit <bundle-id>
mobile-control screenshot <bundle-id> [--ref e12 | --region x y w h] [--max-size 1024] [--jpeg]
```

### Act on the app

```sh
mobile-control tap <bundle-id> --ref e12                                                   # an element of the last tree
mobile-control tap <bundle-id> --type button --id login.submit
mobile-control tap <bundle-id> --text General                                              # text or --image icon.png on the screen
mobile-control tap-at <bundle-id> 0.5 0.5 --space normalized [--from-screenshot shot.png]  # fails if the screen moved there
mobile-control type <bundle-id> "person@example.com" --type textField --id login.email
mobile-control type <bundle-id> "more text"                                                # into the focused element
mobile-control type <bundle-id> "new text" --clear --id login.email                        # empties the field first
mobile-control key <bundle-id> return                                                      # return, delete, tab or space
mobile-control hide-keyboard <bundle-id>                                                   # iPad only: see below
mobile-control accessibility-action <bundle-id> Delete --ref e12                           # an action tree --actions lists
mobile-control adjust <bundle-id> --to "25 min" --type pickerWheel --index 1               # scroll a picker wheel to a row
mobile-control adjust <bundle-id> --position 0.5 --type slider --label "Screen brightness" # slide a slider, from 0 to 1
mobile-control press <bundle-id> --label Photo --seconds 2
mobile-control swipe <bundle-id> up [--ref e12]                                            # the app, or an element
mobile-control scroll-to <bundle-id> --label Privacy [--within-type table] [--direction up] [--max-swipes 10]
mobile-control drag <bundle-id> 600 2100 600 600 --space pixels --velocity 1500
mobile-control orientation <bundle-id> landscapeLeft
```

`hide-keyboard` taps the iPad keyboard's hide key. An iPhone keyboard has
none, so the step fails there and lists the keyboard's keys. A tap elsewhere
or `key return` can act in the app. See
[Hiding the keyboard](docs/plans.md#hiding-the-keyboard).

### Wait

```sh
mobile-control wait <bundle-id> --type button --label Done [--gone]
mobile-control wait-stable <bundle-id> [--quiet 0.3] [--timeout 5]
mobile-control wait-screen [--text Continue [--gone]] [--quiet 0.3] [--timeout 10]  # by pixels
```

### Screen and vision

```sh
mobile-control see <bundle-id> [--icons] [--objects] [--barcodes] [--overlay see.png]
mobile-control find <bundle-id> --text Continue                   # or --reference icon.png [--region x y w h] [--overlay find.png]
mobile-control compare <bundle-id> --reference slot.png --region 20 30 64 64 [--minimum-score 0.8]
mobile-control watch [--seconds 30] [--scenes N] [--no-analysis]  # a JSON line per scene
mobile-control frames [--seconds 5] [--count N] [--quality 0.6] [--fps 60] [--output DIR]
```

### System

```sh
mobile-control home                                   # over whichever app is in front
mobile-control button volumeUp                        # home, volumeUp, volumeDown, action or camera
mobile-control show controlCenter                     # appSwitcher, notificationCenter, controlCenter, spotlight
mobile-control open-url https://example.com           # or an app's deep link: reports the apps in front
mobile-control siri "What time is it"
mobile-control appearance dark
mobile-control alert <bundle-id> Allow [--timeout 5]  # a button on the front alert
mobile-control location set --latitude 30.19 --longitude -97.67
mobile-control location route --waypoint 30.19,-97.66 --waypoint 30.30,-97.70 --speed 20 [--interval 1]
mobile-control location clear
```

### Simulator only

```sh
mobile-control permission grant location <bundle-id>                  # grant, revoke or reset
mobile-control push <bundle-id> --payload '{"aps": {"alert": "Hi"}}'  # or --file push.json
mobile-control status-bar --time 9:41 --battery-level 100 | --clear
mobile-control clipboard "text" | clipboard                           # set or read
mobile-control biometric match                                        # enroll, unenroll, match or fail
mobile-control keychain reset
mobile-control add-media beach.jpg ada.vcf                            # photos, videos and contacts
mobile-control content-size accessibility-large                       # large is the default
mobile-control increase-contrast true                                 # or false
mobile-control network record true                                    # CFNetwork's HAR recording, or false
mobile-control network har <bundle-id>                                # the requests of an app launched with standIns ["network"]
mobile-control clock --zone Europe/Stockholm --now 2027-03-28T01:59:50 # the clock of apps launched with standIns ["clock"]
mobile-control device-state --low-power-mode true --thermal-state serious # or --battery-level 12, --memory-warning, --reset
```

### Recordings and the journal

```sh
mobile-control record start [--quality 0.6] [--fps 60] [--narrate] | stop  # the screen, on demand
mobile-control clip recording.mp4 12.5 20                                  # seconds 12.5 to 20 of a recording
mobile-control journal [--since N] [--follow]                              # the session in short, or new entries
mobile-control journal --export-plan plan.json [--mark login | --run ID | --last-run] [--keep-reads]
mobile-control journal mark start login | mark stop login                  # name a range of the journal
mobile-control journal note "the list jumped here"                         # why this moment matters
mobile-control report [--seq N | --run ID | --last-run] [--seconds 10]       # a bug bundle of a failure
```

`session start --narrate` and `record start --narrate` record the Mac's
microphone. When they stop, each spoken sentence becomes a note in the
journal at its time, and "mark start login" a mark. See
[Narration](docs/sessions.md#narration).

`report` writes a failure's repro plan, clip, screen, crash report, log
errors and `report.md` into one directory. See
[Bug reports](docs/sessions.md#bug-reports).

### Plans

```sh
mobile-control run plan.json [more.json …] [--var EMAIL=a@b.c] [--junit report.xml]  # - reads standard input
mobile-control run plan.json --update-baselines  # rewrite the assertScreen baselines that differ
mobile-control run plan.json --measure           # time the screen's response to each tap
mobile-control run plan.json --matrix matrix.json  # once per locale, pseudolanguage, appearance, orientation and text size
mobile-control run plan.json --repeat 10           # each step's failure rate and the spread of its timing
mobile-control run plan.json --repeat 10 --no-fresh-launch --memory  # a simulator app's footprint after each repeat, then leaks
mobile-control run plan.json --screenshot-each --output runs/base  # the screen and the tree after each step
mobile-control run plan.json --trace "Time Profiler"  # an Instruments trace of the app, with each step's span
mobile-control run two-devices.json             # a plan whose devices map names each step's device
mobile-control diff runs/base runs/change [--mask '{"region": {...}}']  # the steps whose screen changed, and diff.md
git bisect run ~/Developer/tools/mobile-control/bin/bisect-plan --project App.xcodeproj --scheme App plan.json  # build, install and play at each commit
mobile-control steps <bundle-id> '[{"action": "doubleTap", "selector": {"ref": "e12"}}]' [--var NAME=value]
```

`diff` compares two runs of a plan step by step: each step's tree and
screenshot. It writes both screenshots and the diff image of each changed
step, and `diff.md` for a pull request. See
[Diffing runs](docs/plans.md#diffing-runs).

`bin/bisect-plan` runs in an app's repository under `git bisect run`. It
skips a commit that does not build. See [Bisecting](docs/plans.md#bisecting).

### Crawls

```sh
mobile-control crawl <bundle-id> [--deny "Wi-Fi|Bluetooth"] [--max-depth 3] [--max-screens 30] [--seconds 600] [--var NAME=value] [--output crawl] [--check-plans]
```

`crawl` walks the app's screens breadth first and taps what each shows. It
writes `crawl/graph.json` with the screens, the edges and each screen's
audit issues, log errors and crashes, a screenshot per screen, and a plan per
screen that reaches it. See [Crawls](docs/crawl.md).

### Deep links

```sh
mobile-control deep-links --from-app build/App.app > links.txt  # its schemes and associated domains
mobile-control deep-links <bundle-id> --urls links.txt [--output deep-links]
```

`deep-links` opens each URL of the file in turn, from a terminated app. It
reports the apps that came forward, a crash, the screen's titles, the audit's
issues and the log errors, with a screenshot per link. A universal link that
opens Safari is a finding, not a failure. See [Deep links](docs/deep-links.md).

`steps` runs a JSON array of [plan steps](docs/plans.md), with the shortcuts'
options. It is the CLI counterpart of MCP `run_steps`. It covers the actions
without a shortcut: `assert`, `assertLayout`, `assertScreen`, `assertTree`, `doubleTap`, `gesture`, `pause`,
`launch`, `activate`, `target`, `terminate`, `forceClose`, `idleWaits` and `runPlan`.

`terminate` and `forceClose` both end the step's app:

- `terminate` ends its process at once, through XCTest. The app gets no
  lifecycle events: no `sceneDidEnterBackground` and no
  `applicationWillTerminate`.
- `forceClose` closes it as a person does. It opens the app switcher, swipes
  the app's cards up and goes Home. An app in front at the step resigns
  active, enters the background and gets `applicationWillTerminate`. A
  suspended app ends with no more callbacks. Use it for a bug that
  depends on what the app saves when it leaves the front. See
  [Force-closing an app](docs/system.md#force-closing-an-app).

```sh
mobile-control steps com.example.app '[{"action": "forceClose"}, {"action": "launch", "bundleIdentifier": "com.example.app"}]'
```

### Shortcut options

The commands that act on an app, such as `tap`, `tree` and `screenshot`, are
shortcuts: each plays one or a few plan steps. Options shared by the
shortcuts:

- Before its action, a shortcut brings the app forward and launches it when
  it is not running. `--fresh-launch` terminates and relaunches it.
  `--current-state` leaves it as it is. `--console` relaunches it with its
  standard output and standard error going to `logs/<bundle-id>.console` in
  the session directory. See [App consoles](docs/sessions.md#app-consoles).
- `--no-changes` turns off the report of what the action changed in the tree.
- `--screenshot` adds a screenshot after the last step. `--video` records the
  run from frames of `--video-quality`. See
  [Recordings](docs/sessions.md#recordings).
- `--output DIR` sets the directory for the run's files. The default is a new
  directory in the session's. Each step's file is `NN-<step id>.<extension>`.
  NN is the step's position after the steps that start the app, as in a
  default step id.

## MCP server

`mobile-control mcp` serves the same features over the Model Context Protocol
on standard input and output:

```json
{"mcpServers": {"mobile-control": {"command": "/Users/you/.local/bin/mobile-control", "args": ["mcp"]}}}
```

See [MCP server](docs/mcp.md) for the tools, their sessions and their output.

## Documentation

| Page | Covers |
| --- | --- |
| [Sessions](docs/sessions.md) | Session lifetime, device choice, the journal, app logs, screen capture, recordings |
| [Trees and reports](docs/reports.md) | Tree lines and refs, tree templates, step results, changes, failure context, crashes |
| [Plans](docs/plans.md) | The plan format, actions, selectors, variables and secrets, nested plans, assertions, tree templates, screen baselines and diffs of two runs |
| [Crawls](docs/crawl.md) | `crawl`: the walk, targets and deny patterns, screen fingerprints, the graph and its plans |
| [Deep links](docs/deep-links.md) | `deep-links`: the links file, what each link runs, the report |
| [Vision](docs/vision.md) | `see`, `find`, `compare`, watching the screen, screen selectors |
| [System and devices](docs/system.md) | System navigation, alerts, permissions, simulator controls, location, installs, timed gestures |
| [MCP server](docs/mcp.md) | The tools and how their output differs from the CLI |
| [Private XCTest APIs](docs/internals.md) | The undocumented XCTest calls the runner makes |
| [Simulator stand-ins](docs/stand-ins.md) | Where stand-in controllers, libraries and hosts live, how a library reaches the app, network recording as HAR, an app's clock and time zone, Low Power Mode, heat, memory warnings and battery, and Bluetooth peripherals played from the Mac |

[Examples/](Examples/) holds plans that the tests decode, and the apps some
of them drive.

## Layout

| Path | Holds |
| --- | --- |
| `Sources/MobileControlKit` | The plan, command, result and wire types the CLI and the runner share, the vision results, element refs, the compact tree and tree templates |
| `Sources/MobileControlCore` | Devices, runner builds, sessions, step runs and the screen steps, frame streams, watched screens, recordings, the journal, crash reports and app logs, crawls, deep link checks, diffs of two runs, for the CLI and the MCP server |
| `Sources/MobileControlCLI` | The commands and the MCP server |
| `Sources/MobileVision` | Upright screen images, screenshot OCR, element candidates and barcodes with Apple Vision, template matching and region comparison with Accelerate, screen differences, and overlays, in Kit's `Frame` and `Point` |
| `iOS/MobileControlRunner` | The XCUITest runner: the command server, the screen capture and frame streams, and what each command does |
| `iOS/MobileControlHost` | The host app that carries the signed runner |
| `StandIns/` | Libraries that go into a simulator app under test, and `StandIns/build`, which builds them. See [Simulator stand-ins](docs/stand-ins.md) |
| `Examples/apps/` | Apps that example plans drive, and `Examples/apps/build`, which builds them for the Simulator |
| `project.yml` | The XcodeGen spec of `MobileControl.xcodeproj`, which is committed |
| `skills/mobile-control` | The agent skill that teaches the CLI and the MCP tools |
| `docs/` | The reference pages listed above |

## Development

```sh
bin/check     # swift-format, swift test, the project against project.yml, unsigned runner builds for devices and the Simulator, the stand-in libraries, the example apps, the Bluetooth host against its protocol
```

After editing `project.yml`, run `xcodegen generate` and commit the project.
Device behaviour has no automated test. Check a change to the runner with a
plan on a device.
