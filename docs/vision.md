# Vision

`see`, `find`, `compare` and `waitScreen` are steps that run on the Mac. They
read the screen's pixels, for screens the tree does not describe, such as a
game, a map or a canvas.

- `see`, `find` and `compare` ask the runner for a screenshot, write it as
  the step's PNG, and decode it once for the analysis and the overlay.
- Their frames are in upright screenshot pixels. To act on a match, use a
  [screen selector](#screen-selectors), which the journal keeps.
- `overlay` writes the screenshot with a box over each result, labelled with
  its id or rank, as `NN-<step id>-overlay.png`. `--overlay` on the CLI copies
  it to a file. The MCP tools return it as a JPEG.
- A region is in `space`: points (the default), pixels of the upright
  screenshot, or normalized from 0 to 1.
- The journal records these steps with their outputs. An exported plan keeps
  `find`, `compare` and `waitScreen`, and `see` with `--keep-reads`.

## `see`

`see` reports what Apple Vision read: `{"kind": "seen", "seen": {...}}`. It
reads text and rectangular controls in about 0.5 s, and fails when the
analysis fails.

- `--icons` adds contour-based icon candidates, which take seconds more.
- `--objects` adds regions that stand out as objects, and `--barcodes` QR
  codes and barcodes with their payloads, 0.4 s more.

## `find`

`find` reports its matches ranked by score and fails when nothing matches.

A text match scores 1 when it equals the query and 0.92 when it holds the
query's words. Part of the words or a close spelling scores less.
`waitScreen` scores text the same way.

`find --reference` finds an image anywhere on the screen, at 0.75 to 1.5 times
its size (`--scale-min`, `--scale-max`). It takes about 0.5 s on an 11-inch
iPad Pro.

1. A coarse pass correlates the reference's opaque pixels with a smaller copy
   of the screen at each scale, by FFT.
2. The best places are scored at full size within a few pixels.
3. A match's `score` is the mean of its grey correlation and its edge
   correlation. The grey correlation is absolute, so dark mode's swapped
   light and dark still match. The edge correlation confirms the outline.
4. Of overlapping matches, the best stays. `--region` limits the search.

## `compare`

`compare` scores a known region against a reference scaled to fill it. It
reports `score`, the grey and edge correlations, the colour difference and
Vision's feature-print distance. It fails below `minimumScore`, as an
assertion for a screen without a tree.

`compare` checks a region. To check a whole screen against a baseline, with
masks, use an `assertScreen` step: see [Screen baselines](plans.md#screen-baselines).
It counts the pixels that differ: a correlation over a whole screen barely
moves when a small part of it changes.

## References

- A reference whose opaque pixels are one shade, such as a crop of a blank
  area, fails `find` and `compare`: it would match everywhere.
- A reference with transparent pixels counts only its opaque ones.
- To match at scale 1, crop references from an upright screenshot of the
  same device.

## Watching the screen

`watch` and `waitScreen` follow the frames stream and take a scene each time
the screen changes and settles. They are the pixel counterparts of the tree's
changes, `waitStable` and `wait`.

- Each frame becomes a 64 by 64 grey signature, decoded at a fraction of the
  frame's size. A frame changes the screen when its signature differs from
  the last scene's by a mean of 1.5 grey levels, or by 12 in one of the 8 by
  8 cells. So a badge counts and JPEG noise does not. A turn counts too.
- A scene is taken once the screen holds still for `--quiet` seconds, or
  after `--longest` seconds of change.
- Frames that arrive meanwhile, or while a scene is read, are coalesced: the
  gate looks only at the newest frame. A still screen sends no frames and
  costs nothing.
- Each scene writes its frame as a JPEG and reads it with Apple Vision, about
  0.1 s with `--fast` on an 11-inch iPad Pro. Its provenance gives the frames
  coalesced, the seconds waited, whether it settled, the change and the
  analysis time.

`waitScreen` ends at the first settled scene. With `text`, it ends at the
first scene that shows the text, or with `gone` no longer shows it. It fails
at `timeout`, and watches the stream at the default quality and rate.

`watch` is not a step. It prints scenes until `--seconds` or `--scenes`, then
a line of `totals`. A watch that fails gives its totals in the error. MCP
`watch` returns the scenes compacted.

The totals tell a still screen from an unchanged one:

| Total | Counts |
| --- | --- |
| `received` | Frames that arrived. A still screen sends none |
| `superseded` | Frames replaced by a newer one before the gate looked |
| `unchanged` | Frames that matched the last scene |
| `scenes`, `seconds` | Scenes taken and time watched |

`waitScreen` puts the totals on the scene it returns and in its timeout error.

## Screen selectors

A selector can name text or an image on the screen instead of an element:

```json
{"action": "tap", "selector": {"text": "Continue"}}
{"action": "wait", "selector": {"image": "icons/play.png", "region": {"x": 0, "y": 600, "width": 400, "height": 200}}, "timeout": 10}
```

- `text` matches as `find --text` does. `image` is a reference image, as
  `find --reference` takes it, relative to the plan file.
- A selector has one of them, and no `ref`, `type`, `identifier`, `label` or
  `value`.
- `minimumScore` (0.8) is the lowest text or template score that counts.
  `region` in `space` limits the search. `index` picks among the matches,
  best first.
- `tap` acts at the centre of the match, in the screenshot's pixels.
  `doubleTap` and `press` play a one-finger gesture there, in points.
- `wait` and `waitGone` check new screenshots, about half a second each on a
  device, until the target shows or is gone. They fail at `timeout`.
  `exists` reports the matches.
- These steps run on the Mac and report the matches as their output. The
  journal and an exported plan keep the selector, not the pixels. A failed
  step's `context` is a screenshot.
- `type`, `swipe`, `scrollTo` and `assert` take no screen selector.
- The shortcuts `tap`, `press`, `wait` and `exists` take `--text` or `--image`
  with `--minimum-score`, `--region x y w h`, `--region-space` and `--index`.
  `--image` is relative to the current directory.

[Examples/settings-by-text.json](../Examples/settings-by-text.json) walks an
iPad's Settings by the text on the screen.
