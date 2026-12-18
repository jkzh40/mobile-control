# Crawls

`crawl` walks an app's screens without a plan. It finds the screens that
crash, log errors or fail the accessibility audit, and writes a plan per
screen that replays the way there.

```sh
mobile-control crawl com.apple.Preferences --max-depth 2 --deny "Wi-Fi|Bluetooth" --check-plans
mobile-control crawl com.example.app --var "Email=a@b.c" --max-screens 50 --seconds 900 --output crawl
```

MCP: `crawl`, with the same options as arguments.

## The walk

The crawl launches the app and walks its screens breadth first:

1. It reads the tree and takes a screenshot, and fingerprints the screen
   from both. See [Fingerprints](#fingerprints).
2. On a screen it has not seen, it saves the screenshot, runs `audit` and
   keeps the app's log errors since the step before.
3. It acts on each target of the screen in turn, waits for the tree to
   settle, and records the edge to the screen the app then shows.
4. To act on a screen it left, it taps the navigation bar's back button,
   then swipes from the left edge, then relaunches the app and replays the
   path to the screen. When none of these returns, it acts on the screen it
   is on, when that screen has the same target and is within the depth.
5. It writes the graph, the screenshots and a plan per screen.

A step's crash or exit ends the edge as `crashed`, with the crash report and
a plan of the path to it. Another app or a system alert in front ends the
edge as `leftApp`. The crawl does not answer a system alert. The next action
relaunches the app. When a relaunch does not bring the app to the front, as
when an alert covers it, the crawl stops with an error.

The steps go through the device's session, so the journal records every one,
with its log errors and crash reports.

### Targets

The crawl taps each button, link, cell, tab and menu item the screen shows,
in the tree's order. It types into a text field, secure field, search field
or text view when a `--var NAME=value` names the field by its identifier,
label or placeholder. It leaves alone, and lists under the screen's
`skipped`:

1. A control that changes a value: a switch, a slider, a stepper, a picker.
   A button can still change a setting, such as Settings' Dark appearance.
   Deny such labels.
2. An element whose label or identifier a deny pattern matches.
3. An element that is disabled, or whose centre is off the screen. The crawl
   does not scroll.
4. An element with neither an identifier nor a label, or whose selector
   matches several elements: a plan could not find it again.
5. An element with the identifier, or without one the label, of an earlier
   target, such as a cell's button.

The navigation bar's back button (`#BackButton`) is not a target. The crawl
returns by it.

### Deny patterns

`--deny` takes a regular expression, matched against each label and
identifier, ignoring case. It adds to the default pattern, which cannot be
turned off:

```text
\b(Delete|Remove|Erase|Reset|Sign Out|Log Out|Shut Down|Restart|Turn Off|Power Off|Unpair|Forget|Purchase|Buy|Subscribe|Pay|Call|Emergency)\b
```

On a device, deny what cuts the device off from the Mac, such as `Wi-Fi`,
`Bluetooth` and `Airplane Mode` in Settings.

### Limits

| Option | Default | Stops |
| --- | --- | --- |
| `--max-screens` | 30 | the crawl once it has found this many screens |
| `--max-depth` | 3 | the walk from screens this many actions from the first one |
| `--seconds` | 600 | the crawl before its next action after this many seconds |

A first SIGINT or SIGTERM stops the crawl at its next step and writes the
graph so far.

## Fingerprints

A screen's fingerprint has three parts. Two screens are the same when all
three agree:

1. Titles: the navigation bars' identifiers, which UIKit and SwiftUI set to
   the screens' titles. They must be equal.
2. Structure: `type#identifier`, or the type alone, of each element the
   compact tree shows that has an identifier or takes input. At least 80% of
   the two screens' lines must be shared.
3. Look: the screenshot at 64 by 64 in grey. The mean difference must stay
   at or under 24 of 255, and the orientation must be the same.

The structure leaves out labels, values, frames, texts without an
identifier, and how often a line repeats. A feed's posts, a clock, a
switch's value or a list's length then keep one fingerprint. A row that
shows for a while, such as Settings' "Optimizing Search and Siri", changes a
line or two. The structure also leaves out an element that crosses the
screen's left or right edge, with its descendants. A pushed screen's tree
held the screen it covered, slid to the left, for a moment after the tree
settled. A carousel's pages also go.

The look tells apart screens of one structure that look different. Another
appearance, such as dark mode, or an image that fills the screen passes the
limit, and the crawl records another screen.

## Output

`--output` (default `crawl`) receives:

| Path | Holds |
| --- | --- |
| `graph.json` | The screens and the edges |
| `screens/<id>.png` | Each screen's screenshot when the crawl found it |
| `plans/<id>.json` | A plan that launches the app and reaches the screen |
| `plans/crash-<edge>.json` | A plan that replays the path to a crash |
| `steps/` | The files of the crawl's steps |

The crawl replaces these in a directory that an earlier crawl wrote. It
fails on a directory that holds other files, except Finder's `.DS_Store`.

Each plan is exported from the session's journal, as
[`journal --export-plan`](sessions.md) exports one: the entries of the
crawl's first launch and of the actions on the screen's path. It launches
the app, and waits for the screen to settle between actions.

`--check-plans` replays each screen's plan after the crawl, waits for the
tree to settle and fingerprints the screen it ends on. The screen's
`planReaches` says whether that is the screen. The command then exits 1
when a plan does not reach its screen.

### `graph.json`

```json
{
  "screens": [
    {"id": "s2", "depth": 1, "titles": ["General"], "via": 0, "screenshot": "screens/s2.png",
     "plan": "plans/s2.json", "planReaches": true, "targets": 8,
     "audit": ["Dynamic Type font sizes are partially unsupported (2×)"],
     "skipped": ["searchField \"Search\": no variable names it"]}
  ],
  "edges": [
    {"from": "s1", "action": "tap", "target": "type=button, identifier=com.apple.settings.general",
     "outcome": "screen", "to": "s2"}
  ]
}
```

A screen has:

- `id`, `depth` (the actions from the first screen) and `titles`.
- `via`: the index of the edge that first reached it.
- `screenshot`, `plan` and `planReaches`.
- `audit`: the audit's issues, each once with its count, or its error.
- `logErrors`: the app's new log errors on the way to the screen and while
  the crawl read it, folded.
- `targets`, `skipped` (an element without an identifier or a label that
  holds an interactive element, such as an iPad sidebar's cell, is not
  listed: the element it holds is a target or is listed itself), and `unreached`: the targets the crawl did not act
  on, since it could not return to the screen.

An edge has `from`, `action` (`tap` or `type`), `target` (the selector),
`outcome` and `to`. `outcome` is `screen`, `crashed`, `leftApp`, or `failed`
when the action failed. A `crashed` edge has `crash` and `plan`, and
`plans/crash-<edge>.json` is named by the edge's index, as `via` is. A failed
edge and a `leftApp` edge have `error`. An edge that did not reach a new
screen has `logErrors`, the app's new log errors after the action, folded.

The command prints the counts: screens, edges, crashes, `leftApp` edges,
screens with audit issues and with log errors, edges with log errors
(`logErrorEdges`), why the crawl stopped
(`done`, `maxScreens`, `seconds` or `signal`), and with `--check-plans`,
`plansChecked` and `plansReaching`.

## Devices and simulators

The crawl runs on both. A simulator makes it repeatable: run `reset-app`
before the crawl to start from the app's first launch. A device keeps the
data and settings a crawl changes.
