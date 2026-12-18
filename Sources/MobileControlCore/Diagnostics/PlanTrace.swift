import Darwin
import Foundation
import MobileControlKit
import notify

/// An Instruments trace of a plan's app while the plan runs, recorded with
/// `xctrace record` into the run's directory as trace.trace, with each
/// step's span on the trace's timeline in trace-steps.json beside it.
///
/// xctrace attaches to the app when it runs. It launches the app when the
/// plan's start step launches it or the app does not run, so that startup
/// is in the trace, and the start step then activates it. xctrace ends a
/// running app it launches, and the app when the recording stops, so the
/// runner first ends the app, and targets it again after the stop, which
/// keeps it from reporting those ends as exits. xctrace attaches only to a
/// development-signed app. A shell watches this process and stops
/// the recording when it ends, so a killed run does not leave it running.
/// SIGINT stops xctrace's recording, which it then saves.
struct PlanTrace {
    /// xctrace reported the recording's start 1 to 1.5 s after it began on
    /// an iPad Pro. A recording that has not started by then never runs the
    /// plan.
    static let startTimeout: TimeInterval = 60
    /// Saving a trace took from 0.3 s to 31 s on an iPad Pro: longer for an
    /// app xctrace launched.
    static let stopTimeout: TimeInterval = 300

    let recorder: pid_t
    let file: URL
    let template: String
    let target: Target
    let session: SessionRecord

    var steps: URL { file.deletingLastPathComponent().appending(path: "trace-steps.json") }
    var log: URL { Self.log(of: file) }

    /// xctrace's output.
    private static func log(of file: URL) -> URL { file.deletingLastPathComponent().appending(path: "trace.txt") }

    /// How xctrace reaches the app.
    enum Target: Equatable {
        case attach(pid: Int32)
        case launch(Launch)
    }

    /// Starts recording the app of the planned steps' start step, and
    /// returns once the recording has started. A start step that launches
    /// the app becomes an activate in the planned steps, since xctrace
    /// launches it.
    static func start(
        template: String, planned: inout PlanRun, session: SessionRecord, into directory: URL
    ) throws -> PlanTrace {
        let device = session.device
        guard device.kind == .physical else {
            throw MobileControlError.message("--trace records an app on a device: \(device.name) is a simulator")
        }
        // Time Profiler failed to start, unable to lock kperf, while the
        // device log recorded on the same iPad.
        guard session.deviceLogRecorder == nil else {
            throw MobileControlError.message(
                "the session records the device log with xctrace, and a second recording fails to start: "
                    + "stop the session and start it without device log")
        }
        guard let index = planned.steps.firstIndex(where: \.isPrologue) else {
            preconditionFailure("a traced run starts with its plan's start step")
        }
        let filled = try planned.playing(planned.steps[index])
        let app = bundleIdentifier(of: filled)
        if case .launch(let launch) = filled.command, launch.console {
            throw MobileControlError.message(
                "--trace launches \(app) through xctrace, so it cannot launch it with its console")
        }
        guard let installed = try installedApp(app, on: device) else {
            throw MobileControlError.message("\(app) is not installed on \(device.name); list its apps with apps")
        }
        guard installed.builtByDeveloper else {
            throw MobileControlError.message(
                "--trace needs a development-signed app, and \(app) is not: xctrace cannot attach to it")
        }
        let (target, startStep) = try Self.target(
            startStep: planned.steps[index], of: planned, runningPid: try runningProcess(in: installed.url, on: device))
        planned.steps[index] = startStep
        if case .launch = target {
            for command in [Command.target(bundleIdentifier: app), .terminate] {
                let result = try runner(command, session: session)
                guard result.status == .ok else {
                    throw MobileControlError.message(
                        "cannot end \(app) before xctrace launches it: \(result.error ?? "no error")")
                }
            }
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "trace.trace")
        let log = Self.log(of: file)
        let notification = "dev.local.mobilecontrol.trace.\(UUID().uuidString)"
        let started = DispatchSemaphore(value: 0)
        var token: Int32 = 0
        notify_register_dispatch(notification, &token, .global()) { _ in started.signal() }
        defer { notify_cancel(token) }
        let recorder = try ProcessRunner.spawnDetached(
            arguments(
                template: template, device: device.name, output: file, target: target, notification: notification),
            currentDirectory: directory, log: log)
        // A shell would start xctrace with SIGINT ignored, so the watcher
        // only signals it.
        _ = try ProcessRunner.spawnDetached(
            [
                "/bin/sh", "-c",
                #"while kill -0 "$1" 2>/dev/null && kill -0 "$2" 2>/dev/null; do sleep 2; done; kill -INT "$2" 2>/dev/null"#,
                "sh", String(getpid()), String(recorder),
            ], currentDirectory: directory, log: log, append: true)
        let deadline = Date().addingTimeInterval(startTimeout)
        while started.wait(timeout: .now() + 0.5) == .timedOut {
            guard ProcessRunner.isRunning(recorder) else {
                throw MobileControlError.message("xctrace did not start recording:\n\(try tail(of: log))")
            }
            guard Date() < deadline else {
                kill(-recorder, SIGTERM)
                throw MobileControlError.message(
                    "xctrace did not start recording in \(Int(startTimeout)) s:\n\(try tail(of: log))")
            }
        }
        return PlanTrace(recorder: recorder, file: file, template: template, target: target, session: session)
    }

