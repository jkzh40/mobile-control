import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision

/// Plays steps in a session in order: location and screen steps on the Mac,
/// the others on the runner. It writes the files steps return into one directory, named
/// in step order, adds the app's crash report, new log errors and new
/// console lines to each result, and appends each step to the session's
/// journal. A launch with console starts the app from the Mac, attached to
/// its console, and the runner activates it.
public struct StepRunner: Sendable {
    public let session: SessionRecord
    public let store: SessionStore
    public let artifacts: URL
    public let standIns: StandInLibraries

    public init(session: SessionRecord, store: SessionStore, artifacts: URL, standIns: StandInLibraries) {
        self.session = session
        self.store = store
        self.artifacts = artifacts
        self.standIns = standIns
    }

    /// The results of the steps up to and including the first failed one,
    /// then of every finally step. A step's file is written as
    /// `NN-<id>.<extension>`, NN its position among the steps after the
    /// prologue, as default ids count, and 00 in the prologue. Its result
    /// carries the path. The journal names the steps' run by the time it
    /// started, and records each step as written, before its variables are
    /// filled. Throws before any step plays when the run has a secret and
    /// a console could write its value to a file. stepEnded takes each
    /// step's span once its result is complete.
    public func run(_ planned: PlanRun, stepEnded: (StepSpan) -> Void = { _ in }) throws -> (
        results: [StepResult], finally: [StepResult]
    ) {
        precondition(planned.devices.isEmpty, "a run with devices plays through StepRunner.run(_:on:)")
        let player = try player(planned, run: Timestamp.directoryName(Date()), device: nil)
        var playing: Int?
        var started = Date()
        let played = try planned.play(
            attempt: { index, step in
                if playing != index {
                    playing = index
                    started = Date()
                }
                return try player.attempt(index, step)
            },
            finish: { index, step, result in
                let finished = try player.finish(index, step, result)
                stepEnded(
                    StepSpan(
                        id: finished.id, action: finished.action, status: finished.status, prologue: step.isPrologue,
                        started: started, ended: Date()))
                return finished
            })
        try player.save()
        return played
    }

    /// Plays a run with devices: each step on the runner of the device it
    /// names, after the step before it, whatever that step's device. The
    /// runners share the files' names and the run's name. Each session's
    /// journal records its own steps, each with its device's name and the
    /// journal of every device, so that an export of the run from either
    /// rebuilds the whole plan. runners has a runner for each of the run's
    /// devices. The finally steps play on their devices, as play says, also
    /// after one device's runner broke.
    public static func run(_ planned: PlanRun, on runners: [String: StepRunner]) throws -> (
        results: [StepResult], finally: [StepResult]
    ) {
        precondition(Set(runners.keys) == Set(planned.devices.keys), "a runner for each of the run's devices")
        let run = Timestamp.directoryName(Date())
        let devices = Dictionary(
            uniqueKeysWithValues: planned.devices.compactMap { name, device in
                runners[name].map {
                    (name, JournalEntry.RunDevice(device: device, journal: $0.session.journal.file.path))
                }
            })
        var players: [String: Player] = [:]
        for (name, runner) in runners {
            players[name] = try runner.player(planned, run: run, device: name, devices: devices)
        }
        func player(_ step: Step) -> Player {
            guard let device = step.device, let player = players[device] else {
                preconditionFailure("\(step.id ?? step.command.action) names no device of the run")
            }
            return player
        }
        let played = try planned.play(
            attempt: { try player($1).attempt($0, $1) }, finish: { try player($1).finish($0, $1, $2) })
        for player in players.values { try player.save() }
        return played
    }

    /// One session's part of a run: how it plays a step, and how it finishes
    /// the step's result. save stores the session once the run ends.
    private struct Player {
        let attempt: (_ index: Int, Step) throws -> StepResult
        let finish: (_ index: Int, Step, StepResult) throws -> StepResult
        let save: () throws -> Void
    }

