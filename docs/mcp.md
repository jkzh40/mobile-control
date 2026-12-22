# MCP server

`mobile-control mcp` serves these tools over the Model Context Protocol on
standard input and output:

| Group | Tools |
| --- | --- |
| Devices and sessions | `list_devices`, `list_apps`, `start_session`, `stop_session` |
| Steps | `run_steps`, `run_plan`, `diff_runs`, `crawl`, `deep_links` |
| Reading | `screenshot`, `tree`, `element_at` |
| Vision | `see`, `find`, `compare`, `wait_for_screen`, `watch` |
| Device | `location` |
| Recordings | `start_recording`, `stop_recording`, `clip_video` |
| Journal | `journal`, `report` |

The [README](../README.md#mcp-server) shows the server configuration.

## Sessions

A tool that drives a device uses the device's session, and starts one when the
device has none. The server stops the sessions it started when its input
closes, and leaves running the ones it found. `stop_session` stops the
device's session, whoever started it.

## Arguments

Each tool's arguments decode into one type: a step's command, an inline plan
for `run_steps`, or a request for the other tools. A key the tool does not
take fails the call. An omitted argument takes the default of the command,
the plan or the CLI.

`run_steps` lists the actions as an enum in its schema. Its description
gives each action's fields. An unknown key's error names the fields the
action takes, and an unknown action's error names the actions.

Claude Code cuts server instructions and a tool description it loads up
front after 4,096 characters. A test holds the instructions and each
description under that limit.

## Output

The output is shaped for a model.

- Results are compact JSON. Each step's `seconds` is rounded to the
  millisecond. The journal keeps the full results.
- A report leaves out the prologue steps that succeeded: the `activate`,
  `launch` or `target` and the `idle-waits` before the steps. A prologue step with
  `appExited` stays.
- Screenshots come back as JPEG, scaled to 1024 px on the long edge
  (`maxSize`). `screenshot` crops to a `ref` or a `region` in points. The full
  PNG stays in the session directory. `screenshot` replies with the PNG's path
  as `screenshot`, the JPEG's `width` and `height` in pixels, the `screen`'s
  size in points, and `origin` and `pointsPerPixel`. The JPEG's pixel
  (px, py) is at the point (origin.x + px × pointsPerPixel,
  origin.y + py × pointsPerPixel). Without `bundleIdentifier`, `screenshot`
  captures whichever app is in front. A `ref` needs the `bundleIdentifier` of
  its tree. `screenshot` does not wait for the screen to settle. Call
  `wait_for_screen` first when the screen has just changed.

### `tree`

Returns the compact text with refs, filtered by `interactive`, `root` and
`maxElements`. `actions: true` adds each element's [accessibility
actions](plans.md#accessibility-actions). `format: "json"` returns every
attribute. `template: true` returns the lines as an `assertTree`
[template](reports.md#tree-templates).

### `run_steps`

- Reports each action's `changes` unless `reportsChanges` is false. An
  action that opened a new screen returns its tree lines in
  [`screen`](reports.md#changes) instead of `added`, `changed` and
  `removed`.
- An action whose screen changed where its `changes` do not explain it
  reports [`pixels`](reports.md#pixels), and its image comes back as a JPEG
  after the result. Screenshots come first, then the pixels images in the
  order of the steps whose results have `pixels`.
- Returns trees as compact text unless `treeFormat` is `json`.
- A failed step's `context` is the tree unless `failureContext` says
  otherwise. A context screenshot comes back as a JPEG.
- `variables` fill the steps' `${NAME}`, and `secrets` names the variables to
  hide. See [Variables and secrets](plans.md#variables-and-secrets).
- `trace`, an Instruments template such as `Time Profiler`, records a trace
  of the app on a device while the steps run, and the report's `trace` names
  it. See [Traces](plans.md#traces).

### `run_plan`

Runs a plan file as CLI `run` does, with `variables` and `secrets`. It
returns:

- `succeeded`
- the count of steps played, finally steps included
- the first `failed` step with its error and context
- the last command's `changes`
- `report`, the path of the full report in `report.json` in the run's
  directory

`verbose` returns every result, as `run_steps` does. `updateBaselines`
rewrites `assertScreen` baselines, as `run --update-baselines` does.
`measure` times the screen's response to each tap, as `run --measure` does.
`screenshotEach` captures the screen and the tree after each step, as `run
--screenshot-each` does.
A plan with `devices` runs in a session on each, without `device`. See
[Plans across devices](plans.md#plans-across-devices).
A sweep over a matrix and repeats run from the CLI only: `run plan.json
--matrix matrix.json` and `run plan.json --repeat 10`.

### `diff_runs`

Compares two run directories of one plan as CLI `diff` does, and returns
its report. `a`, `b` and `output` resolve against the server's working
directory. `mask` takes `assertScreen` masks. See
[Diffing runs](plans.md#diffing-runs).

### `crawl`

Walks an app's screens as CLI `crawl` does, and returns its counts. The
graph, screenshots and plans go to `output`, relative to the server's
working directory. `variables` holds the text to type, by field, without
the server's environment. The call takes minutes: bound it with
`maxScreens`, `maxDepth` and `seconds`. See [Crawls](crawl.md).

### `deep_links`

Opens each URL of `urls` as CLI `deep-links` does, and returns its report.
The report and screenshots go to `output`, relative to the server's working
directory. With `fromApp` instead of `urls`, it opens nothing and returns
the built app's schemes and domains. See [Deep links](deep-links.md).

### Vision tools

`see`, `find`, `compare` and `wait_for_screen` run the [Vision](vision.md)
steps with the same fields and defaults. With `overlay`, the first three add
the screenshot with their boxes as a JPEG.

What `see`, `find` and `wait_for_screen` read comes back as
`{"kind": "compactReading", "text": ...}`. So do the screen steps and screen
selectors of `run_steps`. The text has the screenshot's path and size, then
one line per element: `id kind "label" @x,y,widthxheight` in pixels, with
the confidence when below 1. A `find` line starts with the match's rank,
score and centre, where `tapAt` in pixels taps it. The journal keeps the full
output.

### `watch`

Follows the screen as CLI `watch` does, for `seconds` (up to 60) or until
`scenes` (up to 20). Both arguments are required.

- Each scene comes back as its `time`, its `text` and `controls` as
  `label @x,y,widthxheight` in pixels, and its frame's file, then the totals.
- `images` adds up to 4 frames spread over the scenes, as JPEGs.
- It takes the reading fields of `see`. `fast` reads each scene sooner.
  `controls: false` leaves the `controls` list out.

### `journal`

Takes the CLI's options as `since`, `lastSteps`, `exportPlan`, `run`,
`lastRun`, `marked` and `keepReads`. `mark: {"start": name}` or `{"stop": name}` starts or stops a
mark. `note: text` adds a note at the current time.

### `report`

Takes the CLI's options as `run`, `lastRun`, `seq`, `seconds` and `output`,
for the device's running session. See
[Bug reports](sessions.md#bug-reports).
