import Foundation
import MobileControlKit
import XCTest

/// Performs steps on the app the last launch, activate or target named.
///
/// It keeps the session's element refs, and the last full snapshot and its
/// compact-tree entries, which a step's changes are counted from. It watches the
/// app's process across steps to report an app that exited on its own.
@MainActor
final class CommandExecutor {
    /// The most changed lines a step reports.
    static let changesLimit = 120
    /// The longest launch and activate wait for the system to report the app
    /// in front after XCTest returns. XCTest's activate returns before then,
    /// and a step that read the app right after it failed as not in front.
    /// The wait ends without failing: the next step that reads the app names
    /// what is in front.
    static let frontWait: TimeInterval = 5
    /// The wait between looks for SpringBoard's alert while launch and
    /// activate wait for the front. A system alert keeps the app from the
    /// front, and the wait then ends at the first look that finds it. Each
    /// look queries SpringBoard. On an iPad Pro the wait took up to 0.4 s
    /// without an alert, so the first look comes after that.
    static let frontAlertLook: TimeInterval = 1
    /// The wait before the read of the screen after an action tries once
    /// more, when XCTest did not find the app's accessibility server. The
    /// error came once after a tap or drag that ran, while the app kept
    /// running, and the step failed. A later read found the screen.
    static let serverNotFoundWait: TimeInterval = 1
    /// The longest hideKeyboard reads snapshots for one without the keyboard
    /// after it taps the hide key. The keyboard slides out after the tap,
    /// and with idle waits off the tap returns before it has gone.
    static let keyboardHideWait: TimeInterval = 2

    private let issues: IssueLog
    private let screen: ScreenCapture
    private var system: SystemNavigator { SystemNavigator(screen: screen) }
    private var app: (bundleIdentifier: String, app: XCUIApplication)?
    private var touches: TouchSynthesizer?
    private var refs = ElementRefs()
    private var last: Snapshot?
    private var lastTree: ElementNode? { last?.tree }
    private var lastEntries: [CompactTree.Entry]?
    /// Whether a step since the last action that compared pixels switched
    /// apps or turned the screen, whose animation may outlast the step.
    private var screenMayMove = true
    /// The app's process when the last step ended, while it was running.
    private var watched: (bundleIdentifier: String, pid: Int32)?
    private var resolvedSelector: ElementSelector?
    /// The element the running tap, doubleTap or press acted on, as a
    /// snapshot showed it, with its children.
    private var tapped: ElementNode?
    /// Whether the running step's action has touched the app, though it
    /// may throw after: adjust after a slide, or after XCTest scrolled a wheel.
    private var acted = false
    /// The device's uptime at the running step's first synthesized touch.
    private var touchedAt: TimeInterval?
    /// Seconds of the running step's lookups inside its action, which count
    /// as lookup: the hit tests at the element's centre, and XCUITest's
    /// queries for an element the snapshot did not show.
    private var lookupSeconds = 0.0
    /// The wait between snapshots while an element action waits for another
    /// element to leave its element's centre, or for its element to be
    /// enabled. A toast or a closing sheet covers the centre for a moment.
    /// assert and assertTree wait as long between their snapshots.
    static let obstacleRetryWait: TimeInterval = 0.1
    /// How far a slider's position may end from the one adjust asked for:
    /// half a percent, so that a value in whole percent shows the target.
    static let sliderTolerance = 0.005
    /// The most slides adjust makes toward a slider's position, each from
    /// where the last ended. On Settings' brightness slider on an iPad Pro,
    /// 19 of 20 targets took two slides and one took more than three: a
    /// finger lands within about 3 points, and a percent is 2.9 points.
    static let sliderSlides = 4
    /// The finger's speed along a slider, in points a second. Settings'
    /// brightness slider ended the same at 60 and 1000 points a second.
    static let sliderSpeed = 400.0
    /// How far the finger first moves away from a slider's target, in
    /// points, so that the slider follows it the whole way back.
    static let sliderLead = 25.0
    /// How many points past the finger's travel a slide moves the thumb
    /// before adjust has seen one: Settings' brightness slider went 9 to 15
    /// points further on an iPad Pro. Each slide measures it again.
    static let sliderOvershoot = 9.0

    init(issues: IssueLog, screen: ScreenCapture) {
        self.issues = issues
        self.screen = screen
    }