    /// The player of the steps of planned that name device, nil when the
    /// run has no devices. Its journal entries carry device and devices.
    private func player(
        _ planned: PlanRun, run: String, device: String?, devices: [String: JournalEntry.RunDevice]? = nil
    ) throws -> Player {
        let written = planned.steps + planned.finally
        let endedFirst = try Self.checkConsoles(
            planned, written: written.filter { $0.device == device }, session: session)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        let filled = written.map { step in Result { try Self.prepared(step, planned: planned) } }
        let names = Self.fileNames(written)
        var session = self.session
        if let endedFirst { AppConsole.stop(endedFirst, session: &session) }
        var app: String?
        func attempt(_ index: Int, _ written: Step) throws -> StepResult {
            let step: Step
            switch filled[index] {
            case .success(let filled): step = filled
            case .failure(let error):
                return StepResult(
                    id: written.id ?? written.command.action, action: written.command.action, status: .failed,
                    seconds: 0, error: "\(error)", output: nil)
            }
            app = step.command.bundleIdentifier ?? app
            guard step.measures || (planned.measures && Step.measureActions.contains(step.command.action)) else {
                return try play(index, step)
            }
            return try measured(step, session: session) { try play(index, step) }
        }
        func play(_ index: Int, _ step: Step) throws -> StepResult {
            var step = step
            if let missing = try Self.missingApp(step, session: &session) { return missing }
            if let app {
                Self.bestEffort("start \(app)'s log") { try AppLog.ensureStream(app, session: &session) }
            }
            if !step.command.needsSession {
                return Self.onDevice(step, on: session.device) { session.installedApps[$0] = nil }
            }
            switch step.command {
            case .launch(var launch):
                AppConsole.stop(launch.bundleIdentifier, session: &session)
                do {
                    launch = try standIns.launching(launch, on: session.device)
                } catch {
                    return StepResult(
                        id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
                        error: error.localizedDescription, output: nil)
                }
                step.command = .launch(launch)
                if launch.console, let failed = try startConsole(step, launch, session: &session) { return failed }
            case .terminate, .forceClose:
                if let app { AppConsole.stop(app, session: &session) }
            default: break
            }
            if step.command.runsOnHost {
                return screen(step, session: session, name: names[index], planned: planned)
            }
            guard let screenshot = step.screenshot else {
                return try runner(step, redactsText: planned.typesSecret(step))
            }
            let checking = Date()
            var result =
                try staleScreen(step, seenIn: screenshot, name: names[index], planned: planned)
                ?? runner(step, redactsText: planned.typesSecret(step))
            // The step's own time in the runner and on the way is not the check's.
            var timing = result.timing ?? StepTiming()
            timing.check = Date().timeIntervalSince(checking) - result.seconds - (timing.transport ?? 0)
            result.timing = timing
            return result
        }
        func finish(_ index: Int, _ written: Step, _ result: StepResult) throws -> StepResult {
            var result = result
            result.touchedAt = nil
            let name = names[index]
            if result.status == .failed, case .success(let step) = filled[index], let mode = step.failureContext,
                mode != .none, step.command.looksAtApp, result.appState == .runningForeground,
                result.appExited != true
            {
                // The tree does not describe what a screen selector looks for.
                let screenSelector = step.command.selector?.screen != nil
                let reading = Date()
                result.context = context(
                    screenSelector ? .screenshot : mode, after: step, name: name, planned: planned)
                result.timing = result.timing ?? StepTiming()
                result.timing?.context = Date().timeIntervalSince(reading)
            }
            result = try Self.writingFile(of: result, as: name, into: artifacts) { try hidingSecrets($0, of: planned) }
            if let pixels = result.pixels { result.pixels = try writing(pixels, name: name, planned: planned) }
            if planned.capturesEachStep, !written.isPrologue { capture(after: result.id, name: name, planned: planned) }
            var logErrors: [LogLine] = []
            if let app {
                let diagnosing = Date()
                logErrors = diagnose(&result, app: app, session: &session)
                result.timing = result.timing ?? StepTiming()
                result.timing?.diagnostics = Date().timeIntervalSince(diagnosing)
            }
            result.device = device
            result = try planned.redacting(result)
            for index in logErrors.indices { logErrors[index].message = planned.redacting(logErrors[index].message) }
            try session.journal.append(
                .step(
                    written, result: result, run: run, bundleIdentifier: app,
                    log: app.map { AppLog.file($0, session: session) },
                    logOffset: app.flatMap { session.logOffsets[$0] }, logErrors: logErrors,
                    secrets: planned.secretValues.map(\.name), device: device, devices: devices))
            return result
        }
        return Player(attempt: attempt, finish: finish, save: { try store.save(session) })
    }

