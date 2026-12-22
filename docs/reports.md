# Trees and reports

## Trees

`tree` prints one line per element worth reading, indented one space per
shown ancestor:

```
e1 application "FliteDeckPro" @0,0,1032x1376
  e25 button "Route Info" #flightNotesButton ={"selected":"false"} @78,80,93x28
```

A line holds the ref, the type, the label, `#` and the identifier, `=` and
the value, the frame in points, `disabled` or `selected`, and with
`--actions`, `actions=` and the element's [accessibility
actions](plans.md#accessibility-actions). A JSON object value shows with
sorted keys. `--json` prints the whole tree with every
attribute.

An element shows when its frame is not empty and it has an identifier, a
label, a value or a placeholder, or takes input. These are left out or
folded:

- text or an image without an identifier that repeats its parent's label
- actions that repeat the shown parent's, as a row's children report them
- a keyboard, which shows as one line

## Tree templates

A template is what an [`assertTree`](plans.md#tree-templates) step expects of
the tree. `tree --template` prints the tree in template form: its lines
without refs, frames, placeholders and actions, with whole labels and values.

```
application "Settings"
 collectionView #com.apple.settings.sidebar.collectionView
  button /^Wi-Fi/ #com.apple.settings.wifi
  cell selected
   button "General" selected
 cell "Screen brightness" =/%$/
```

- A line holds any of the type, `"label"`, `#identifier`, `="value"`,
  `disabled` and `selected`. A field the line leaves out matches anything.
  `disabled` and `selected` match only an element that is.
- A label or a value between slashes, `/^Wi-Fi/`, is a regular expression
  that the text holds somewhere. `\/` is a slash in it.
- In quotes, `\"` is a quote and `\\` a backslash. An identifier with a
  space is quoted, `#"Display & Brightness"`. A JSON value is written as
  the tree shows it, `={"selected":"true"}`, in any key order.
- A line indented more than the line before it is that line's child. It
  matches a descendant of its parent line's element, at any depth.
- Lines under the same parent match elements in tree order. Each matches
  after the element of the line before it, outside that element's subtree.
- Elements the template leaves out are allowed. Blank lines are skipped.

## Refs

A ref names an element for the session: `--ref e25`, or `{"ref": "e25"}` as a
plan's selector. A ref never names another element later in the session.

- Some elements have an identifier that no other element of their type has
  shared in the session. Such an element keeps its ref while it keeps its
  type and identifier, wherever the app moves it.
- Any other element keeps its ref while it keeps all of these:
  1. its type
  2. its label or shared identifier
  3. its nearest uniquely identified ancestor
  4. the last uniquely identified element before it in that ancestor
- So in a list, a row's text and icons keep their refs while rows above
  scroll away.

When the tree holds more than one match, a selector built from a ref carries
the element's `index` among its matches, in tree order. A step on a ref
reports that selector as `resolvedSelector`.

## How actions find elements

`tap`, `doubleTap`, `press` and `type` find the element by ref or selector in
the last full snapshot, and act at the centre of its frame. This skips
XCUITest's element query, which takes about a second and, on iOS 27, misses
some SwiftUI buttons that the snapshot types as buttons.

- The last full snapshot comes from the last `tree`, `assert`, changes or
  other step that read the whole app, and the screen may have changed since.
  So the step reads the element alone again, with its frame, and acts at its
  new centre when the hit test there finds it. On an iPad Pro this took
  about 10 ms, and the hit test about 9 ms. A full snapshot takes about
  0.05 s on a simulator and 0.15 to 0.2 s on a device.
- The step takes a new full snapshot instead, and the checks below apply to
  it, when:
  1. no full snapshot holds the element, or the selector has an `index`,
     which counts matches on the screen now
  2. the app relaunched or rotated since the last full snapshot
  3. the element is gone, now has another type, identifier or label, or no
     longer is the selector's first match
  4. the hit test at its new centre finds another element, or one the last
     full snapshot does not hold, such as a keyboard that came up since
- A selector without an `index` resolves against the last full snapshot.
  A match that appeared above it since, such as an inserted row, is not
  seen. Give `"index": 0` to take the first match on the screen now.
- When the snapshot does not show the element inside the app, they fall back
  to the query, which waits for it. A ref is queried by type and identifier,
  or else by type and label.
- `exists` on a ref reads the snapshot. `wait`, `waitGone` and `swipe` use
  the query.
- A tap at a frame's centre, `tapAt`, and the touches of `doubleTap` and
  `press` play as one synthesized event between XCTest's idle waits. This
  skips XCTest's interruption check and app lookups, about 0.5 s per tap on
  a device. A system alert in front takes such a tap: answer it with
  [`alert`](system.md#alerts-and-permissions).
- Before a tap at a frame's centre, the step checks that a tap there
  reaches the element. The element must be enabled. The accessibility hit
  test at the centre must find the element, one of its descendants, or one
  of its ancestors below the window. A container such as a search field
  answers the hit test for its children, such as its magnifier image.
  Otherwise the step takes a new snapshot every 0.1 s until its `timeout`,
  then fails without tapping. The error names the element at the centre as
  its tree line, or the element is disabled. An element of another app's
  process shows as `another app's` and its line. The hit
  test took 3 to 4 ms on an iPad Pro.
- When the tree holds the element at the centre, the error adds what shows
  on it, as at most 8 tree lines and how many more. These are the texts and
  buttons it holds, such as a dialog's message and its OK button. A cover
  that holds none, such as a transparent backdrop that the app lists beside
  its dialog, gets the texts and buttons inside its frame that the hit test
  at their centre finds. A button's own text is left out:

  ```
  the centre of e8 button is under e21 other #dialogCover @0,0,1194x834 after 5.0 s, which would take the tap. It holds: e24 staticText "Displaying Ownship…" @411,372,372x41; e25 button "OK" #dialogOK @411,429,372x35
  ```
- An element that XCUITest's query found, when the snapshot did not show it,
  goes through XCUITest's own tap without this check. When a retry's
  snapshot no longer shows the element, the query waits only for the rest
  of the step's `timeout`.
- A step whose element's centre lies under the keyboard, and is not a
  keyboard key, fails at once without tapping. Such a tap would press a
  key, or on iPadOS 27.2.1 land between keys and succeed without effect.
  Hide the keyboard first with
  [`hideKeyboard`](plans.md#hiding-the-keyboard).
- To check that a disabled element is disabled, use `assert` with
  `enabled: false`. A tap on it fails.
- A `tap`, `doubleTap` or `press` on a switch that holds exactly one switch
  acts on the inner switch, and `output` names it. A Settings switch row is
  such a switch: a tap at the row's centre leaves the toggle as it was. The
  `resolvedSelector` of a ref still names the row.
- A step that reads the app's elements or frame fails at once when the app is
  not in front. This covers every element action, `tree`, `describe` and
  `audit`. On iPadOS 27.2.1, XCTest did not answer such a step within 60 s.
  `screenshot`, `pause`, `button`, `alert` and the other system steps still
  run. The error names what is in front:
  1. SpringBoard's alert, such as a permission prompt, with its buttons:
     answer it with [`alert`](system.md#alerts-and-permissions).
  2. Otherwise the apps the system reports in front: `activate` the app.
- `launch` and `activate` wait until the system reports the app in front, up
  to 5 s. XCTest returns before then, and a step that read the app right
  after it failed. The wait ends early when SpringBoard shows an alert, at
  its first look after 1 s, and it never fails the step. The system reports
  the app in front before it shows on screen: a `screenshot` right after
  `activate` can still show the screen before it. Wait for the screen with
  `waitStable` or `waitScreen` first.

## Step results

Each step's result has its `status` (`ok`, `failed`, or `skipped` for an
optional step that failed), `seconds`, `error` when it failed, its `output`,
and the app's `appState` after it. `runningForeground` means the system
reports the app in front. An app XCTest reports in front behind another app
or an alert is `runningBackground`. The fields below appear when they apply.

### `changes`

What a step that acts on the app changed in the tree, keyed by ref, since the
last full snapshot before the step. So they include what changed between
calls, and after a step that did not report changes, what that step
changed. The runner waits up to 2 s: first until no activity
indicator shows, then until the tree holds still for 0.2 s. `settled` says
whether it did. When XCTest does not find the app's accessibility server
(`kAXErrorServerNotFound`), the runner waits 1 s and settles once more,
again for up to 2 s, before the step fails. A step can then take up to 5 s
to settle.

- `added`: the tree line of each new element.
- `changed`: each changed element with its changes, such as
  `e24 button "Flight" #flightButton: value.selected "false"→"true"` or
  `@5,80,63x28→5,90,63x28`. A JSON value shows only its changed keys. Three
  or more elements that moved by the same offset, within a point, share a
  line, as a scroll moves them: `moved 0,-556: e205 e207 e208`.
- `removed`: the ref of each element that is gone.

A step that removed more than half of the elements of the snapshot before
it, or added more than half of the elements after it, opened a new screen
or covered most of one. Its changes have the new screen in place of
`added`, `changed` and `removed`:

- `screen`: the tree lines of the elements whose frames meet the part of
  the app's frame that their ancestors' frames leave visible, indented as
  `tree` shows them. So a list's rows scrolled out of the list are left
  out, with their texts. `tree` lists them, and `scrollTo` reaches them.
  A sibling that covers an element, such as a list's section header over
  a row, does not leave it out.
- `removedCount`: how many elements are gone.

A report lists at most 120 lines and counts the rest in `omitted`.

When `settled` is false, `unsettled` says what kept the screen changing.
An agent can tell a slow load from a screen that animates for good, such
as a moving position on a map:

- `changing`: each element that changed in the last 0.5 s of the wait, at
  most 10, as its ref, type, label and identifier and what changed: an
  attribute (`type`, `label`, `identifier`, `value`, `placeholder`,
  `frame`, `enabled`, `selected`, `actions`, `depth`), `added` or
  `removed`. The runner compares each snapshot with the one before, so an
  element that came and went shows `added, removed`. Elements that changed
  most often come first. `omitted` counts the rest.
- `activityIndicator`: whether an activity indicator showed at the end.

```json
"settled": false,
"unsettled": {"changing": ["e134 image #compassDark: frame"], "activityIndicator": false}
```

### `pixels`

How the screen changed where the step's `changes` do not explain it, such
as a chart that a pinch zoomed or one that a tap opened, whose frequencies
and minimums are pixels. It comes on a `tap`, `doubleTap`, `press`, `type`,
`key`, `hideKeyboard`, `accessibilityAction`, `adjust`, `swipe`,
`scrollTo`, `tapAt`, `drag`, `gesture` or `alert` that reports its changes.

- The runner captures the screen as JPEG while it reads the app before the
  action, and again after the tree's last change, at the start of its 0.2 s
  quiet time, in place of a wait between snapshots. It compares the two as 64 by 64 cells of grey.
- After a step that switched apps or turned the screen, the capture before
  the next action waits until the screen holds still for 0.2 s, for up to
  1 s. Without the wait, Settings' first tap after FliteDeckPro returned
  the app switch as pixels. An `activate` of the app in front, as each MCP
  call starts with, moves nothing and needs no wait.
- A cell changed when its grey moved by 12 or more of 255. The frame of
  each element that `changes` names explains the cells it touches: added,
  removed, and changed ones where they were and where they are. A frame
  over a quarter of the screen, such as a PDF or a map view, explains
  nothing. A keyboard that shows or hides explains its frame whatever its
  size, and so do the added or removed elements that hold it, such as its
  input view.
- `pixels` comes when 1 % or more of the cells changed outside those
  frames. FliteDeckPro's pulsing position on its map changed 0.6 to 0.7 %
  on an iPad Pro.
- `region` bounds those cells in points. Over half the screen, it is the
  whole screen. `share` is their share of the cells.
- `image` is the region as a JPEG at most 1024 px on its long edge, written
  next to the step's files as `NN-<id>-pixels.jpg`. A secret's element is
  filled, as in a screenshot. MCP tools return the image after the result.
- A step with `"reportsPixels": false` captures nothing and has no
  `pixels`. So does one that turns the screen.

### `hint`

On a `tap`, `doubleTap` or `press` whose `changes` settled with nothing
added, changed or removed: the enabled controls inside the element, as tree
lines, at most 5, and how many more. One of them may be what the tap meant
to reach. A Settings switch row is listed without its toggle, since a tap on
the row acts on the toggle:

```
nothing changed. e12 cell holds enabled controls that may take the tap: e14 button "Info" @700,10,40x40
```

A tap on an element without controls inside, or through XCUITest's query,
has no hint. A [`whenUnchanged`](plans.md#step-options) retry does not
repeat a step with a hint.

Interactive calls report changes: shortcuts unless `--no-changes` is given,
and MCP tools unless `reportsChanges` is false. A plan file reports them only
when the plan or the step sets `reportsChanges`. A replay checks its steps'
results, and the changes cost a snapshot after each action.

### `timing`

Where the step's seconds went. A stage the step skipped is left out. MCP tools
leave `timing` out, and the journal keeps it.

| Stage | Measured by | Covers |
| --- | --- | --- |
| `lookup` | runner | The check that the app is in front, the read of the element and the hit test, the snapshot, and XCUITest's query |
| `action` | runner | The action itself |
| `settle` | runner | The wait for the tree to hold still, and the changes, with the capture for [`pixels`](#pixels) after the action |
| `pixels` | runner | The wait for the capture before the action, which runs during `lookup`, and the comparison |
| `transport` | Mac | The round trip outside the runner: connection, coding, and waits behind other requests |
| `check` | Mac | A [screenshot check](plans.md#coordinates-from-a-screenshot) |
| `context` | Mac | The failure context |
| `diagnostics` | Mac | The app's log and crash reports |

### `measurement`

How quickly the screen answered the touch of a step with `measure`, or of
a run with `--measure`: `response` and `settled` in seconds from the touch,
`quiet`, `timeout`, `frames`, `framesPerSecond` and `captureSeconds`. A
still screen gives `"response": null`. See
[Response times](plans.md#response-times).

### `attempts`

The errors of earlier attempts, for a step that retried, and "the tap ran
and changed nothing" for each play a `whenUnchanged` retry repeated. The
step's `seconds` and `timing` cover only its last play. See
[Plans](plans.md#step-options).

### `performed`

True on a failed step whose action ran, such as a tap whose changes cannot be
read, or an `adjust` that moved its element and missed the target.

### `context`

What the screen showed after a failed step that looks for an element or acts
on the screen, while the app is in front. The caller then needs no second
call to read it. `failureContext` chooses what:

- `tree`: `tree`, the interactive tree as compact text, at most 60 lines. Also
  `nearby`, at most 5 elements the selector may have meant. First come those
  whose identifier or label equals the selector's, of any type. Then come the
  closest, ignoring case. An element is close when its text is at most 15% of
  its characters apart from the selector's. It is also close when one text
  holds the other, at up to twice the selector's length. A tree without
  interactive elements gives a screenshot instead.
- `screenshot`: `screenshot`, the path of `NN-<step id>-context.png`.
- `none`: nothing.

Interactive calls default to `tree`: shortcuts, `steps` and MCP `run_steps`. A
plan file defaults to `none`.

### `appExited`

The app stopped since the previous step, or during this one, without a step
that stops it. The step fails.

When the exit came before the step, the step did not run. The exceptions are
steps that do not need the app as it was: `launch`, `activate`, `terminate`,
`forceClose`, `target`, `button`, `openURL`, `siri`, `appearance` and
`show`. They run and keep `appExited`. So the prologue's `activate` brings forward an app
relaunched outside mobile-control.

The runner tracks the app's process, since XCTest reports a crashed app as
running until a query touches it.

### `crash`

The crash report of an app that exited: process, exception, signal,
termination reason, and the crashed thread's top frames. The full `.ips` goes
into the run's directory.

- A simulator's reports come from `~/Library/Logs/DiagnosticReports`,
  filtered by the simulator's UDID and the app.
- A device's reports come through devicectl.
- An app that exits without crashing leaves no report. The search gives up
  after 10 s.

### `logErrors`

On a simulator, the app's errors and faults logged since the previous step
that no earlier result in the session listed. Repeats fold into one line with
a `count`. Lines that differ only in memory addresses, such as `0x117ab2610`,
repeat each other. At most 20 are listed and the rest are counted in
`logErrorsOmitted`. `logErrorsRepeated` counts the lines that repeat errors an
earlier result listed, such as the errors each launch logs again.
The session holds the listed errors across runs, so a second run in the
session lists only the errors the first run did not list. Its report and its
JUnit `system-out` do not show the others again.

A path into the app's container starts at the container:
`<bundle>/App.app/Font.ttf`, `<data>/Documents` or `<shared>/Library`.
The journal keeps each step's errors, all of them. See
[App logs](sessions.md#app-logs).

### `console`

After a launch with console, the lines the app wrote to its standard output
and standard error since the previous step, each after its time. At most 50
are listed, the latest. The earlier ones are counted in `consoleOmitted`.
`logs/<bundle-id>.console` holds all. See
[App consoles](sessions.md#app-consoles).