    func run(_ step: Step, redactsText: Bool = false) -> StepResult {
        let id = step.id ?? step.command.action
        let action = step.command.action
        let started = Date()
        // A step that switches to another app does not answer for this one.
        let watched = self.watched.flatMap { watched in
            step.command.bundleIdentifier.map { $0 == watched.bundleIdentifier } ?? true ? watched : nil
        }
        let exitedBefore = watched.map { !Self.isAlive($0.pid) } ?? false
        if exitedBefore, !step.command.mayFollowExit {
            self.watched = nil
            return StepResult(
                id: id, action: action, status: .failed, seconds: 0,
                error: "the app exited since the previous step; the step did not run", output: nil,
                appState: .notRunning, appExited: true)
        }
        let reportsChanges = step.reportsChanges == true && step.command.changesScreen
        // The capture before the action runs while the step reads the app.
        let capturing =
            reportsChanges && step.reportsPixels != false && step.command.comparesPixels
            ? PendingCapture(screen, untilStill: screenMayMove) : nil
        var screenBefore: PendingCapture.Capture?
        // An app whose state cannot be read counts as moving.
        let activatesFrontApp = try? isFront(activatedBy: step.command)
        var baseline = lastEntries
        resolvedSelector = nil
        tapped = nil
        acted = false
        touchedAt = nil
        lookupSeconds = 0
        var timing = StepTiming()
        issues.begin()
        var result: StepResult
        var ran = false
        do {
            if step.command.readsApp { try requireForeground() }
            let elementTree = try step.command.elementQuery.map(targetSnapshot)
            if reportsChanges, baseline == nil {
                if elementTree == nil, try process()?.state.isForeground == true { _ = try snapshot() }
                baseline = lastEntries
            }
            if let capturing {
                let waiting = Date()
                screenBefore = try capturing.wait()
                timing.pixels = Date().timeIntervalSince(waiting)
            }
            let performing = Date()
            let read = performing.timeIntervalSince(started)
            defer {
                timing.lookup = read + lookupSeconds
                timing.action = Date().timeIntervalSince(performing) - lookupSeconds
            }
            let output = try perform(step.command, elementTree: elementTree, redactsText: redactsText)
            ran = true
            let issues = issues.end()
            result = StepResult(
                id: id, action: action, status: issues.isEmpty ? .ok : .failed,
                seconds: Date().timeIntervalSince(started),
                error: issues.isEmpty ? nil : issues.joined(separator: "\n"),
                output: output)
        } catch {
            result = StepResult(
                id: id, action: action, status: .failed, seconds: Date().timeIntervalSince(started),
                error: ([error.localizedDescription] + issues.end()).joined(separator: "\n"), output: nil)
        }
        let after: (state: AppState, pid: Int32)?
        do {
            after = try process()
        } catch {
            after = nil
            result.status = .failed
            result.error = [result.error, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
        }
        result.appState = after?.state
        result.resolvedSelector = resolvedSelector
        result.touchedAt = touchedAt
        let exitedDuring = exited(during: step.command, watched: exitedBefore ? nil : watched, after: after?.state)
        if exitedBefore || exitedDuring {
            result.appExited = true
            if exitedDuring {
                result.status = .failed
                result.error = [result.error, "the app exited during the step"].compactMap { $0 }.joined(
                    separator: "\n")
            }
        } else if reportsChanges, result.status == .ok, after?.state.isForeground == true {
            let settling = Date()
            defer { timing.settle = Date().timeIntervalSince(settling) }
            do {
                let (changes, screenAfter) = try changes(since: baseline, capturing: screenBefore != nil)
                result.changes = changes
                if changes.settled, changes.isEmpty { result.hint = tapped?.unchangedTapHint }
                if let screenBefore, let screenAfter {
                    let comparing = Date()
                    result.pixels = try pixels(from: screenBefore, to: screenAfter, since: baseline)
                    timing.pixels = (timing.pixels ?? 0) + Date().timeIntervalSince(comparing)
                }
            } catch {
                result.status = .failed
                result.error = "the step ran, but the screen cannot be read after it: \(error.localizedDescription)"
            }
        }
        if let app, let after, after.state.isRunning, after.pid > 0 {
            self.watched = (app.bundleIdentifier, after.pid)
        } else {
            self.watched = nil
        }
        if step.command.changesScreen {
            screenMayMove = !step.command.comparesPixels && activatesFrontApp != true
        }
        if ran || acted, result.status == .failed { result.performed = true }
        result.timing = timing
        result.seconds = Date().timeIntervalSince(started)
        return result
    }

    // MARK: - App state

    /// The current app's state and pid. An app XCTest still reports as
    /// running whose process is gone is not running. XCTest's state lags
    /// the system's in both directions: it stays runningForeground after
    /// another app or an alert comes forward, and stays runningBackground
    /// for a moment after activate. The system's apps in front decide.
    private func process() throws -> (state: AppState, pid: Int32)? {
        guard let app else { return nil }
        let pid = try MCEventSynthesis.processIdentifier(of: app.app).int32Value
        let state = AppState(app.app.state)
        guard Self.isAlive(pid) else { return (state.isRunning ? .notRunning : state, pid) }
        if try MCEventSynthesis.activeProcessIdentifiers().contains(NSNumber(value: pid)) {
            return (.runningForeground, pid)
        }
        return (state.isForeground ? .runningBackground : state, pid)
    }

    /// Whether command activates the current app while it is in front, which
    /// moves nothing on the screen. Each run_steps call starts so.
    private func isFront(activatedBy command: Command) throws -> Bool {
        guard case .activate(let bundleIdentifier) = command, app?.bundleIdentifier == bundleIdentifier else {
            return false
        }
        return try process()?.state == .runningForeground
    }

    /// Fails when the current app is not in front. XCTest's queries and
    /// snapshots of such an app do not answer: on an iPad, iPadOS 27.2.1, a
    /// tree of one in the background or suspended took more than 60 s.
    private func requireForeground() throws {
        guard let app, let process = try process(), process.pid > 0, !process.state.isForeground else { return }
        let front: String
        if let alert = system.springBoardAlert() {
            front =
                "SpringBoard's alert \"\(alert.label)\" covers it, with the buttons "
                + "\(SystemNavigator.buttonLabels(of: alert)): answer it with alert"
        } else {
            front = try frontApps() + " in front: activate it first"
        }
        throw RunnerError("\(app.bundleIdentifier) is not in front, and this step reads its elements. \(front)")
    }

    /// The names of the apps the system reports in front.
    private func frontAppNames() throws -> [String] {
        let springboard = try MCEventSynthesis.processIdentifier(of: SystemNavigator.springboard)
        return try MCEventSynthesis.activeApplicationLabels().sorted { $0.key.int32Value < $1.key.int32Value }
            .map { pid, label in
                if pid == springboard { return Output.springBoardName }
                let name = label.trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? "the app with pid \(pid)" : name
            }
    }

    /// The names of the apps the system reports in front, with "is" or "are".
    private func frontApps() throws -> String {
        let names = try frontAppNames()
        switch names.count {
        case 0: return "no app is"
        case 1: return "\(names[0]) is"
        default: return names.joined(separator: " and ") + " are"
        }
    }

    /// Waits until the system reports the current app in front, its process
    /// ends, SpringBoard shows an alert, or frontWait passes.
    private func awaitFront() throws {
        guard let process = try process(), process.pid > 0 else { return }
        let deadline = Date().addingTimeInterval(Self.frontWait)
        var nextAlertLook = Date().addingTimeInterval(Self.frontAlertLook)
        while Self.isAlive(process.pid), Date() < deadline {
            if try MCEventSynthesis.activeProcessIdentifiers().contains(NSNumber(value: process.pid)) { return }
            if Date() >= nextAlertLook {
                if system.springBoardAlert() != nil { return }
                nextAlertLook = Date().addingTimeInterval(Self.frontAlertLook)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Whether a process is alive. kill finds the process before it checks
    /// permission, so a sandboxed runner gets ESRCH only for a process that
    /// is gone.
    private static func isAlive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno != ESRCH) }

    /// Whether the app stopped during a step that did not stop it: its watched
    /// process ended, or a launch or activate left it not running.
    private func exited(during command: Command, watched: (bundleIdentifier: String, pid: Int32)?, after: AppState?)
        -> Bool
    {
        switch command {
        case .terminate, .forceClose, .target: return false
        case .launch, .activate: return after == .notRunning
        default:
            guard let watched, watched.bundleIdentifier == app?.bundleIdentifier else { return false }
            return !Self.isAlive(watched.pid)
        }
    }

    // MARK: - Snapshots

    /// A snapshot of the app as XCTest gives it, and as a tree with the
    /// session's refs, node for node.
    private struct Snapshot {
        let tree: ElementNode
        let elements: any XCUIElementSnapshot
        /// The app's process the snapshot read. A relaunched app's elements
        /// answer with kAXErrorServerNotFound.
        let pid: Int32
        /// The app's interface orientation the snapshot read. After a
        /// rotation, its app frame no longer places a read target's frame.
        let orientation: Int
        /// Whether this is the last full snapshot with only an action's
        /// target read again. Its other elements may have changed since, so
        /// an action trusts it only when the hit test at the target's centre
        /// finds the target.
        var checksTarget = false
    }

    /// A snapshot of the app with the session's refs. A full one becomes the
    /// baseline of later changes.
    private func snapshot(maxDepth: Int? = nil) throws -> ElementNode { try capture(maxDepth: maxDepth).tree }

    private func capture(maxDepth: Int? = nil) throws -> Snapshot {
        let app = try current()
        let elements = try MCEventSynthesis.snapshot(of: app) ?? app.snapshot()
        let tree = refs.assign(ElementFinder.node(of: elements, depth: 0, maxDepth: maxDepth))
        let pid = try MCEventSynthesis.processIdentifier(of: app).int32Value
        let orientation = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        let snapshot = Snapshot(tree: tree, elements: elements, pid: pid, orientation: orientation)
        if maxDepth == nil {
            last = snapshot
            lastEntries = CompactTree.entries(tree).entries
        }
        return snapshot
    }

    /// The snapshot an action on an element finds it in. When the last full
    /// snapshot matches the query, the element is read again alone, in
    /// about 10 ms where a full snapshot takes 0.15 to 0.2 s on a device.
    /// A full snapshot replaces it when there is none, the app's process or
    /// interface orientation changed, the match is gone, it now has another
    /// type, identifier or label, or the selector no longer matches it
    /// first. A selector with an index always takes a full snapshot: the
    /// index counts the matches on the screen now, and rows that scrolled
    /// shift it.
    private func targetSnapshot(_ query: ElementQuery) throws -> Snapshot {
        guard query.selector.ref != nil || query.selector.index == nil, let last,
            try MCEventSynthesis.processIdentifier(of: current()).int32Value == last.pid,
            try MCEventSynthesis.interfaceOrientation(of: current()).intValue == last.orientation,
            let node = query.selector.match(in: last.tree), let path = last.tree.indexPath(to: node),
            let fresh = try reread(last.elements.descendant(at: path)), let checked = node.reread(as: fresh)
        else { return try capture() }
        let tree = last.tree.replacing(at: path, with: checked)
        guard query.selector.match(in: tree) == checked else { return try capture() }
        return Snapshot(
            tree: tree, elements: last.elements, pid: last.pid, orientation: last.orientation, checksTarget: true)
    }

    /// The element as it is now, without children. Nil when it is gone, or
    /// this Xcode cannot read one element.
    private func reread(_ element: any XCUIElementSnapshot) throws -> ElementNode? {
        let fresh: (any XCUIElementSnapshot)?
        do {
            fresh = try MCEventSynthesis.snapshot(ofElement: element, in: current())
        } catch let error where Self.isInvalidElement(error) {
            return nil
        }
        return fresh.map { ElementFinder.node(of: $0, depth: 0, maxDepth: 0) }
    }

    /// Snapshots until the compact-tree entries hold for quiet seconds and
    /// show no activity indicator. unsettled is nil when they did, and else
    /// says what changed in the last ScreenChanges.unsettledSeconds before
    /// timeout. With capturing, the screen is captured once after each
    /// change of the entries, in place of a wait between snapshots, so that
    /// the capture costs the quiet time little.
    private func settle(quiet: Double, timeout: Double, capturing: Bool = false) throws -> (
        tree: ElementNode, unsettled: ScreenChanges.Unsettled?, screen: ScreenCapture.Image?
    ) {
        let start = Date()
        var tree = try snapshot()
        var entries = lastEntries
        var since = Date()
        var captured: ScreenCapture.Image?
        // Each change of the entries, from the last one before the window on.
        var recent: [(time: Date, entries: [CompactTree.Entry])] = [(since, entries ?? [])]
        while true {
            let loading = CompactTree.showsActivity(entries ?? [])
            if !loading, Date().timeIntervalSince(since) >= quiet { return (tree, nil, captured) }
            if Date().timeIntervalSince(start) >= timeout {
                Self.dropBeforeWindow(&recent)
                let unsettled = CompactTree.unsettled(recent.map(\.entries), limit: ScreenChanges.unsettledLimit)
                return (tree, unsettled, try captured ?? (capturing ? capturePixels() : nil))
            }
            if capturing, captured == nil {
                captured = try capturePixels()
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
            tree = try snapshot()
            if lastEntries != entries {
                entries = lastEntries
                since = Date()
                captured = nil
                recent.append((since, entries ?? []))
                Self.dropBeforeWindow(&recent)
            }
        }
    }

    /// Keeps the last change before the window as the state it starts from.
    private static func dropBeforeWindow(_ recent: inout [(time: Date, entries: [CompactTree.Entry])]) {
        let windowStart = Date().addingTimeInterval(-ScreenChanges.unsettledSeconds)
        while recent.count > 1, recent[1].time <= windowStart { recent.removeFirst() }
    }

    /// The changes since baseline once the tree settles, and with capturing
    /// a capture of the screen since the tree last changed.
    private func changes(since baseline: [CompactTree.Entry]?, capturing: Bool) throws -> (
        ScreenChanges, ScreenCapture.Image?
    ) {
        let settled: (tree: ElementNode, unsettled: ScreenChanges.Unsettled?, screen: ScreenCapture.Image?)
        do {
            settled = try settle(
                quiet: ScreenChanges.quietSeconds, timeout: ScreenChanges.settleTimeout, capturing: capturing)
        } catch let error where Self.isServerNotFound(error) {
            Thread.sleep(forTimeInterval: Self.serverNotFoundWait)
            settled = try settle(
                quiet: ScreenChanges.quietSeconds, timeout: ScreenChanges.settleTimeout, capturing: capturing)
        }
        var changes = CompactTree.changes(
            from: baseline, to: lastEntries ?? [], settled: settled.unsettled == nil, limit: Self.changesLimit)
        changes.unsettled = settled.unsettled
        return (changes, settled.screen)
    }

    private func capturePixels() throws -> ScreenCapture.Image {
        try screen.capture(.jpeg(quality: PixelChange.quality))
    }

    /// How the screen changed from before to after where the tree's changes
    /// since baseline do not explain it, with after's JPEG. Nil when the
    /// screen turned, or the change is too small to count.
    private func pixels(
        from before: PendingCapture.Capture, to after: ScreenCapture.Image, since baseline: [CompactTree.Entry]?
    ) throws -> PixelChange? {
        guard before.image.orientation == after.orientation else { return nil }
        let grids = (before: before.grid, after: try screen.grid(after))
        let size = screen.uprightSize(after.orientation)
        let changed = CompactTree.changedFrames(from: baseline, to: lastEntries ?? [])
        let frames = { (boxes: [CompactTree.Entry.Box]) in
            boxes.map { Frame(x: Double($0.x), y: Double($0.y), width: Double($0.width), height: Double($0.height)) }
        }
        let change = PixelChange.unexplained(
            before: grids.before, after: grids.after, explained: frames(changed.frames),
            keyboard: frames(changed.keyboard), screen: (size.width / screen.scale, size.height / screen.scale))
        guard var change else { return nil }
        change.screen = Artifact(
            fileExtension: "jpg",
            data: try OrientationTag.jpeg(after.data, orientation: after.orientation.exifOrientation),
            scale: screen.scale)
        return change
    }

    /// Whether XCTest's snapshot failed because it did not find the app's
    /// accessibility server. XCTest names the AXError only in its message:
    /// "Error kAXErrorServerNotFound getting snapshot for element …".
    private static func isServerNotFound(_ error: Error) -> Bool {
        error.localizedDescription.contains("kAXErrorServerNotFound")
    }

    /// Whether XCTest's request failed because the element is gone, such as
    /// a row of a screen the app left. XCTest names the AXError only in its
    /// message.
    private static func isInvalidElement(_ error: Error) -> Bool {
        error.localizedDescription.contains("kAXErrorInvalidUIElement")
    }

    // MARK: - Commands

    /// elementTree is the snapshot an action on an element finds it in.
    private func perform(_ command: Command, elementTree: Snapshot?, redactsText: Bool) throws -> Output? {
        switch command {
        case .launch(let launch) where launch.console:
            // The Mac launched the process attached to its console, and
            // activate attaches to it without a restart.
            use(launch.bundleIdentifier).activate()
            try awaitFront()
            return nil
        case .launch(let launch):
            let app = use(launch.bundleIdentifier)
            app.launchArguments = launch.arguments
            app.launchEnvironment = launch.environment
            app.launch()
            try awaitFront()
            return nil
        case .activate(let bundleIdentifier):
            use(bundleIdentifier).activate()
            try awaitFront()
            return nil
        case .target(let bundleIdentifier):
            use(bundleIdentifier)
            return nil
        case .terminate:
            try current().terminate()
            return nil
        case .forceClose:
            guard let app else { throw RunnerError("no app yet: start with launch, activate or target") }
            try system.forceClose(app.bundleIdentifier, app.app)
            return nil
        case .idleWaits(let enabled):
            MCEventSynthesis.setIdleWaitsEnabled(enabled)
            return nil
        case .wait(let query):
            let element = try ElementFinder(app: current()).existing(located(query))
            return .element(ElementFinder.snapshot(of: element))
        case .waitGone(let query):
            let element = ElementFinder(app: try current()).element(try located(query).selector)
            guard element.waitForNonExistence(timeout: query.timeout) else {
                throw RunnerError("\(query.selector.description) still exists after \(query.timeout) s")
            }
            return .element(ElementFinder.snapshot(of: element))
        case .exists(let selector):
            if let ref = selector.ref {
                let tree = try snapshot()
                if let node = CompactTree.find(ref, in: tree) {
                    resolvedSelector = ElementSelector(findingAgain: node, in: tree)
                    return .element(ElementSnapshot(node))
                }
            }
            let element = ElementFinder(app: try current()).element(try located(ElementQuery(selector)).selector)
            return .element(ElementFinder.snapshot(of: element))
        case .assert(let query, let expectation):
            return try asserting(query, expectation)
        case .assertTree(.template(let template), let timeout):
            return try asserting(template, timeout: timeout)
        case .assertTree(.path(let path), _):
            throw RunnerError("the Mac reads the template at \(path) before the step reaches the runner")
        case .tap(let query):
            return try acting(
                on: query, in: elementTree, tapping: true, at: { try $0.tap(at: $1, in: $2) }, on: { $0.tap() })
        case .doubleTap(let query):
            return try acting(
                on: query, in: elementTree, tapping: true, at: { try $0.tap(at: $1, in: $2, count: 2) },
                on: { $0.doubleTap() })
        case .press(let query, let seconds):
            return try acting(
                on: query, in: elementTree, tapping: true, at: { try $0.tap(at: $1, in: $2, seconds: seconds) },
                on: { $0.press(forDuration: seconds) })
        case .type(let query?, let text, let clear):
            let app = try current()
            return try acting(
                on: query, in: elementTree,
                at: {
                    try $0.tap(at: $1, in: $2)
                    if clear { try emptyFocusedField(in: app, redacted: redactsText) }
                    try type(text, into: app, redacted: redactsText)
                },
                on: {
                    $0.tap()
                    if clear { try emptyFocusedField(in: app, redacted: redactsText) }
                    if redactsText { try typeRedacted(text, into: app) } else if !text.isEmpty { $0.typeText(text) }
                })
        case .type(nil, let text, let clear):
            let app = try current()
            if clear { try emptyFocusedField(in: app, redacted: redactsText) }
            try type(text, into: app, redacted: redactsText)
            return nil
        case .key(let key):
            try current().typeText(key.text)
            return nil
        case .hideKeyboard:
            try hideKeyboard()
            return nil
        case .accessibilityAction(let query, let name):
            return try performing(name, on: query, in: elementTree)
        case .adjust(let query, let adjustment):
            return try adjusting(query, to: adjustment, in: elementTree)
        case .swipe(let direction, let selector):
            let app = try current()
            let element = try selector.map { try ElementFinder(app: app).existing(located(ElementQuery($0))) } ?? app
            element.swipe(direction)
            return nil
        case .scrollTo(let selector, let direction, let maxSwipes):
            return try scrolling(to: selector, direction: direction, maxSwipes: maxSwipes)
        case .tapAt(let point, let space):
            let touches = try synthesizer()
            try touches.tap(at: touches.normalized(point, space: space), in: try current().frame)
            return nil
        case .elementAt(let point, let space):
            let target = try synthesizer().appPoint(point, space: space)
            let path = try snapshot().path(to: target)
            return .elementsAt(path, hittable: ElementFinder(app: try current()).hittable(path.last))
        case .drag(let drag):
            try synthesizer().drag(drag)
            return nil
        case .gesture(let gesture):
            try synthesizer().play(gesture)
            return .gesture(fingers: gesture.touches.count, seconds: gesture.seconds)
        case .pause(let seconds):
            Thread.sleep(forTimeInterval: seconds)
            return nil
        case .waitStable(let quiet, let timeout):
            let started = Date()
            if let unsettled = try settle(quiet: quiet, timeout: timeout).unsettled {
                throw RunnerError(
                    unsettled.activityIndicator
                        ? "an activity indicator still showed after \(timeout) s"
                        : "the screen still changed after \(timeout) s")
            }
            return .stable(seconds: Date().timeIntervalSince(started))
        case .orientation(let orientation):
            XCUIDevice.shared.orientation = orientation.device
            return nil
        case .location, .locationRoute, .clearLocation, .install, .uninstall, .resetApp, .permission, .push,
            .statusBar, .clipboard, .biometric, .resetKeychain, .addMedia, .contentSize, .increaseContrast,
            .networkRecording, .har, .clock, .deviceState, .see, .find, .compare, .assertScreen, .assertLayout,
            .waitScreen, .runPlan:
            throw RunnerError("\(command.action) runs on the Mac, not in the runner")
        case .button(let button):
            try system.press(button)
            return nil
        case .alert(let button, let timeout):
            if let alert = try system.answerAlert(button, timeout: timeout, in: app?.app) { return .element(alert) }
            let hint = try appButton(labelled: button).map {
                ". The app shows \(CompactTree.line($0)) outside an alert: tap it instead"
            }
            throw RunnerError("no alert within \(timeout) s\(hint ?? "")")
        case .openURL(let url):
            system.open(url)
            // On an iPad, the system reports SpringBoard in front beside the app the URL opened.
            let front = try frontAppNames()
            let apps = front.filter { $0 != Output.springBoardName }
            return .text((apps.isEmpty ? front : apps).joined(separator: "\n"))
        case .siri(let text):
            system.ask(text)
            return nil
        case .appearance(let appearance):
            system.set(appearance)
            return nil
        case .show(let surface):
            try system.show(surface)
            return nil
        case .screenshot:
            let image = try screen.capture(.png)
            return .artifact(
                Artifact(
                    fileExtension: "png",
                    data: try OrientationTag.png(image.data, orientation: image.orientation.exifOrientation),
                    scale: screen.scale))
        case .describe:
            return .artifact(Artifact(fileExtension: "txt", data: Data(try current().debugDescription.utf8)))
        case .tree(let maxDepth, let actions):
            let snapshot = try capture(maxDepth: maxDepth)
            return .tree(actions ? try withActions(snapshot.tree, of: snapshot.elements) : snapshot.tree)
        case .audit:
            try current().performAccessibilityAudit()
            return nil
        }
    }

    /// Makes bundleIdentifier the app later commands act on.
    @discardableResult
    private func use(_ bundleIdentifier: String) -> XCUIApplication {
        if let app, app.bundleIdentifier == bundleIdentifier { return app.app }
        touches = nil
        let created = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app = (bundleIdentifier, created)
        last = nil
        lastEntries = nil
        return created
    }

    private func current() throws -> XCUIApplication {
        guard let app else { throw RunnerError("no app yet: start with launch, activate or target") }
        return app.app
    }

    private func type(_ text: String, into app: XCUIApplication, redacted: Bool) throws {
        if redacted { try typeRedacted(text, into: app) } else if !text.isEmpty { app.typeText(text) }
    }

    /// XCTest's typeText checks focus before it types. The redacted event
    /// does not, and without focus it types nowhere and succeeds.
    private func typeRedacted(_ text: String, into app: XCUIApplication) throws {
        try MCEventSynthesis.silenceDebugLog()
        _ = try focusedElement(in: app)
        try MCEventSynthesis.synthesizeRedactedText(
            text, interfaceOrientation: try MCEventSynthesis.interfaceOrientation(of: app).intValue)
    }

    /// The wait covers a keyboard that is still coming up after a tap. It
    /// takes 1 s on a device even when the element exists, so a check
    /// that it exists comes first.
    private func focusedElement(in app: XCUIApplication) throws -> XCUIElement {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true"))
            .firstMatch
        guard focused.exists || focused.waitForExistence(timeout: 2) else {
            throw RunnerError("no element has keyboard focus to type into")
        }
        return focused
    }

    /// Command-A selects the whole text wherever the tap left the cursor.
    /// Command-Down Arrow, which would move the cursor to the end for
    /// deletes, does nothing in a SwiftUI TextField. The keys go even to a
    /// field that reads as empty, since its text may equal its placeholder.
    private func emptyFocusedField(in app: XCUIApplication, redacted: Bool) throws {
        // The field may already hold the secret, such as from an earlier run, and XCTest logs the value it reads.
        if redacted { try MCEventSynthesis.silenceDebugLog() }
        let field = try focusedElement(in: app)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        let left = Self.text(of: field)
        guard left.isEmpty else {
            throw RunnerError("the field still holds \"\(left)\" after Select All and delete")
        }
    }

    /// An empty field's value is its placeholder.
    private static func text(of field: XCUIElement) -> String {
        let value = field.value as? String ?? ""
        return value == field.placeholderValue ? "" : value
    }

    /// Taps the keyboard's hide key at its centre. A tap elsewhere can
    /// press a control, return can submit a form, and a swipe hides the
    /// keyboard only where the app dismisses it on scroll.
    private func hideKeyboard() throws {
        var tree = try snapshot()
        guard let keyboard = tree.keyboard else { return }
        func keys() -> String { keyboard.namedKeys.map(CompactTree.line).joined(separator: "; ") }
        guard let key = keyboard.hideKey else {
            throw RunnerError(
                "the keyboard has no key labelled \"\(ElementNode.hideKeyboardLabel)\". An iPhone keyboard has none, and the label is matched in English. Its keys: \(keys())"
            )
        }
        let touches = try synthesizer()
        guard let centre = touches.centre(of: key.frame, in: tree.frame) else {
            throw RunnerError("the keyboard's hide key lies outside the app: \(CompactTree.line(key))")
        }
        try touches.tap(at: centre, in: tree.frame.cgRect)
        let deadline = Date().addingTimeInterval(Self.keyboardHideWait)
        while tree.keyboard != nil {
            guard Date() < deadline else {
                throw RunnerError(
                    "the keyboard still shows \(Int(Self.keyboardHideWait)) s after a tap on its hide key. Its keys: \(keys())"
                )
            }
            Thread.sleep(forTimeInterval: 0.1)
            tree = try snapshot()
        }
    }

    /// Performs the custom action named name on the selector's element, once
    /// a snapshot shows the element within the query's timeout. The action
    /// needs no point on the screen, so neither another element over the
    /// element nor the keyboard stops it.
    private func performing(_ name: String, on query: ElementQuery, in snapshot: Snapshot?) throws -> Output {
        let deadline = Date().addingTimeInterval(query.timeout)
        var shown = try snapshot ?? timedCapture()
        while true {
            if let node = query.selector.match(in: shown.tree), let path = shown.tree.indexPath(to: node) {
                if query.selector.ref != nil { resolvedSelector = ElementSelector(findingAgain: node, in: shown.tree) }
                let element = shown.elements.descendant(at: path)
                let actions = try MCEventSynthesis.customActions(ofElement: element)
                guard let action = actions.first(where: { $0.name == name }) else {
                    let line = CompactTree.line(node)
                    throw RunnerError(
                        actions.isEmpty
                            ? "\(line) has no accessibility actions"
                            : "\(line) has no accessibility action "
                                + CompactTree.quoted(name, shortening: false) + ". Its actions: "
                                + CompactTree.actionList(actions.map(\.name)))
                }
                let app = try current()
                try MCEventSynthesis.waitForIdle(of: app, preEvent: true)
                try MCEventSynthesis.perform(action, onElement: element)
                try MCEventSynthesis.waitForIdle(of: app, preEvent: false)
                return .element(ElementSnapshot(node))
            }
            guard Date() < deadline else {
                throw RunnerError("no element \(query.selector.description) within \(query.timeout) s")
            }
            Thread.sleep(forTimeInterval: Self.obstacleRetryWait)
            shown = try timedCapture()
        }
    }

    /// Scrolls the selector's picker wheel to a value, or slides its slider
    /// to a position, once a full snapshot shows the element within the
    /// query's timeout. XCTest scrolls the wheel and reads the slider's
    /// position on the element its own query finds, by the selector that
    /// finds the snapshot's element again: a picker wheel has no identifier
    /// or label, so its index among the wheels. XCTest fails the wheel when
    /// no row shows the value: a wheel's value can differ from its rows'
    /// text, as Clock's "7 o’clock" for the row 7. A read of the slider
    /// decides its result.
    private func adjusting(_ query: ElementQuery, to adjustment: Adjustment, in snapshot: Snapshot?) throws -> Output {
        let deadline = Date().addingTimeInterval(query.timeout)
        // A snapshot that checks only the target may hold other elements
        // that changed since, and the index of the target's type counts them.
        var shown = try snapshot.flatMap { $0.checksTarget ? nil : $0 } ?? timedCapture()
        while true {
            if let node = query.selector.match(in: shown.tree), let path = shown.tree.indexPath(to: node) {
                let selector = ElementSelector(findingAgainByType: node, in: shown.tree)
                if query.selector.ref != nil { resolvedSelector = selector }
                guard let selector else {
                    throw RunnerError("\(CompactTree.line(node)) is not in the snapshot it came from")
                }
                return try adjust(node, at: path, in: shown, by: selector, to: adjustment)
            }
            guard Date() < deadline else {
                throw RunnerError("no element \(query.selector.description) within \(query.timeout) s")
            }
            Thread.sleep(forTimeInterval: Self.obstacleRetryWait)
            shown = try timedCapture()
        }
    }

    /// A slider position to two decimals, as an error shows it.
    private static func rounded(_ position: Double) -> Double { (position * 100).rounded() / 100 }

    /// Slides the slider's thumb toward position until it ends within
    /// sliderTolerance, at most sliderSlides times. Each slide moves the
    /// finger as far as the position is off, less the overshoot of the slide
    /// before. XCTest reads the slider's position, and the slider reports
    /// its track in the app's points, as the tree's frames are.
    private func slide(
        _ element: XCUIElement, of node: ElementNode, at accessibilityElement: any XCUIElementSnapshot,
        in appFrame: CGRect, to position: Double
    ) throws {
        let ends = try MCEventSynthesis.sliderTrack(ofElement: accessibilityElement)
        let track = SliderTrack(
            minimum: Point(x: ends.minimum.x, y: ends.minimum.y), maximum: Point(x: ends.maximum.x, y: ends.maximum.y),
            thickness: min(node.frame.width, node.frame.height))
        guard track.length >= 1 else {
            throw RunnerError("\(CompactTree.line(node)) reports a track of \(track.length) points")
        }
        let touches = try synthesizer()
        var reached = Double(element.normalizedSliderPosition)
        var overshoot = Self.sliderOvershoot
        var slides: [Double] = []
        while abs(reached - position) > Self.sliderTolerance {
            guard slides.count < Self.sliderSlides else {
                let value = try reread(accessibilityElement)?.value
                throw RunnerError(
                    "\(CompactTree.line(node)) reached position \(Self.rounded(reached))"
                        + (value.map { ", value \(CompactTree.quoted($0, shortening: false))," } ?? "")
                        + " not \(Self.rounded(position)). Its slides ended at "
                        + slides.map { "\(Self.rounded($0))" }.joined(separator: ", "))
            }
            let direction: Double = position > reached ? 1 : -1
            let points = (position - reached) * track.length - overshoot * direction
            let path = track.fingerPath(from: reached, toward: position, moving: points, lead: Self.sliderLead)
            try touches.slide(
                through: path.map { CGPoint(x: $0.x, y: $0.y) }, in: appFrame, speed: Self.sliderSpeed)
            acted = true
            let before = reached
            reached = Double(element.normalizedSliderPosition)
            slides.append(reached)
            overshoot = ((reached - before) * track.length - points) * direction
        }
    }

    private func adjust(
        _ node: ElementNode, at path: [Int], in snapshot: Snapshot, by selector: ElementSelector,
        to adjustment: Adjustment
    ) throws -> Output {
        let line = CompactTree.line(node)
        let element = ElementFinder(app: try current()).element(selector)
        let accessibilityElement = snapshot.elements.descendant(at: path)
        switch adjustment {
        case .value(let value):
            guard node.type == ElementTypeName.pickerWheel.rawValue else {
                throw RunnerError("adjust with value sets a pickerWheel, and \(line) is not one")
            }
            let recorded = issues.count
            acted = true
            element.adjust(toPickerWheelValue: value)
            if issues.count > recorded {
                let reached = try reread(accessibilityElement)?.value
                throw RunnerError(
                    "\(line) reached \(reached.map { CompactTree.quoted($0, shortening: false) } ?? "no value"), "
                        + "not \(CompactTree.quoted(value, shortening: false))")
            }
        case .position(let position):
            guard node.type == ElementTypeName.slider.rawValue else {
                throw RunnerError("adjust with position sets a slider, and \(line) is not one")
            }
            try slide(element, of: node, at: accessibilityElement, in: snapshot.tree.frame.cgRect, to: position)
        }
        guard var after = try reread(accessibilityElement) else {
            throw RunnerError("\(line) cannot be read after adjust")
        }
        after.ref = node.ref
        return .element(ElementSnapshot(after))
    }

    /// The tree with each element's custom action names, read from the app
    /// one element at a time, 2 to 3 ms each on an iPad Pro.
    private func withActions(_ node: ElementNode, of element: any XCUIElementSnapshot) throws -> ElementNode {
        var node = node
        let names: [String]
        do {
            names = try MCEventSynthesis.customActions(ofElement: element).map(\.name)
        } catch let error where Self.isInvalidElement(error) {
            // The element left the screen after the snapshot.
            names = []
        }
        node.actions = names.isEmpty ? nil : names
        node.children = try node.children.map { children in
            try zip(children, element.children).map { try withActions($0, of: $1) }
        }
        return node
    }

    private func synthesizer() throws -> TouchSynthesizer {
        if let touches { return touches }
        let touches = TouchSynthesizer(app: try current(), screen: screen) { [weak self] time in
            if self?.touchedAt == nil { self?.touchedAt = time }
        }
        self.touches = touches
        return touches
    }

    // MARK: - Refs

    /// The query with a ref replaced by what its element was last seen as:
    /// its type and identifier, or else its type and label, with its index
    /// when the last full snapshot holds it and others like it. It becomes
    /// the step's resolved selector.
    private func located(_ query: ElementQuery) throws -> ElementQuery {
        guard let ref = query.selector.ref else { return query }
        if let lastTree, let node = CompactTree.find(ref, in: lastTree),
            let selector = ElementSelector(findingAgain: node, in: lastTree)
        {
            resolvedSelector = selector
            return ElementQuery(selector, timeout: query.timeout)
        }
        guard let seen = refs.lastSeen(ref) else {
            throw RunnerError("no element \(ref): a ref comes from a tree in this session")
        }
        if let selector = ElementSelector(findingAgain: seen.type, identifier: seen.identifier, label: seen.label) {
            resolvedSelector = selector
            return ElementQuery(selector, timeout: query.timeout)
        }
        throw RunnerError("\(ref) (\(seen.type)) is not on the screen and has no identifier or label to find it by")
    }

    /// Reads snapshots until one meets the expectation, and fails at the
    /// query's timeout with what the last one showed.
    private func asserting(_ query: ElementQuery, _ expectation: ElementExpectation) throws -> Output {
        let deadline = Date().addingTimeInterval(query.timeout)
        let finder = ElementFinder(app: try current())
        while true {
            let tree = try snapshot()
            let failures = expectation.failures(of: query.selector, in: tree) { node in
                ElementSelector(findingAgain: node, in: tree).flatMap { selector in
                    let element = finder.element(selector)
                    return element.exists ? element.isHittable : nil
                }
            }
            let node = query.selector.match(in: tree)
            if query.selector.ref != nil, let node { resolvedSelector = ElementSelector(findingAgain: node, in: tree) }
            if failures.isEmpty {
                return .asserted(
                    count: query.selector.ref == nil ? query.selector.matches(in: tree).count : (node == nil ? 0 : 1),
                    element: node.map(ElementSnapshot.init))
            }
            guard Date() < deadline else {
                let within = query.timeout > 0 ? " within \(query.timeout) s" : ""
                throw RunnerError(
                    "assert \(query.selector.description)\(within): \(failures.joined(separator: "; "))")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Reads snapshots until one matches the template, and fails at timeout
    /// with the first line the last one did not match.
    private func asserting(_ template: TreeTemplate, timeout: Double) throws -> Output? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            _ = try snapshot()
            guard let line = template.firstUnmatchedLine(in: lastEntries ?? []) else { return nil }
            guard Date() < deadline else {
                let within = timeout > 0 ? " within \(timeout) s" : ""
                throw RunnerError("assertTree\(within): template line \(line.number) has no match: \(line.text)")
            }
            Thread.sleep(forTimeInterval: Self.obstacleRetryWait)
        }
    }

    /// Swipes the selector's within element, or the app, until a snapshot
    /// shows the selector's element. Fails after maxSwipes, or at a swipe
    /// after which the tree did not change: the end of the content.
    private func scrolling(to selector: ElementSelector, direction: SwipeDirection, maxSwipes: Int) throws -> Output {
        let app = try current()
        let swiped = try selector.within.map { try ElementFinder(app: app).existing(ElementQuery($0)) } ?? app
        var swipes = 0
        var previous: [CompactTree.Entry]?
        while true {
            let tree = try snapshot()
            if let node = selector.shownMatch(in: tree) {
                if selector.ref != nil { resolvedSelector = ElementSelector(findingAgain: node, in: tree) }
                return .element(ElementSnapshot(node))
            }
            let count = swipes == 1 ? "1 swipe" : "\(swipes) swipes"
            if swipes > 0, lastEntries == previous {
                throw RunnerError("no element \(selector.description) shows: the content ended after \(count)")
            }
            guard swipes < maxSwipes else {
                throw RunnerError("no element \(selector.description) shows after \(count)")
            }
            previous = lastEntries
            swiped.swipe(direction)
            swipes += 1
        }
    }

    /// Acts at the centre of the selector's element when snapshot, a fresh
    /// one, shows it inside the app, and otherwise on the element XCUITest
    /// finds, which waits for it and scrolls to it. XCUITest's query can miss
    /// an element the snapshot shows: on iOS 27 it types some SwiftUI buttons
    /// as other. Fails without acting when the keyboard covers the centre,
    /// where the tap would press a key. When another element covers the
    /// centre or the element is disabled, it takes snapshots until the query's
    /// timeout, and then fails without acting. A snapshot that only checks
    /// the target gives way to a full one when the tap might not reach it.
    /// A tap, doubleTap or press, tapping, acts on the element's tapTarget
    /// and records it as tapped.
    private func acting(
        on query: ElementQuery, in snapshot: Snapshot?, tapping: Bool = false,
        at point: (TouchSynthesizer, CGPoint, CGRect) throws -> Void, on element: (XCUIElement) throws -> Void
    ) throws -> Output {
        let touches = try synthesizer()
        let deadline = Date().addingTimeInterval(query.timeout)
        var snapshot = snapshot
        while let current = snapshot {
            let matched = query.selector.match(in: current.tree)
            let target = tapping ? matched?.tapTarget : matched
            guard let matched, let node = target,
                let centre = touches.centre(of: node.frame, in: current.tree.frame)
            else {
                guard current.checksTarget else { break }
                snapshot = try timedCapture()
                continue
            }
            let tree = current.tree
            if query.selector.ref != nil { resolvedSelector = ElementSelector(findingAgain: matched, in: tree) }
            if current.checksTarget {
                // The snapshot read only the matched element again, not the switch inside it. A
                // full one costs a Settings row nothing more: the hit test at its toggle finds an
                // element the snapshot lacks, so reaches fails for the toggle itself too.
                guard node == matched else {
                    snapshot = try timedCapture()
                    continue
                }
                let checking = Date()
                let reaches = try reaches(node, at: centre, in: current)
                lookupSeconds += Date().timeIntervalSince(checking)
                if reaches {
                    if tapping { tapped = node }
                    try point(touches, centre, tree.frame.cgRect)
                    return .element(ElementSnapshot(node))
                }
                snapshot = try timedCapture()
                continue
            }
            let name = [node.ref, node.type].compactMap { $0 }.joined(separator: " ")
            if let keyboard = tree.keyboard(covering: node.frame.center, apartFrom: node) {
                let keyboardName = keyboard.ref.map { "the keyboard \($0)" } ?? "the keyboard"
                throw RunnerError(
                    "the centre of \(name) is under \(keyboardName), so a tap would press a key: hide the "
                        + "keyboard with hideKeyboard or scroll the element above it first")
            }
            let checking = Date()
            guard let obstacle = try obstacle(to: node, at: centre, in: current) else {
                lookupSeconds += Date().timeIntervalSince(checking)
                if tapping { tapped = node }
                try point(touches, centre, tree.frame.cgRect)
                return .element(ElementSnapshot(node))
            }
            guard Date() < deadline else {
                let after = query.timeout > 0 ? " after \(query.timeout) s" : ""
                switch obstacle {
                case .disabled:
                    throw RunnerError("\(name) is disabled\(after)")
                case .covered(let line, let cover):
                    let hint = try cover.flatMap { try coverHint($0, in: current) }.map { ". \($0)" } ?? ""
                    throw RunnerError(
                        "the centre of \(name) is under \(line)\(after), which would take the tap\(hint)")
                }
            }
            Thread.sleep(forTimeInterval: Self.obstacleRetryWait)
            snapshot = try capture()
            lookupSeconds += Date().timeIntervalSince(checking)
        }
        let querying = Date()
        let found: XCUIElement
        do {
            defer { lookupSeconds += Date().timeIntervalSince(querying) }
            let tenths = (max(0, deadline.timeIntervalSince(querying)) * 10).rounded() / 10
            let remaining = ElementQuery(query.selector, timeout: tenths)
            let element = try ElementFinder(app: current()).existing(located(remaining))
            found = tapping ? Self.tapTarget(of: element) : element
        }
        try element(found)
        return .element(ElementFinder.snapshot(of: found))
    }

    /// The first button labelled label that the app in front shows, such as
    /// an in-app dialog's, which is no alert. Nil when the app is not in
    /// front or shows none.
    private func appButton(labelled label: String) throws -> ElementNode? {
        guard app?.app.state == .runningForeground else { return nil }
        let snapshot = try capture()
        return snapshot.tree.textsAndButtons(inside: snapshot.tree.frame).first {
            $0.type == ElementTypeName.button.rawValue && $0.label == label
        }
    }

    /// The query's counterpart of ElementNode.tapTarget.
    private static func tapTarget(of element: XCUIElement) -> XCUIElement {
        guard element.elementType == .switch else { return element }
        let switches = element.descendants(matching: .switch)
        return switches.count == 1 ? switches.element(boundBy: 0) : element
    }

    /// A full snapshot inside an action, which counts as lookup.
    private func timedCapture() throws -> Snapshot {
        let capturing = Date()
        defer { lookupSeconds += Date().timeIntervalSince(capturing) }
        return try capture()
    }

    /// Whether the hit test at centre finds node of a snapshot that checks
    /// it, or an element that takes node's tap, among the elements the
    /// snapshot holds. An element the snapshot lacks, such as a key of a
    /// keyboard that came up since, or a toast, might cover node.
    private func reaches(_ node: ElementNode, at centre: CGPoint, in snapshot: Snapshot) throws -> Bool {
        guard let chain = try hitChain(at: centre, in: snapshot) else { return false }
        return node.tapObstacle(hit: chain) == nil
    }

    /// The snapshot's nodes from its root down to the nearest one the hit
    /// test at centre finds. Nil when the snapshot lacks the element found,
    /// or with lookOutside, lacks its ancestors too.
    private func hitChain(
        at centre: CGPoint, in snapshot: Snapshot, lookOutside: Bool = false
    ) throws -> [ElementNode]? {
        let point = try synthesizer().screenPoint(centre, in: snapshot.tree.frame.cgRect)
        let hit = try MCEventSynthesis.hit(atScreenPoint: point, in: snapshot.elements, lookOutside: lookOutside)
        guard let path = hit.path else { return nil }
        guard let chain = snapshot.tree.nodes(along: path.map(\.intValue)) else {
            throw RunnerError("the hit test's path \(path) is not in the tree of the same snapshot")
        }
        return chain
    }

    /// What shows on the element that covers a tap, for the tap's error: the
    /// texts and buttons it holds, or else those inside its frame that a tap
    /// at their centre reaches. A transparent backdrop can be a leaf that the
    /// app lists beside its dialog, before or after the page behind it, so
    /// only the hit test tells the dialog from the page. FliteDeckPro's lock
    /// button in front of its backdrop answers the hit test with an element
    /// the snapshot lacks, which is placed through its parents. A window that
    /// covers the tap can hold the target's page, so its frame is hit-tested.
    private func coverHint(_ cover: ElementNode, in snapshot: Snapshot) throws -> String? {
        let held = cover.type == ElementTypeName.window.rawValue ? [] : cover.heldTextsAndButtons
        guard held.isEmpty else { return ElementNode.coverHint(held, held: true) }
        let touches = try synthesizer()
        var front: [ElementNode] = []
        for candidate in snapshot.tree.textsAndButtons(inside: cover.frame) where candidate != cover {
            guard front.count < ElementNode.coverContents else { break }
            guard let centre = touches.centre(of: candidate.frame, in: snapshot.tree.frame),
                let chain = try hitChain(at: centre, in: snapshot, lookOutside: true),
                candidate.isReached(by: chain)
            else { continue }
            front.append(candidate)
        }
        return ElementNode.coverHint(front, held: false)
    }

    private enum Obstacle {
        case disabled
        /// Another element at the centre, as its tree line, and the tree's
        /// node of it when the tree holds it.
        case covered(String, ElementNode?)
    }

    /// What keeps a tap at centre, a fraction of the app's frame, from
    /// reaching node, by the accessibility hit test at centre.
    private func obstacle(to node: ElementNode, at centre: CGPoint, in snapshot: Snapshot) throws -> Obstacle? {
        let point = try synthesizer().screenPoint(centre, in: snapshot.tree.frame.cgRect)
        let hit = try MCEventSynthesis.hit(atScreenPoint: point, in: snapshot.elements, lookOutside: true)
        let outside = hit.element.map { CompactTree.line(ElementFinder.node(of: $0, depth: 0, maxDepth: 0)) }
        guard let path = hit.path else {
            let line = outside ?? "an element"
            return .covered(hit.inAnotherApp ? "another app's \(line)" : "\(line) outside the app's tree", nil)
        }
        guard let chain = snapshot.tree.nodes(along: path.map(\.intValue)) else {
            throw RunnerError("the hit test's path \(path) is not in the tree of the same snapshot")
        }
        switch node.tapObstacle(hit: chain) {
        case nil: return nil
        case .disabled: return .disabled
        case .covered(let nearest):
            return .covered(
                outside.map { "\($0) in \(CompactTree.line(nearest))" } ?? CompactTree.line(nearest), nearest)
        }
    }
}

extension Command {
    /// Whether the command queries the current app's elements or frame,
    /// which needs the app in front.
    var readsApp: Bool {
        switch self {
        case .wait, .waitGone, .exists, .assert, .assertTree, .tap, .doubleTap, .press, .type, .key, .hideKeyboard,
            .accessibilityAction, .adjust, .swipe, .scrollTo, .tapAt, .elementAt, .drag, .gesture, .waitStable,
            .describe, .tree, .audit:
            true
        case .launch, .activate, .target, .terminate, .forceClose, .idleWaits, .pause, .orientation, .location,
            .locationRoute,
            .clearLocation, .install, .uninstall, .resetApp, .permission, .push, .statusBar, .clipboard, .biometric,
            .resetKeychain, .addMedia, .contentSize, .increaseContrast, .networkRecording, .har, .clock, .deviceState,
            .see, .find,
            .compare, .assertScreen, .assertLayout, .waitScreen, .runPlan, .button, .alert, .openURL, .siri,
            .appearance, .show,
            .screenshot:
            false
        }
    }

    /// The element an action on an element acts on.
    var elementQuery: ElementQuery? {
        switch self {
        case .tap(let query), .doubleTap(let query), .press(let query, _), .type(let query?, _, _),
            .accessibilityAction(let query, _), .adjust(let query, _):
            query
        default: nil
        }
    }

    /// Whether the command runs after the app exited on its own: a launch,
    /// terminate or forceClose restarts or ends it anyway, an activate brings
    /// forward the app that was relaunched or starts it again, a target only
    /// names it, and the system's buttons, URLs, Siri, appearance and
    /// surfaces do not need it.
    var mayFollowExit: Bool {
        switch self {
        case .launch, .activate, .terminate, .forceClose, .target, .button, .openURL, .siri, .appearance, .show: true
        default: false
        }
    }
}

extension AppState {
    init(_ state: XCUIApplication.State) {
        switch state {
        case .notRunning: self = .notRunning
        case .runningBackgroundSuspended: self = .runningBackgroundSuspended
        case .runningBackground: self = .runningBackground
        case .runningForeground: self = .runningForeground
        default: self = .unknown
        }
    }
}

extension ElementSnapshot {
    /// The element as a snapshot holds it, untested for hits.
    init(_ node: ElementNode) {
        self.init(
            exists: true, hittable: nil, type: node.type, identifier: node.identifier, label: node.label,
            value: node.value, enabled: node.enabled, selected: node.selected, frame: node.frame, ref: node.ref)
    }
}

extension XCUIElementSnapshot {
    /// The element down the child indices of path from this one.
    func descendant(at path: [Int]) -> any XCUIElementSnapshot {
        path.reduce(self as any XCUIElementSnapshot) { $0.children[$1] }
    }
}

extension XCUIElement {
    func swipe(_ direction: SwipeDirection) {
        switch direction {
        case .up: swipeUp()
        case .down: swipeDown()
        case .left: swipeLeft()
        case .right: swipeRight()
        }
    }
}

extension DeviceOrientation {
    var device: UIDeviceOrientation {
        switch self {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .faceUp: .faceUp
        case .faceDown: .faceDown
        }
    }
}

/// XCTest issues reported while a step runs: an action that failed. XCTest
/// reports them through record(_:), which is not main-actor isolated.
final class IssueLog: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String]?

    func begin() { lock.withLock { messages = [] } }

    /// The running step's issues so far.
    var count: Int { lock.withLock { messages?.count ?? 0 } }

    func end() -> [String] {
        lock.withLock {
            defer { messages = nil }
            return messages ?? []
        }
    }

    /// Keeps message for the running step. False when no step runs.
    func take(_ message: String) -> Bool {
        lock.withLock {
            guard messages != nil else { return false }
            messages?.append(message)
            return true
        }
    }
}

extension KeyName {
    /// The text that types the key on the software keyboard.
    var text: String {
        switch self {
        case .return: "\n"
        case .delete: XCUIKeyboardKey.delete.rawValue
        case .tab: "\t"
        case .space: " "
        }
    }
}