    /// The step as it plays: its variables filled, and an assertTree's
    /// template read from its file.
    static func prepared(_ step: Step, planned: PlanRun) throws -> Step {
        var filled: Step
        do {
            filled = try planned.playing(step)
        } catch {
            throw MobileControlError.message("cannot fill the step's variables: \(error)")
        }
        guard case .assertTree(.path(let path), let timeout) = filled.command else { return filled }
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw MobileControlError.message("cannot read the template from \(path): \(error.localizedDescription)")
        }
        do {
            filled.command = .assertTree(.template(try TreeTemplate(text)), timeout: timeout)
        } catch let error as CommandError {
            throw MobileControlError.message("\(path): \(error.message)")
        }
        return filled
    }

    /// The result of play, a step that touches the screen, with the
    /// screen's response to the touch from the frames that the session
    /// streams meanwhile. A step that asks to be measured fails when its
    /// touch went through XCTest, which the runner does not stamp. One that
    /// --measure marks is then left unmeasured.
    private func measured(_ step: Step, session: SessionRecord, _ play: () throws -> StepResult) throws
        -> StepResult
    {
        func failing(_ result: StepResult, _ error: String) -> StepResult {
            var result = result
            result.status = .failed
            result.error = error
            result.performed = true
            return result
        }
        let meter: ResponseMeter
        do {
            meter = try ResponseMeter(session: session)
        } catch {
            return StepResult(
                id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
                error: "cannot measure the step: \(error.localizedDescription)", output: nil)
        }
        var result = try play()
        guard result.status == .ok else {
            meter.stop()
            return result
        }
        guard let touched = result.touchedAt else {
            meter.stop()
            guard step.measures else { return result }
            return failing(
                result,
                "the step's touch went through XCTest, which the runner does not stamp, so its response is not measured"
            )
        }
        do {
            result.measurement = try meter.measure(touchedAt: touched)
        } catch {
            return failing(result, "the step ran, but its response cannot be measured: \(error.localizedDescription)")
        }
        if let maximum = step.maximumResponse, let failure = result.measurement?.failure(maximumResponse: maximum) {
            return failing(result, failure)
        }
        return result
    }

    /// Ends the app's running process through the runner, then launches it
    /// from the Mac attached to its console. The step itself then activates
    /// the new process on the runner. The failed result of the step when the
    /// runner cannot end the process, or the app does not start: an
    /// activate of a running process from before would attach to it, and
    /// one of no process would launch it without the console.
    private func startConsole(_ step: Step, _ launch: Launch, session: inout SessionRecord) throws -> StepResult? {
        for command in [Command.target(bundleIdentifier: launch.bundleIdentifier), .terminate] {
            let result = try runner(Step(command))
            guard result.status == .ok else {
                return StepResult(
                    id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
                    error:
                        "cannot end \(launch.bundleIdentifier) before its console launch: \(result.error ?? "no error")",
                    output: nil, appState: result.appState)
            }
        }
        do {
            try AppConsole.start(launch, session: &session)
        } catch let error as ConsoleLaunchFailed {
            return StepResult(
                id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
                error: error.localizedDescription, output: nil)
        }
        return nil
    }

    /// Throws when the run has a secret and one of its steps launches an
    /// app with its console, or a console of an earlier launch still runs.
    /// A console file is written as the app prints, so it cannot hide a value.
    /// The run's first step on the session may launch an app without console,
    /// which ends that app's console: the app is returned, and the run ends
    /// its console before any step plays, so that no step fails before then.
    static func checkConsoles(_ planned: PlanRun, written: [Step], session: SessionRecord) throws -> String? {
        guard let secret = planned.secretValues.first?.name else { return nil }
        if let step = written.first(where: {
            if case .launch(let launch) = $0.command { launch.console } else { false }
        }) {
            throw MobileControlError.message(
                "\(step.id ?? step.command.action) launches with console, whose file cannot hide the value of the "
                    + "secret \(secret): launch without console, or run without the secret")
        }
        var endedFirst: String?
        if let first = written.first(where: { $0.command.needsSession }),
            case .launch(let launch) = (try? planned.playing(first))?.command
        {
            endedFirst = launch.bundleIdentifier
        }
        if let app = AppConsole.running(in: session).first(where: { $0 != endedFirst }) {
            throw MobileControlError.message(
                "\(app)'s console runs, and its file cannot hide the value of the secret \(secret): "
                    + "launch the app without console as the run's first step, or end the console in an earlier run")
        }
        return endedFirst
    }

    private func runner(_ step: Step, redactsText: Bool = false) throws -> StepResult {
        let sent = Date()
        let response = try session.client.send(
            .step(step, redactsText: redactsText), timeout: Self.timeout(for: step.command))
        guard case .result(var result) = response else {
            throw MobileControlError.message("the runner answered \(response) to a step")
        }
        result.timing = result.timing ?? StepTiming()
        result.timing?.transport = max(0, Date().timeIntervalSince(sent) - result.seconds)
        return result
    }

    /// The failed result of a step whose screenshot, at path, differs from the
    /// screen now where the step's fingers press, so that the step does not
    /// act on what moved. Nil when the screen still shows the same there.
    /// The screen now is written as the step's file with a `-now` suffix.
    private func staleScreen(_ step: Step, seenIn path: String, name: String, planned: PlanRun) throws
        -> StepResult?
    {
        func failed(_ error: String, appState: AppState? = nil) -> StepResult {
            StepResult(
                id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
                error: error, output: nil, appState: appState)
        }
        let before: CGImage
        do {
            before = try ScreenImage.upright(at: URL(fileURLWithPath: path))
        } catch {
            return failed("cannot read the screenshot \(path): \(error.localizedDescription)")
        }
        let capture = try runner(Step(.screenshot))
        guard capture.status == .ok, case .artifact(let captured)? = capture.output, captured.data != nil else {
            return failed(
                "cannot capture the screen to compare with \(path): \(capture.error ?? "no image")",
                appState: capture.appState)
        }
        let artifact: Artifact
        let now: CGImage
        do {
            artifact = try hidingSecrets(captured, of: planned)
            now = try ScreenImage.upright(artifact.data ?? Data())
        } catch {
            return failed(
                "cannot compare the screen with \(path): \(error.localizedDescription)", appState: capture.appState)
        }
        let reason: String
        if !PatchComparator.sameShape(before, now) {
            reason = "the screen's shape differs from \(path): the device turned, or the screenshot is cropped"
        } else if let change = ScreenFreshness.change(
            of: step.command, before: before, now: now, scale: artifact.scale ?? 1)
        {
            let point = change.touch.point
            reason = String(
                format: "the screen changed at %g,%g in %@ since %@ (a grey difference of %.0f)", point.x, point.y,
                change.touch.space.rawValue, path, change.difference)
        } else {
            return nil
        }
        let file = artifacts.appending(path: "\(name)-now.\(artifact.fileExtension)")
        try artifact.data?.write(to: file)
        return failed(
            "\(reason), so the step did not act: read the coordinates again from the screen now, \(file.path)",
            appState: capture.appState)
    }

    /// The screen after step failed: the interactive tree, or a screenshot
    /// named name with a suffix when mode asks for one or the tree shows
    /// nothing. Nil when the runner cannot read it, which the step's own
    /// error explains.
    private func context(_ mode: FailureContext, after step: Step, name: String, planned: PlanRun)
        -> FailureDetails?
    {
        do {
            if mode == .tree, case .tree(let tree)? = try runner(Step(.tree(maxDepth: nil))).output,
                let details = FailureDetails(tree: tree, selector: Self.nearbySelector(of: step.command, in: tree))
            {
                return details
            }
            guard case .artifact(let captured)? = try runner(Step(.screenshot)).output, captured.data != nil
            else { return nil }
            let artifact = try hidingSecrets(captured, of: planned)
            let file = artifacts.appending(path: "\(name)-context.\(artifact.fileExtension)")
            try artifact.data?.write(to: file)
            return FailureDetails(screenshot: file.path)
        } catch {
            note("cannot read the screen after \(step.id ?? step.command.action) failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// pixels with the region of its screen written as the step's file with
    /// a `-pixels` suffix, at a model's size. Without the file when the
    /// screen could show a secret.
    private func writing(_ pixels: PixelChange, name: String, planned: PlanRun) throws -> PixelChange {
        var pixels = pixels
        guard let screen = pixels.screen else { return pixels }
        pixels.screen = nil
        let shown: Artifact
        do {
            shown = try hidingSecrets(screen, of: planned)
        } catch let error as SecretsShow {
            note(error.localizedDescription)
            return pixels
        }
        guard let data = shown.data else { return pixels }
        let file = artifacts.appending(path: "\(name)-pixels.jpg")
        try ModelImage.jpeg(png: data, crop: pixels.region, scale: shown.scale ?? 1).write(to: file)
        pixels.image = file.path
        return pixels
    }

    /// Writes the screen after the step as a StepCapture named name and its
    /// suffix. The capture serves diff and does not decide the step: a
    /// screenshot that fails is noted and leaves no capture, and a tree that
    /// fails leaves the capture without one.
    private func capture(after id: String, name: String, planned: PlanRun) {
        let base = name + StepCapture.suffix
        do {
            let shot = try runner(Step(.screenshot))
            guard shot.status == .ok, case .artifact(let captured)? = shot.output, captured.data != nil else {
                throw MobileControlError.message(shot.error ?? "no image")
            }
            let artifact = try hidingSecrets(captured, of: planned)
            let screenshot = "\(base).\(artifact.fileExtension)"
            try artifact.data?.write(to: artifacts.appending(path: screenshot))
            var tree: ElementNode?
            let read = try runner(Step(.tree(maxDepth: nil)))
            if read.status == .ok, case .tree(let node)? = read.output {
                tree = try planned.redacting(node)
            } else {
                note("cannot read the tree after \(id): \(read.error ?? "no tree")")
            }
            let capture = StepCapture(id: id, screenshot: screenshot, scale: artifact.scale ?? 1, tree: tree)
            try JSONEncoder().encode(capture).write(to: artifacts.appending(path: base + ".json"))
        } catch {
            note("cannot capture the screen after \(id): \(error.localizedDescription)")
        }
    }

    /// The selector whose nearby elements a failure reports: an
    /// assertTree's first template line without a match, or the step's own.
    static func nearbySelector(of command: Command, in tree: ElementNode) -> ElementSelector? {
        guard case .assertTree(.template(let template), _) = command else { return command.selector }
        return template.firstUnmatchedLine(in: tree)?.nearbySelector
    }

    /// result with the file it returned written as name in directory, and
    /// the file's path in place of its bytes. hiding hides the secrets'
    /// values in the file. A file that cannot hide them fails the step.
    static func writingFile(
        of result: StepResult, as name: String, into directory: URL, hiding: (Artifact) throws -> Artifact
    ) throws -> StepResult {
        guard case .artifact(var artifact) = result.output, artifact.data != nil else { return result }
        var result = result
        do {
            artifact = try hiding(artifact)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "\(name).\(artifact.fileExtension)")
            try artifact.data?.write(to: file)
            artifact.data = nil
            artifact.path = file.path
            result.output = .artifact(artifact)
        } catch let error as SecretsShow {
            result.output = nil
            result.status = .failed
            result.error = error.localizedDescription
        }
        return result
    }

    /// The name of each step's files: `NN-<id>`, NN its position among the
    /// steps after the prologue, as default ids count, and 00 in the prologue.
    static func fileNames(_ steps: [Step]) -> [String] {
        var position = 0
        return steps.map { step in
            if !step.isPrologue { position += 1 }
            return String(
                format: "%02d-%@", step.isPrologue ? 0 : position, Self.fileName(step.id ?? step.command.action))
        }
    }

    private func hidingSecrets(_ artifact: Artifact, of planned: PlanRun) throws -> Artifact {
        try Self.hidingSecrets(artifact, of: planned) {
            let read = try runner(Step(.tree(maxDepth: nil)))
            guard read.status == .ok, case .tree(let node)? = read.output else {
                throw MobileControlError.message(read.error ?? "no tree")
            }
            return node
        }
    }

    /// artifact with the secrets' values hidden: a screenshot or a scene
    /// with the elements that hold them filled, from the tree that tree
    /// reads now, or a text with them replaced by ${NAME}. Throws
    /// SecretsShow when the tree cannot be read, so that no file shows a value.
    static func hidingSecrets(_ artifact: Artifact, of planned: PlanRun, tree readTree: () throws -> ElementNode)
        throws -> Artifact
    {
        let secrets = planned.secretValues
        guard !secrets.isEmpty, let data = artifact.data else { return artifact }
        var hidden = artifact
        switch artifact.fileExtension {
        case "png", "jpg":
            let tree: ElementNode
            do {
                tree = try readTree()
            } catch {
                throw SecretsShow(reason: error.localizedDescription)
            }
            let frames = SecretMask.frames(in: tree, holding: secrets.map(\.value))
            if !frames.isEmpty {
                hidden.data = try SecretMask.image(
                    data, covering: frames, scale: artifact.scale ?? 1,
                    as: artifact.fileExtension == "png" ? .png : .jpeg)
            }
        case "txt", "har":
            hidden.data = Data(planned.redacting(String(decoding: data, as: UTF8.self)).utf8)
        default:
            throw SecretsShow(reason: "a .\(artifact.fileExtension) file has no way to hide them")
        }
        return hidden
    }

    /// The failed result of a launch or activate of an app the device does
    /// not have. XCTest would otherwise wait out four 60 s timeouts in the
    /// runner, which answers nothing meanwhile.
    private static func missingApp(_ step: Step, session: inout SessionRecord) throws -> StepResult? {
        let app: String
        switch step.command {
        case .launch(let launch): app = launch.bundleIdentifier
        case .activate(let bundleIdentifier): app = bundleIdentifier
        default: return nil
        }
        if try session.appInfo(app) != nil { return nil }
        return StepResult(
            id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
            error: "\(app) is not installed on \(session.device.name); list its apps with apps", output: nil)
    }

    static func onDevice(_ step: Step, on device: DiscoveredDevice, changing: (String) -> Void = { _ in })
        -> StepResult
    {
        timed(step) { (try DeviceSteps.perform(step.command, on: device, changing: changing), nil) }
    }

    /// A screen step, whose files are named name and a suffix. It reports
    /// the app's state as the runner's last step found it, and the changes
    /// of its action at a match.
    private func screen(_ step: Step, session: SessionRecord, name: String, planned: PlanRun) -> StepResult {
        var last: StepResult?
        var action: StepResult?
        let steps = ScreenSteps(
            session: session, file: { artifacts.appending(path: name + $0) },
            runner: { inner in
                var result = try runner(
                    Step(
                        id: step.id, inner.command, reportsChanges: inner.reportsChanges,
                        reportsPixels: inner.reportsPixels))
                if case .artifact(let artifact)? = result.output {
                    result.output = .artifact(try hidingSecrets(artifact, of: planned))
                }
                last = result
                if inner.command != .screenshot { action = result }
                return result
            }, hidingSecrets: { try hidingSecrets($0, of: planned) }, reportsChanges: step.reportsChanges,
            reportsPixels: step.reportsPixels, updatesBaselines: planned.updatesBaselines)
        var result = Self.timed(step) { try steps.run(step.command) }
        result.appState = last?.appState
        result.appExited = last?.appExited
        result.changes = action?.changes
        result.pixels = action?.pixels
        result.touchedAt = action?.touchedAt
        if result.status == .failed { result.performed = action?.performed }
        return result
    }

    /// The result of body, which returns the output and the reason the step
    /// failed, or throws when it could not run.
    private static func timed(_ step: Step, _ body: () throws -> (output: Output?, failure: String?)) -> StepResult {
        let started = Date()
        let id = step.id ?? step.command.action
        do {
            let (output, failure) = try body()
            return StepResult(
                id: id, action: step.command.action, status: failure == nil ? .ok : .failed,
                seconds: Date().timeIntervalSince(started), error: failure, output: output)
        } catch {
            return StepResult(
                id: id, action: step.command.action, status: .failed, seconds: Date().timeIntervalSince(started),
                error: error.localizedDescription, output: nil)
        }
    }

    /// Adds the crash report of an app that exited, the log's new errors
    /// that no earlier step listed, and the console's new lines. Returns
    /// all the log's new errors, folded.
    private func diagnose(_ result: inout StepResult, app: String, session: inout SessionRecord) -> [LogLine] {
        var logErrors: [LogLine] = []
        if result.appExited == true {
            Self.bestEffort("find \(app)'s crash report") {
                if let crash = try CrashReports.find(app, session: session, into: artifacts) {
                    result.crash = crash.summary
                    session.reportedCrashes.append(crash.name)
                }
            }
        }
        Self.bestEffort("read \(app)'s log") {
            logErrors = LogLine.folded(try AppLog.newErrors(app, session: &session))
            let (errors, omitted, repeated) = AppLog.unlisted(
                logErrors, listed: &session.listedLogErrors[app, default: []], limit: Self.logErrorLimit)
            if !errors.isEmpty { result.logErrors = errors }
            if omitted > 0 { result.logErrorsOmitted = omitted }
            if repeated > 0 { result.logErrorsRepeated = repeated }
        }
        Self.bestEffort("read \(app)'s console") {
            let lines = try AppConsole.newLines(app, session: &session)
            if !lines.isEmpty { result.console = Array(lines.suffix(Self.consoleLimit)) }
            if lines.count > Self.consoleLimit { result.consoleOmitted = lines.count - Self.consoleLimit }
        }
        return logErrors
    }

    /// The most distinct log errors a step reports. The journal and the log
    /// file hold all.
    static let logErrorLimit = 20
    /// The most console lines a step reports, the latest. The console file
    /// holds all.
    static let consoleLimit = 50

    /// Diagnostics help a report but do not decide it: a failure to read a
    /// log or a crash report is noted, and the steps go on.
    private static func bestEffort(_ what: String, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            note("cannot \(what): \(error.localizedDescription)")
        }
    }

    /// How long a step may take before its connection gives up: what the
    /// command waits for, plus a minute for XCTest.
    static func timeout(for command: Command) -> TimeInterval {
        let waits: TimeInterval =
            switch command {
            case .wait(let query), .waitGone(let query), .tap(let query), .doubleTap(let query),
                .accessibilityAction(let query, _), .adjust(let query, _):
                query.timeout
            case .type(let query, _, _): query?.timeout ?? 0
            case .press(let query, let seconds): query.timeout + seconds
            case .pause(let seconds): seconds
            case .waitStable(_, let timeout): timeout
            case .gesture(let gesture): gesture.seconds
            // A swipe and its snapshot took up to 2.4 s on an iPad Pro.
            case .scrollTo(_, _, let maxSwipes): Double(maxSwipes) * 5
            case .alert(_, let timeout), .assertTree(_, let timeout): timeout
            case .drag(let drag): drag.pressSeconds + drag.holdSeconds
            default: 0
            }
        return waits + 60
    }

    private static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
    }
}

