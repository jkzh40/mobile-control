# Private XCTest APIs

The runner uses undocumented parts of XCTest's frameworks in fifteen places. It
finds them by name at run time in `EventSynthesis.m`. An Xcode that changes
one fails the step with an error naming what is missing.

| Feature | Private API |
| --- | --- |
| `gesture`, and a tap at a point | `XCPointerEventPath` and `XCSynthesizedEventRecord` |
| A tap at a point waits for the app to idle, as XCTest's own tap does | `XCUIApplication`'s `currentProcess` and its `waitForQuiescenceIncludingAnimationsIdle:isPreEvent:` |
| `type` with a secret | `XCPointerEventPath`'s `initForTextInput` and `typeText:atOffset:typingSpeed:shouldRedact:`, in an `XCSynthesizedEventRecord` |
| `type` with a secret turns off XCTest's debug log, which the result bundle keeps, for the rest of the session | `XCSetDebugLogger` and `XCTASSetDebugLogger` |
| The gesture's event and the touch mapping | `XCUIApplication`'s `interfaceOrientation` |
| Telling that the app exited | `XCUIApplication`'s `processID` |
| Telling that the app is in front before a step reads its elements, and after `launch` and `activate` | `XCUIDevice`'s `accessibilityInterface` and its `activeApplications` |
| Naming the apps in front when a step cannot read its app, and after `openURL` | The accessibility interface's `attributesForElement:attributes:error:` for the label attribute that `XCElementSnapshot`'s `axAttributesForElementSnapshotKeyPaths:isMacOS:` gives |
| The check that a tap at an element's centre reaches it | The accessibility interface's `hitTestElement:withPoint:error:`, which ignores its element and asks the test daemon. `accessibilityElementForElementAtPoint:error:` asserts that it runs only on macOS. `XCElementSnapshot`'s `accessibilityElement` places the hit in the snapshot. An element the snapshot lacks is placed through its `parent` attribute, as XCTest's own hit test does |
| An element's accessibility custom actions, for `tree` with `actions` and `accessibilityAction` | The accessibility interface's `attributesForElement:attributes:error:` for `XC_kAXXCAttributeCustomActions`, which XCTAutomationSupport exports. Each action is a dictionary with `CustomActionName` and `CustomActionIdentifier` |
| `accessibilityAction` performs the action | The accessibility interface's `performAction:onElement:value:error:` with an `XCUIAccessibilityAction` from `initWithAXAction:` 2021 and the action's identifier as the value. UIAccessibility's `_iosAccessibilityPerformAction:withValue:fencePort:` sends AX action 2021 to `_accessibilityPerformCustomActionWithIdentifier:` |
| `adjust` finds a slider's thumb and its track | The accessibility interface's `attributesForElement:attributes:error:` for `XC_kAXXCAttributeMinScrubberPosition` and `XC_kAXXCAttributeMaxScrubberPosition`, which XCTAutomationSupport exports, turned with `XCElementSnapshot`'s `hostingAndOrientationTransformedPoint:error:`, as `adjustToNormalizedSliderPosition:` reads them. The points are the app's, in its interface orientation, and the runner turns them into screen points as it does a tap's |
| Screen capture | `XCTRunnerDaemonSession`'s `requestScreenshotWithRequest:withReply:` with an `XCTScreenshotRequest` and an `XCTImageEncoding`, its `getInterfaceOrientationWithReply:`, and `XCUIScreen`'s `displayID` |

## Snapshots

Snapshots of the app's elements use `XCUIDevice`'s `accessibilityInterface`
and its `requestSnapshotForElement:attributes:parameters:error:`. They ask
only for the attributes the tree reads, through `XCElementSnapshot`'s
`axAttributesForElementSnapshotKeyPaths:isMacOS:`.

The frames go into the app's interface orientation through
`XCElementSnapshot`'s `hostingAndOrientationTransformedRect:error:` and
`userOrientationTransformedEventSynthesisRect:error:`. These are probed once
per `windowContextID` and `displayID`, with the app's `currentProcess` as the
`dataSource` and the app as the `application`.

An action's target is read again alone through the same request, for its
snapshot's `accessibilityElement`, with `maxDepth` 0 in the interface's
`defaultParameters`. Its frame goes through the same transform.

An Xcode without these APIs takes XCTest's own snapshot instead. It is 30 to
80% slower, and SpringBoard's frames stay in the portrait layout in
landscape.

## Idle waits

The runner replaces `XCUIApplicationProcess`'s two
`waitForQuiescenceIncludingAnimationsIdle:` methods when the session starts.
The replacements wait for the event loop through XCTest's own wait. Then they
wait for animations through `_supportsAnimationsIdleNotifications` and
`_notifyWhenAnimationsAreIdle:`, for at most 3 s while the process is
`foreground`. With `idleWaits` or `waitsForIdle` false, they return at once.
An Xcode without these methods fails the session start.

## Stand-in libraries

The [stand-in](stand-ins.md) libraries run inside a simulator app, not in the
runner. They come from [everlof/attrapp](https://github.com/everlof/attrapp)
at commit `56adc6d`.

| Library | From attrapp | Private API |
| --- | --- | --- |
| `StandIns/clock` | `experiments/clock/attrapp-clock.m` | Calls `-[UIApplication significantTimeChange]` and posts `_UIApplicationSignificantTimeChangeNotification`, UIKit's handler for SpringBoard's `SignificantTimeChangeNotification`. Relies on libsystem_c's `clock_gettime`, `time` and `clock_gettime_nsec_np` reading `gettimeofday` inside their image, and on libdispatch arming wall-clock timers through `dispatch_walltime` |
| `StandIns/bluetooth` | `bluetooth/attrapp-bluetooth.m` | Adds `+allocWithZone:` to `CBCentralManager` and replaces `+[CBManager authorization]`. Subclasses `CBCentralManager`, `CBPeripheral`, `CBMutableService` and `CBMutableCharacteristic`, and starts them with `-[NSObject init]` and skips CoreBluetooth's initializers, which would ask the simulator's `bluetoothd`. Their state lives in the subclasses, behind the public getters they override |
| `StandIns/battery` | `experiments/state/attrapp-battery.m` | Replaces `UIDevice`'s `batteryLevel`, `batteryState`, `isBatteryMonitoringEnabled` and `setBatteryMonitoringEnabled:`. Reads the notify state `com.apple.system.powersources.percent` in the layout of IOKit's `IOPSGetPercentRemaining`, which is undocumented |
| `StandIns/network` | `experiments/network/attrapp-network.m` | Interposes `SecTaskCopyValueForEntitlement`, which iOS exports but declares only in macOS's SDK. CFNetwork's preferences `har-capture-global` and `har-body-size-limit` in `com.apple.CFNetwork`, its notification `com.apple.CFNetwork.har-capture-update`, and its log category `HAR` are undocumented |
