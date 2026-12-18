# System and devices

## System navigation

`button`, `show`, `openURL`, `siri` and `appearance` act on the system,
whichever app is in front. They run after the app exited and report no
changes.

- `show` plays the surface's gesture on the upright screen, so it reaches the
  same edge in every orientation:

  | Surface | Gesture |
  | --- | --- |
  | Notification Center | Down from the top-left corner |
  | Control Center | Down from the top-right corner |
  | App Switcher | Up from the bottom edge, with a rest before the lift. Only on devices without a Home button |
  | Spotlight | Down from the middle of the home screen, after Home |

- SpringBoard holds the App Switcher, Notification Center and Control Center.
  Read and tap them with `tree com.apple.springboard --current-state`.
  Spotlight is `com.apple.Spotlight`.
- XCTest decides which buttons a device has. The Simulator has no volume or
  camera buttons. XCTest reports an action button on an iPad Pro 11-inch
  (4th generation), whose press takes about 6 s.

## Force-closing an app

```json
{"action": "forceClose"}
```

`forceClose` closes the step's app as a person does:

1. It opens the App Switcher with `show`'s gesture.
2. It swipes up each of the app's cards. A card's identifier in SpringBoard
   starts with `card:<bundle identifier>:`. An app with several windows has
   a card for each.
3. It waits for the app's process to end, then presses Home.

The step fails when the App Switcher shows no card of the app on screen, or
the app still runs 5 s after its cards left. It presses Home on a failure
too. The app's card must be among the cards the App Switcher shows first,
as the app in front or one of the last apps used. It needs a device without a Home
button, as `show appSwitcher` does.
[Examples/force-close-settings.json](../Examples/force-close-settings.json)
force-closes Settings and opens it again.

`terminate` ends the process at once through XCTest's `terminate()`. A bug
that depends on what the app saves when it leaves the front needs
`forceClose`. A sample app logged its lifecycle on an iPad Pro, iPadOS
27.2.1. It was in front at the step:

| Event | `terminate` | `forceClose` |
| --- | --- | --- |
| `sceneWillResignActive` | no | yes, as the App Switcher opens |
| `sceneDidEnterBackground` | no | yes, as the card leaves |
| `sceneDidDisconnect` | no | yes |
| `applicationWillTerminate` | no | yes |

A suspended app, such as one sent Home 15 s before the step, ends with no
more callbacks. iOS ends it the same way when a person swipes its card.

## Alerts and permissions

```json
{"action": "alert", "button": "Allow While Using App", "timeout": 10}
{"action": "permission", "service": "location", "access": "grant", "bundleIdentifier": "com.example.app"}
```

`alert` looks every 0.2 s until `timeout` for an alert in SpringBoard, which
shows permission prompts, and in the step's app while it is in front.

- It taps the button whose label equals `button` and returns the alert as it
  was.
- An alert without that button fails the step and lists the buttons it has.
- No alert fails the step too. Make the step `optional` for a prompt that
  shows only sometimes.
- When no alert shows but the app in front shows a button with that label,
  such as an in-app dialog's OK, the error gives the button's tree line. Tap
  it with a selector or its ref.
- An alert is an element of type `alert`. Safari's page dialogs are not
  alerts: tap their buttons with a selector.

`permission` runs `simctl privacy` on the Mac, with or without a session.

- `access` is `grant`, `revoke` or `reset`. `reset` makes the app prompt
  again at the next use.
- `service` is `all`, `calendar`, `contacts-limited`, `contacts`, `location`,
  `location-always`, `photos-add`, `photos`, `media-library`, `microphone`,
  `motion`, `reminders` or `siri`.
- `grant` and `revoke` need a `bundleIdentifier`.
- simctl terminates a running app for some changes.
- On a device the step fails. Answer the app's prompt with `alert`.

## Simulator controls

