# Deep links

`deep-links` opens each deep link of an app as the system does and reports
where it lands. A link that crashes the app, lands on an empty screen or
opens another app shows up in its report.

```sh
mobile-control deep-links --from-app build/App.app > links.txt   # a starting list
mobile-control deep-links com.example.app --urls links.txt [--output deep-links]
```

MCP: `deep_links`, with `urls` as an array, or `fromApp`. With
`--from-app`, a bundle identifier given must be the app's.

## The links file

A links file holds one URL per line. A line that starts with `#` is a
comment. You write the paths: an app declares its schemes and domains, but
its routes live in its code.

`--from-app` prints a starting file from a built `.app`:

1. A URL per scheme of the `Info.plist`'s `CFBundleURLTypes`, such as
   `example://`.
2. A URL per `applinks:` domain of the associated domains in the app's
   signature, read with `codesign`, such as `https://example.com/`. A
   `?mode=` suffix is dropped. A wildcard domain names no host, so its line
   is a comment. An unsigned app has no domains.

```text
# The deep links com.example.app declares. Add the paths its code handles.
example://
https://example.com/
```

## Each link

For each URL, in the file's order:

1. It terminates the app, so the link starts it cold and does not depend on
   the screen the link before left.
2. It opens the URL with `openURL`, waits for the screen to settle by its
   pixels, and takes a screenshot into `screens/NN.png`.
3. With the app in front, it reads the screen's navigation bar titles from
   the tree and runs `audit`.

The steps go through the device's session, so the journal records each one
with its log errors and crash reports. When the app ends before the open
does, the runner never saw it run, and the command looks for its crash
report itself.

## The report

The command prints the report and writes it to `report.json` in
`--output`. Per link:

| Field | Holds |
| --- | --- |
| `front` | The apps the system reported in front once the link opened, by name |
| `appInFront` | Whether the app was in front once the screen settled |
| `crashed`, `crash` | Whether the app crashed or exited from the open to the audit, and its crash report |
| `titles` | The navigation bars' titles of the screen. Left out without one |
| `screenshot` | The screenshot, relative to `--output` |
| `findings` | Another app in front, or a screen that shows no text, image or control |
| `audit` | The accessibility audit's issues |
| `logErrors` | The app's new log errors from the open to the audit |
| `error` | The first step that failed, other than the audit |

A universal link opens in Safari when the domain's association is not set
up. The report lists it as a finding that names the app in front, not as a
failure. The counts `crashed`, `otherApp`, `failed`, `auditLinks` and
`logErrorLinks` sum up the links. `otherApp` counts the links that left
another app in front without a crash or a failed step. The command exits 1 when a link crashed
the app or a step failed.
