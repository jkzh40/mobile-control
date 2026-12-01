import Foundation
import MobileControlKit

/// Plays steps in a session in order: location steps on the Mac, the others
/// on the runner. It writes the files steps return into one directory, named
/// in step order, adds the app's crash report and new log errors to each
/// result, and appends each step to the session's journal.
public struct StepRunner: Sendable {
    public let session: SessionRecord
    public let store: SessionStore
    public let artifacts: URL

    public init(session: SessionRecord, store: SessionStore, artifacts: URL) {
        self.session = session
        self.store = store
        self.artifacts = artifacts
    }

    /// The results up to and including the first failed step. A step's file
    /// is written as `NN-<id>.<extension>`, NN its position among the steps
    /// after the prologue, as default ids count, and 00 in the prologue. Its
    /// result carries the path.
    public func run(_ steps: [Step]) throws -> [StepResult] {
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        var session = self.session
        var app: String?
        var results: [StepResult] = []
        var position = 0
        for step in steps {
            if !step.isPrologue { position += 1 }
            app = step.command.bundleIdentifier ?? app
            var result: StepResult
            if let missing = try Self.missingApp(step, session: &session) {
                result = missing
            } else {
                if let app {
                    Self.bestEffort("start \(app)'s log") { try AppLog.ensureStream(app, session: &session) }
                }
                result = step.command.runsOnHost ? Self.host(step, on: session.device) : try runner(step)
            }
            if case .artifact(let artifact) = result.output, let data = artifact.data {
                let name = String(
                    format: "%02d-%@.%@", step.isPrologue ? 0 : position, Self.fileName(result.id),
                    artifact.fileExtension)
                let file = artifacts.appending(path: name)
                try data.write(to: file)
                var written = artifact
                written.data = nil
                written.path = file.path
                result.output = .artifact(written)
            }
            if let app { diagnose(&result, app: app, session: &session) }
            try session.journal.append(
                .step(
                    step, result: result, bundleIdentifier: app,
                    log: app.map { AppLog.file($0, session: session) },
                    logOffset: app.flatMap { session.logOffsets[$0] }))
            results.append(result)
            if result.status == .failed { break }
        }
        try store.save(session)
        return results
    }

    private func runner(_ step: Step) throws -> StepResult {
        let response = try session.client.send(.step(step), timeout: Self.timeout(for: step.command))
        guard case .result(let result) = response else {
            throw MobileControlError.message("the runner answered \(response) to a step")
        }
        return result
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
        if session.installedApps.contains(app) { return nil }
        if try InstalledApps.contains(app, on: session.device) {
            session.installedApps.append(app)
            return nil
        }
        return StepResult(
            id: step.id ?? step.command.action, action: step.command.action, status: .failed, seconds: 0,
            error: "\(app) is not installed on \(session.device.name); list its apps with apps", output: nil)
    }

    /// Performs a step that runs on the Mac.
    static func host(_ step: Step, on device: DiscoveredDevice) -> StepResult {
        let started = Date()
        let id = step.id ?? step.command.action
        do {
            try LocationSimulation.perform(step.command, on: device.identifier)
            return StepResult(
                id: id, action: step.command.action, status: .ok, seconds: Date().timeIntervalSince(started),
                output: nil)
        } catch {
            return StepResult(
                id: id, action: step.command.action, status: .failed, seconds: Date().timeIntervalSince(started),
                error: error.localizedDescription, output: nil)
        }
    }

    /// Adds the crash report of an app that exited and the log's new errors.
    private func diagnose(_ result: inout StepResult, app: String, session: inout SessionRecord) {
        if result.appExited == true {
            Self.bestEffort("find \(app)'s crash report") {
                if let crash = try CrashReports.find(app, session: session, into: artifacts) {
                    result.crash = crash.summary
                    session.reportedCrashes.append(crash.name)
                }
            }
        }
        Self.bestEffort("read \(app)'s log") {
            let errors = LogLine.folded(try AppLog.newErrors(app, session: &session))
            if !errors.isEmpty { result.logErrors = Array(errors.prefix(Self.logErrorLimit)) }
            if errors.count > Self.logErrorLimit { result.logErrorsOmitted = errors.count - Self.logErrorLimit }
        }
    }

    /// The most distinct log errors a step reports. The log file holds all.
    static let logErrorLimit = 20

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
            case .wait(let query), .waitGone(let query), .tap(let query), .doubleTap(let query):
                query.timeout
            case .type(let query, _): query?.timeout ?? 0
            case .press(let query, let seconds): query.timeout + seconds
            case .pause(let seconds): seconds
            case .waitStable(_, let timeout): timeout
            case .gesture(let gesture): gesture.seconds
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
    public var device: String
    public var succeeded: Bool
    public var artifacts: String
    public var results: [StepResult]
    public var videos: [String]

    public init(device: String, artifacts: URL, results: [StepResult], videos: [URL]) {
        self.device = device
        self.artifacts = artifacts.path
        self.results = results
        self.videos = videos.map(\.path)
        succeeded = results.allSatisfy { $0.status == .ok }
    }

    /// The file of the last step, when it succeeded and wrote one.
    public var lastFile: URL? {
        guard succeeded, case .artifact(let artifact)? = results.last?.output, let path = artifact.path else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    /// The report for an agent: each tree as compact text.
    public func compacted(_ filter: TreeFilter = TreeFilter()) -> Report {
        var report = self
        for index in report.results.indices {
            if case .tree(let tree)? = report.results[index].output {
                report.results[index].output = .compactTree(CompactTree.text(tree, filter: filter))
            }
        }
        return report
    }
}