`push`, `statusBar`, `clipboard`, `biometric`, `keychain`, `addMedia`,
`contentSize`, `increaseContrast`, `networkRecording`, `har`, `clock` and
`deviceState` run simctl on the Mac, with or without a session, and fail on a
device. For `networkRecording` and `har`, see
[Network recording](stand-ins.md#network-recording). For `clock`, see
[Clock](stand-ins.md#clock). For `deviceState`, see
[Phone and pad state](stand-ins.md#phone-and-pad-state).

```json
{"action": "push", "bundleIdentifier": "com.example.app", "payload": {"aps": {"alert": {"title": "Hi", "body": "There"}}}}
{"action": "statusBar", "time": "9:41", "batteryLevel": 100, "batteryState": "charged", "wifiBars": 3, "cellularBars": 4}
{"action": "clipboard", "text": "${CODE}"}
{"action": "biometric", "event": "match"}
{"action": "keychain", "reset": true}
{"action": "addMedia", "paths": ["media/beach.jpg", "media/ada.vcf"]}
{"action": "contentSize", "size": "accessibility-extra-extra-extra-large"}
{"action": "increaseContrast", "enabled": true}
```

- `push` delivers `payload`, an object with an `aps` key, or the JSON file at
  `path`, through `simctl push`. It fails for an app the simulator has not
  authorized for notifications.
- `statusBar` overrides the given fields through `simctl status_bar
  override`, for screenshots:
  - `time`: such as 9:41, or an ISO date that sets the date too
  - `batteryLevel`: 0 to 100
  - `batteryState`: `charging`, `charged` or `discharging`
  - `wifiBars`: 0 to 3
  - `cellularBars`: 0 to 4
  - `operatorName`

  `clear: true` removes the overrides. Put it in `finally`.
- `clipboard` with `text` sets the clipboard through `simctl pbcopy`. Without
  `text`, the output is the clipboard's text: `{"kind": "text", "text": ...}`.
- `biometric` posts the notifications of the Simulator's Face ID or Touch ID
  menu.
  - `enroll` and `unenroll` set whether a face or finger is enrolled, as an
    app's `canEvaluatePolicy` reads it.
  - `match` and `fail` answer the prompt in front. Put the step after the one
    that makes the app ask. A failed match leaves the prompt up for another
    try.
  - While the prompt shows, a step that reads the app's elements fails. Read
    the prompt with `waitScreen` or `find`.
- `keychain` with `reset: true` removes every item from the simulator's
  keychain, for every app, through `simctl keychain reset`.
- `addMedia` adds the files at `paths` to the simulator's library through
  `simctl addmedia`: images and videos to Photos, vCards to Contacts. A photo
  with a video of the same name becomes a Live Photo. A relative path
  resolves against the plan file. simctl cannot remove what it adds, so a
  plan that first asserts the photo is absent, such as
  `Examples/pick-added-photo.json`, passes once per erased simulator.
- `contentSize` sets the preferred content size category through `simctl ui
  content_size`: `extra-small`, `small`, `medium`, `large`, `extra-large`,
  `extra-extra-large`, `extra-extra-extra-large`, or the accessibility sizes
  `accessibility-medium` to `accessibility-extra-extra-extra-large`. `large`
  is iOS's default.
- `increaseContrast` turns Increase Contrast on or off through `simctl ui
  increase_contrast`.
- The simulator keeps the content size and Increase Contrast after the plan,
  as it keeps `appearance`. Undo them in `finally`:

  ```json
  "finally": [
    {"action": "contentSize", "size": "large"},
    {"action": "increaseContrast", "enabled": false}
  ]
  ```

## Location, installs and orientation

- `location` runs on the Mac through devicectl, for devices and simulators,
  with or without a session. A route keeps moving while later commands run.
- `install`, `uninstall` and `reset-app` run on the Mac, with or without a
  session. They use simctl on a simulator and devicectl on a device.
- `reset-app` uninstalls the app and installs it again, which clears its data
  and permissions. It installs from `--path`, or on a simulator from a copy
  of the installed bundle. A device needs `--path`, since devicectl cannot
  copy an installed app off the device. A path that holds another app fails
  the reset before the uninstall.
- In a session, a launch or activate of an app that is not installed fails at
  once, including after an `uninstall`.
- `orientation` runs in the runner through XCTest, for devices and
  simulators. On a device, an app that supports one orientation stays in it.

## Timed gestures

A `gesture` step plays every finger as one synthesized event, with exact times
inside it. [Examples/pinch.json](../Examples/pinch.json) pinches Maps.

- A finger is a list of samples `{"x", "y", "t"}`. `t` is seconds from the
  gesture's start and does not decrease.
- The first sample presses the finger down, and the last lifts it. XCTest
  moves the finger along the samples between.
- Fingers whose times overlap touch together. Two fingers that move apart
  pinch.

A gesture does not play its timeline exactly as written:

1. It drops time when no finger touches, so the next finger presses at once.
   Put a `pause` step between gestures that must wait.
2. It drops time a finger rests without moving, so the finger would lift at
   its last speed and fling. The runner keeps a rest by moving the finger a
   quarter point back and forth at 60 Hz.
3. UIKit starts a pinch or pan after the fingers move a few points, and
   counts its scale or translation from there. A pinch that must reach an
   exact zoom starts its fingers a little closer together.
4. A `gesture` step returns 0.1 to 0.45 s after its last sample on an iPad
   Pro (M2). The first gesture in each interface orientation takes longer,
   since it maps the app's coordinates to the screen's.