/// What a run reports: one result per step played, and where its files are.
public struct Report: Codable, Sendable {
    /// The UDID of the run's device, nil in a run with devices.
    public var device: String?
    /// The UDID of each device of a run with devices, by the plan's name.
    public var devices: [String: String]?
    public var succeeded: Bool
    public var artifacts: String
    public var results: [StepResult]
    /// The results of the finally steps, nil when the run has none.
    public var finally: [StepResult]?
    public var videos: [String]
    /// The Instruments trace of the run, nil without one. trace-steps.json
    /// beside it holds each step's span on its timeline.
    public var trace: String?
    /// The matrix combination the run played in, nil outside a sweep.
    public var combination: MatrixCombination?

    public init(device: String, artifacts: URL, results: [StepResult], finally: [StepResult] = [], videos: [URL]) {
        self.device = device
        self.artifacts = artifacts.path
        self.results = results
        self.finally = finally.isEmpty ? nil : finally
        self.videos = videos.map(\.path)
        succeeded = (results + finally).allSatisfy { $0.status != .failed }
    }

    public init(
        devices: [String: String], artifacts: URL, results: [StepResult], finally: [StepResult] = []
    ) {
        self.devices = devices
        self.artifacts = artifacts.path
        self.results = results
        self.finally = finally.isEmpty ? nil : finally
        videos = []
        succeeded = (results + finally).allSatisfy { $0.status != .failed }
    }