    /// The target, with the planned variables filled, and the start step,
    /// as written, to play once xctrace has the app. Throws when a launch
    /// would put a secret's value on xctrace's command line, which ps shows.
    static func target(startStep: Step, of planned: PlanRun, runningPid: Int32?) throws
        -> (target: Target, startStep: Step)
    {
        let filled = try planned.playing(startStep)
        let app = bundleIdentifier(of: filled)
        if case .launch(let launch) = filled.command {
            let words = launch.arguments + launch.environment.flatMap { [$0.key, $0.value] }
            if let secret = planned.secretValues.first(where: { secret in words.contains { $0.contains(secret.value) } }
            ) {
                throw MobileControlError.message(
                    "--trace launches \(app) with xctrace, whose command line would show the value of the secret "
                        + "\(secret.name): launch without the secret, or run without --trace")
            }
            var activate = startStep
            activate.command = .activate(bundleIdentifier: bundleIdentifier(of: startStep))
            return (.launch(launch), activate)
        }
        guard let runningPid else { return (.launch(Launch(bundleIdentifier: app)), startStep) }
        return (.attach(pid: runningPid), startStep)
    }

    /// xctrace's arguments. The device goes by name: with its UDID, xctrace
    /// 27.2 found no process to attach to on an iPad Pro.
    static func arguments(template: String, device: String, output: URL, target: Target, notification: String)
        -> [String]
    {
        var arguments = [
            "xcrun", "xctrace", "record", "--template", template, "--device", device, "--output", output.path,
            "--no-prompt", "--notify-tracing-started", notification,
        ]
        switch target {
        case .attach(let pid): arguments += ["--attach", String(pid)]
        case .launch(let launch):
            arguments += launch.environment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
            arguments += ["--launch", "--", launch.bundleIdentifier] + launch.arguments
        }
        return arguments
    }

    /// Stops the recording, waits for xctrace to save it, and writes the
    /// spans of the steps on its timeline. Returns the trace.
    func stop(spans: [StepSpan]) throws -> URL {
        kill(recorder, SIGINT)
        guard ProcessRunner.waitForExit(recorder, timeout: Self.stopTimeout) else {
            kill(-recorder, SIGTERM)
            throw MobileControlError.message(
                "xctrace did not save the trace in \(Int(Self.stopTimeout)) s; see \(log.path)")
        }
        if case .launch(let launch) = target {
            let result = try Self.runner(.target(bundleIdentifier: launch.bundleIdentifier), session: session)
            guard result.status == .ok else {
                throw MobileControlError.message(
                    "cannot target \(launch.bundleIdentifier) after the trace: \(result.error ?? "no error")")
            }
        }
        // xctrace saves a trace whose recording failed, and says so in its output.
        let output = try String(contentsOf: log, encoding: .utf8)
        guard FileManager.default.fileExists(atPath: file.path), !output.contains("Recording failed") else {
            throw MobileControlError.message("xctrace's recording failed:\n\(try Self.tail(of: log))")
        }
        let started = try XCTrace.startDate(of: file)
        try JSONEncoder.prettyPrinted.encode(TraceSteps(template: template, started: started, spans: spans))
            .write(to: steps)
        return file
    }

