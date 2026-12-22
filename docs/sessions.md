# Sessions

A session is one XCUITest run on the device. The runner listens on a TCP port
and serves commands until the session stops. A device is reached as
`<UDID>.coredevice.local`, through the tunnel Xcode keeps open while it
tests. A simulator is reached on localhost.

```sh
mobile-control session start     # about 4 s when the runner build is reused
mobile-control session status
mobile-control session stop      # prints the session directory and device logs
```

## Lifetime

- `session start` and MCP `start_session` start a session that runs until
  `session stop`. It also ends after 30 minutes without a request or a frames
  stream (`--idle-timeout`). So a session whose CLI died does not hold the
  device.
- A command on a device without a session starts a lingering session. The
  commands after it reuse it. It ends after 60 s without a request
  (`--idle-timeout`). So a script that runs one command per line pays the
  start once. A lingering session that ends when idle writes no
  `sessionStopped` journal entry.
- `session start` and MCP `start_session` stop a lingering session and start
  one that lasts until `session stop`.
- `record start` on a device without a session starts one. The session goes
  on after the recording stops.
- The MCP server stops the sessions it started when its input closes. See
  [MCP server](mcp.md#sessions).

The runner serves requests one at a time, in arrival order. It skips a
request whose client closed the connection before the request started, as a
client does when it times out.

`session stop` waits 10 s for the runner to answer. The runner answers after
its current step. When the runner does not answer, or xcodebuild does not end
within 120 s after that, `session stop` sends xcodebuild SIGTERM, and SIGKILL
5 s later.

## Choosing the device

A command without `--device` chooses its device in this order and names it on
standard error:

1. One session runs: its device.
2. Several sessions run: the configured device when it has one of them.
   Otherwise the command fails and lists them.
3. No session runs: the configured device.

`session start` always uses `--device` or the configured device. A command
that names the device by UDID, or uses the configured device, finds its
session without listing the devices.

## Session directory

Each session has a directory under `$XDG_STATE_HOME/mobile-control/sessions`
(`~/.local/state` by default). It holds the journal, the app logs, and one
directory of files per command run in the session. The directory stays after
the session ends.

## Journal

Each session writes `journal.jsonl` in its directory. It has a timestamped
line for each of these:

- a step, with its result, its run, the app, and how far the app's log ran
- a session start or stop
- a recording start or stop, at the time of the video's first frame and its end
- a mark start or stop
- a note, with its text, and `source: "voice"` when it was spoken

The journal is the session's record for review. An entry's sequence number is its line, counted from 1. A session start
records the journal's `schema`, currently 3. `journal` reads only journals of
its own schema.

A run is one call that plays steps: a shortcut, `steps`, `run` or an MCP tool.
Its id is the time it started, such as `20261201-130108-460`.

- `journal` summarizes the running session, or the one `--file` names. The
  summary lists failures, crashes, recordings, marks, notes, the last runs,
  the most frequent log errors, and the last steps with their sequence
  numbers. A note during a recording shows its second in the recording, for
  `clip`. The last line is `next: N`.
- `--since N` summarizes only the entries after N, so an agent reads each
  entry once.
- `--follow` prints each new entry as a JSON line with its `seq` until the
  session stops. With `--since N` it starts after entry N. It also prints
  the voice entries a narration inserts among the entries it printed.
- `journal mark start <name>` and `journal mark stop <name>` name the entries
  between them. Marks nest but do not partly overlap. A stop fails when the
  mark is not open or has a mark open inside it.
- `journal note "text"` and MCP `journal` with `note` add a note at the
  current time. A note is not a step, so `--export-plan` leaves it out.

### Narration

`session start --narrate` records the Mac's default microphone into
`narration.m4a` in the session directory until the session stops.
`record start --narrate` records it into `<recording>-narration.m4a` next to
the video until `record stop`. A session that narrates takes no
`record start --narrate`.

A worker process records the audio. When the session or the recording stops,
or the session ends when idle, the worker transcribes the audio in one batch
with Apple's SpeechTranscriber, on the Mac. It needs macOS 26, and downloads
the model for the Mac's language the first time. On macOS 14 and 15 the
audio stays and no note is written.

- Each sentence becomes a note with `source: "voice"`, at the time of its
  first word.
- "mark start NAME" and "mark stop NAME" become a mark start or stop, so
  `--export-plan --mark NAME` works hands-free. NAME is the next word, in lower
  case. A mark that the marks around it do not allow stays a note. A pause
  after "mark", which the transcriber writes as "Mark, start login.",
  helps it hear the command.
- The entries go into the journal at their times, among the steps. The
  entries after them move down, so a `--since` cursor from before the stop
  can show an entry again. An `inserted` entry at the end lists the
  inserted entries' sequence numbers, and the summary shows it, so a reader
  past them learns of them.
- `session stop` and `record stop` wait up to 300 s for the transcription.
  A longer one goes on, and its entries arrive when it ends.
- Times are the Mac's. A recording's `recordingStarted` entry has the time
  its first frame arrived, so a note's second in the recording is its time
  less that one. On an iPad Pro, notes landed 0.1–0.3 s after the speech
  began to play.
- The microphone records what anyone says, secrets included. Notes are not
  masked: do not speak a secret.

### Exporting a plan

```sh
mobile-control journal mark start login
mobile-control tap com.example.app --ref e12
mobile-control journal mark stop login
mobile-control journal --export-plan login.json --mark login
```

`journal --export-plan plan.json` writes the steps whose action ran as a plan
for the first app a step acted on.
[Examples/exported-general-about.json](../Examples/exported-general-about.json)
was exported from ref steps on an iPad's Settings.

- `--mark <name>` exports the steps inside the last mark of that name.
  `--run <id>` exports one run, and `--last-run` the last run.
- A first step that launches or activates the app becomes the plan's
  `initialState`, with the launch's arguments and environment. Otherwise
  `initialState` is `none`.
- A prologue step stays when it changes what the replay has: an `activate`
  of an app not in front, a `target` of another app, `idleWaits` set the
  other way, and every `launch`.
- A step that failed after its action ran has `performed: true` and stays. A
  step that failed before it acted is left out and listed.
- Read-only steps are left out: `tree`, `screenshot`, `describe`, `exists`,
  `elementAt` and `see`. `--keep-reads` keeps them.
- A step keeps `optional` and `retry`. A skipped optional step stays, since
  the replay may meet what it handles.
- A ref becomes the step's `resolvedSelector`. A tap on an element with
  neither identifier nor label becomes a tap at its centre. Other steps on
  such an element are left out and listed. A step whose selector needs an
  index stays and is listed, since added elements shift the index.
- A `screenshot` on a coordinate step is left out, since the replay has no
  screenshot of its own.
- `--run` or `--last-run` of a [run across devices](plans.md#plans-across-devices)
  reads the run's steps from every device's journal, in the order they
  played. The plan gets the run's `devices`, and each step its `device`.
  Its `initialState` is `none`, and each device's first `activate` or
  `launch` stays a step. Each device's journal must still exist. Other
  ranges export the one journal's steps as a plan for one device, without
  `devices` or a step's `device`.

The export adds a `waitStable` before a step that acts at once (`tap`,
`doubleTap`, `press`, `type`, `key`, `swipe`, `tapAt`, `drag` or `gesture`).
It does so when the step before changed the screen and its `changes` settled.
The pauses between an agent's calls let the screen settle, and a replay has
none. A step whose changes did not settle, or were not reported, gets no
wait, since the screen may never hold still.

## Bug reports

```sh
mobile-control report                 # the journal's last failed step or crash
mobile-control report --seq 42        # the failed step #42
mobile-control report --last-run      # the first failure of the last run, or --run ID
```

`report` writes `report-<seq>` in the session directory, `<seq>` the failed
step's sequence number, or `--output DIR`, which must be empty or new. A
second report of the same step replaces `report-<seq>`. A failure is a failed step or a
step during which the app exited. `--file journal.jsonl` reports from a
session that has ended. MCP `report` does the same.

- `repro.json`: the plan of the steps from the app's last successful
  `launch` before the failure, or from the session's start, through the
  failed step. It is exported as `--export-plan` exports, so a first launch
  becomes `initialState: "launch"`. The failed step stays even when it
  failed before it acted. `run repro.json` replays it to the failure. A
  secret a step typed stays a `${NAME}` variable: `report.md` lists the
  `--var NAME=… --secret NAME` the replay needs.
- `clip.mp4`: the `--seconds` (default 10) before the failure, cut from the
  recording that ran then. Without one, record the replay:
  `run repro.json --video`. A recording that still runs has no file yet:
  stop it and write the report again. A recording during which a step's run
  held a secret gives no clip, as `--video` refuses a secret.
- `screen.png` and `tree.txt`: the step's failure context. When the context
  has no screenshot, the report reads the screen now, if the session runs,
  no step ran after the failure, the app was in front, and no run of a
  `repro.json` step held a secret. A context screenshot has the secrets of
  its own run masked. Each CLI call is its own run, so the report leaves out
  the context when an earlier run of a `repro.json` step held a secret.
- The crash report, the `.ips` as the device wrote it. It is not
  symbolicated.
- `log-errors.txt`: the log errors of the steps that ended in the
  `--seconds` before the failure, folded.
- `report.md`: the failure, the device, its iOS and the app's version, the
  steps to reproduce as JSON, the notes and marks from the `--seconds`
  before the failure to the next step, and links to the files. It is written
  to paste into a GitHub issue. The GitHub API has no attachment upload, so
  upload `screen.png` and `clip.mp4` in the web page, or with the
  github-upload skill.

The journal records on each step the names of the secrets its run held, for
the clip and the screen to check.

## App logs

On a simulator, the first step on an app starts `log stream` for the app's
process, at the default level and above, without Apple's subsystems. It
writes `logs/<bundle-id>.ndjson` in the session directory and ends with the
session. Steps report the new errors as
[`logErrors`](reports.md#step-results).

A device's log needs root through `log collect`. `session start --device-log`
records it through `xctrace` instead, which needs no root. xctrace has these
limits:

1. It records every process and keeps the last two minutes.
2. It starts a few seconds after the session.
3. The trace is readable only once saved.

When the session stops, it saves the trace, which takes up to a minute. It
writes each app's lines to `logs/<bundle-id>.ndjson` in the simulator's
format, and their errors to the journal. Steps on a device report no
`logErrors`.

## App consoles

Swift's `print` writes to the app's standard output, which neither log
records. A launch with console captures it, and standard error, on a device
and on a simulator:

1. `--console` on a shortcut, `"launchConsole": true` with
   `"initialState": "launch"` in a plan, `launchConsole` on `run_steps`,
   which implies `initialState` `launch`, or `"console": true` on a
   `launch` step.
2. The runner ends the app's running process.
3. The Mac launches the app with
   `xcrun devicectl device process launch --console --terminate-existing`,
   or `xcrun simctl launch --console-pty --terminate-running-process`. It
   passes the launch arguments, and the environment as
   `--environment-variables` or as `SIMCTL_CHILD_` variables.
4. The Mac waits up to 30 s for the app's process: in devicectl's process
   list, or in the simulator's launchd jobs.
5. The runner activates the process, which attaches to it without a
   restart.

The output goes to `logs/<bundle-id>.console` in the session directory.
Each line starts with the time the Mac received it, to the millisecond.
Each later launch with console appends to the file. Steps report the lines
written since the previous step as [`console`](reports.md#console). A line
the app prints at the end of a step can come after the step's result, and
the next step reports it.

A `terminate` or `forceClose`, a later launch of the app, and the session's
end stop its console. The app goes on running after its console stops, as
after a session without one.

A run with a secret cannot launch with console. It also fails while a
console of an earlier launch runs: the app writes the file as it prints, so
no mask covers a value. A run whose first step launches that app without
console ends the console before any step plays. Otherwise a `terminate`, a
`forceClose` or a launch without console in an earlier run ends it.

## Screen capture

The runner has one way to capture the screen, for screenshots, frames and
recordings. It asks XCTest's test daemon for the screen in an encoding and
the interface orientation, at once.

- A capture holds the panel's pixels as the panel is laid out: portrait on
  every iPhone and iPad.
- A screenshot's PNG carries an EXIF orientation tag, added without
  re-encoding, so viewers show it upright. `pixels` coordinates, vision
  steps and MCP crops use the upright image.
- A `screenshot` step writes a lossless PNG in about 0.1 s on a device, half
  the time `XCUIScreen` takes.
- An action that reports [`pixels`](reports.md#pixels) captures a JPEG at
  quality 0.6 before and after it.
- `screenshot --ref` or `--region` in points crops it. `--max-size` fits its
  long edge, and `--jpeg` encodes JPEG, as MCP `screenshot` does. The result
  goes next to the PNG as `<name>-cropped`, and the report's last result
  names it.

### Frames

A frames stream runs beside the session's steps, on the session's port.

- The runner captures JPEGs at most `--fps` times a second at `--quality`.
  The defaults are 60 and 0.6.
- Each capture overlaps the send of the previous frame, and one frame is in
  flight. A slow network slows the stream instead of queueing frames.
- A capture identical to the previous frame, in the same orientation, is not
  sent. A still screen sends nothing.
- At the defaults, an 11-inch iPad Pro streams 53 to 60 fps of 220 KB frames
  over USB or Wi-Fi. An iPhone 17 Pro reaches 100 fps with `--fps 120`.
- JPEG 0.6 leaves OCR and template matching as they are on the lossless
  capture.
- A session does not reach its idle timeout while a stream runs.

`frames` reports the stream's rate, gaps and frame sizes. `--output` writes
each frame as a JPEG.

## Recordings

A recording is an H.264 .mp4 built from the session's frames, each at the
time the device captured it. It works on every device and simulator.

- The Mac decodes each JPEG in hardware. It rotates the frame upright only
  when the interface is not portrait.
- The first frame sets the video's size. A frame of the other aspect is
  letterboxed into it.
- The average rate is about 10 Mbit/s on an 11-inch iPad Pro.
- A still screen sends no frames, so the video holds each frame until the
  next one, and the last one until the recording stops.

`record start` runs a worker process that records until `record stop`. It
returns once the first frame is written and fails after 15 s without one. The
error counts the frames that arrived and were dropped, and gives the runner's
capture error.

`--video` on a shortcut, `steps` or `run` records the run into `recording.mp4` in its directory.
A run with a secret takes no `--video`: see
[Variables and secrets](plans.md#variables-and-secrets).

`clip` cuts seconds of a recording into a new file without re-encoding. The
journal notes when each recording started, and the summary gives a note's
second in the recording.