    public var allResults: [StepResult] { results + (finally ?? []) }

    /// The report for an agent: without the prologue steps that succeeded
    /// and found the app as the previous step left it, each step's seconds
    /// to the millisecond without its timing, and each tree and each reading
    /// of the screen as compact text.
    public func compacted(_ filter: TreeFilter = TreeFilter()) -> Report {
        func compact(_ results: inout [StepResult]) {
            results.removeAll { $0.prologue == true && $0.status == .ok && $0.appExited != true }
            for index in results.indices {
                results[index].seconds = (results[index].seconds * 1000).rounded() / 1000
                results[index].timing = nil
                switch results[index].output {
                case .tree(let tree)?: results[index].output = .compactTree(CompactTree.text(tree, filter: filter))
                case .seen(let seen, let overlay)?:
                    results[index].output = .compactReading(CompactVision.text(seen, overlay: overlay))
                case .found(let found, let overlay)?:
                    results[index].output = .compactReading(CompactVision.text(found, overlay: overlay))
                case .scene(let scene)?: results[index].output = .compactReading(CompactVision.text(scene))
                default: break
                }
            }
        }
        var report = self
        compact(&report.results)
        if var finally = report.finally {
            compact(&finally)
            report.finally = finally
        }
        return report
    }
}

extension Command {
    /// Whether the command looks for an element or acts on the app's
    /// screen, so that its failure is explained by what the screen shows.
    fileprivate var looksAtApp: Bool {
        switch self {
        case .wait, .waitGone, .exists, .assert, .assertTree, .tap, .doubleTap, .press, .type, .key, .hideKeyboard,
            .accessibilityAction, .adjust, .swipe, .scrollTo, .tapAt, .elementAt, .drag, .gesture, .waitStable,
            .alert:
            true
        default: false
        }
    }
}

struct SecretsShow: LocalizedError {
    let reason: String
    var errorDescription: String? { "the step's file could show a secret, so it is not written: \(reason)" }
}