    /// Stops the recording after a run that broke off. xctrace saves it on
    /// its own, without trace-steps.json.
    func abandon() {
        kill(recorder, SIGINT)
        note("the run broke off; xctrace saves its trace to \(file.path)")
    }

    private static func runner(_ command: Command, session: SessionRecord) throws -> StepResult {
        let response = try session.client.send(
            .step(Step(command), redactsText: false), timeout: StepRunner.timeout(for: command))
        guard case .result(let result) = response else {
            throw MobileControlError.message("the runner answered \(response) to a step")
        }
        return result
    }

    private static func tail(of log: URL) throws -> String {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").suffix(10).joined(separator: "\n")
    }

    private static func bundleIdentifier(of startStep: Step) -> String {
        switch startStep.command {
        case .launch(let launch): launch.bundleIdentifier
        case .activate(let app), .target(let app): app
        default: preconditionFailure("\(startStep.command.action) is not a plan's start step")
        }
    }

    private struct InstalledApp {
        let url: String
        let builtByDeveloper: Bool
    }

    private static func installedApp(_ bundleIdentifier: String, on device: DiscoveredDevice) throws -> InstalledApp? {
        struct Apps: Decodable {
            struct Result: Decodable { let apps: [App] }
            struct App: Decodable {
                let bundleIdentifier: String?
                let url: String?
                let builtByDeveloper: Bool?
            }
            let result: Result
        }
        let apps = try Devicectl.json(
            [
                "device", "info", "apps", "--device", device.identifier, "--bundle-id", bundleIdentifier,
                "--include-all-apps",
            ], decode: { try JSONDecoder().decode(Apps.self, from: $0).result.apps })
        guard let app = apps.first(where: { $0.bundleIdentifier == bundleIdentifier }), let url = app.url else {
            return nil
        }
        return InstalledApp(url: url, builtByDeveloper: app.builtByDeveloper == true)
    }

    /// The pid of the process whose executable is inside the app's bundle at
    /// url, nil when none runs.
    private static func runningProcess(in url: String, on device: DiscoveredDevice) throws -> Int32? {
        struct Processes: Decodable {
            struct Result: Decodable { let runningProcesses: [Process] }
            struct Process: Decodable {
                let executable: String?
                let processIdentifier: Int32
            }
            let result: Result
        }
        let processes = try Devicectl.json(
            ["device", "info", "processes", "--device", device.identifier],
            decode: { try JSONDecoder().decode(Processes.self, from: $0).result.runningProcesses })
        return processes.first { $0.executable?.hasPrefix(url) == true }?.processIdentifier
    }
}

/// When a step played, on the Mac's clock: from its first attempt to the
/// end of its result.
public struct StepSpan: Sendable {
    public let id: String
    public let action: String
    public let status: StepResult.Status
    public let prologue: Bool
    public let started: Date
    public let ended: Date

    public init(id: String, action: String, status: StepResult.Status, prologue: Bool, started: Date, ended: Date) {
        self.id = id
        self.action = action
        self.status = status
        self.prologue = prologue
        self.started = started
        self.ended = ended
    }
}

/// trace-steps.json: each step's start and end in seconds on the trace's
/// timeline, which starts when its recording did.
struct TraceSteps: Encodable {
    struct Step: Encodable {
        let id: String
        let action: String
        let status: StepResult.Status
        let prologue: Bool?
        let start: Double
        let end: Double
    }

    let trace = "trace.trace"
    let template: String
    let started: String
    let steps: [Step]

    init(template: String, started: Date, spans: [StepSpan]) {
        self.template = template
        self.started = ISO8601DateFormatter.withFractionalSeconds.string(from: started)
        steps = spans.map {
            Step(
                id: $0.id, action: $0.action, status: $0.status, prologue: $0.prologue ? true : nil,
                start: $0.started.timeIntervalSince(started), end: $0.ended.timeIntervalSince(started))
        }
    }
}
