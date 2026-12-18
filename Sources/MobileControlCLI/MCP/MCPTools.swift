import Foundation
import MobileControlCore
import MobileControlKit

/// The MCP server's tools. A tool that drives a device uses the device's
/// session, and starts one when it has none. The sessions this server started
/// stop when its input closes.
///
/// Output is shaped for a model: compact JSON, trees as compact text,
/// screenshots as JPEG scaled to 1024 px on the long edge, and each action's
/// screen changes so that a tree after every action is not needed.
final class MCPTools {
    let projectRoot: String?
    private var started: [(launcher: SessionLauncher, record: SessionRecord)] = []

    init(projectRoot: String?) { self.projectRoot = projectRoot }

    func call(_ name: String, arguments: JSONValue) -> ToolResult {
        do {
            switch name {
            case "list_devices":
                let query = try arguments.arguments(QueryArguments.self).query
                return try .json(DeviceDiscovery.matching(query, in: try DeviceDiscovery.list()))
            case "list_apps":
                let request = try arguments.arguments(AppsArguments.self)
                return try .json(try automation(request.device).installedApps(matching: request.query))
            case "start_session":
                let request = try arguments.arguments(SessionArguments.self)
                return try .json(
                    try start(automation(request.device, followsSessions: false), options: request.options))
            case "stop_session":
                let automation = try automation(try arguments.arguments(DeviceArguments.self).device)
                guard let record = try automation.session() else {
                    return .text("\(automation.device.name) has no session", isError: true)
                }
                started.removeAll { $0.record.device.identifier == record.device.identifier }
                return try .json(try automation.launcher.stop(record))
            case "run_steps":
                let request = try arguments.arguments(RunStepsArguments.self)
                var planned = try request.plan().run(
                    variables: try Self.values(request.variables, secrets: request.secrets),
                    secrets: Set(request.secrets ?? []))
                planned.traceTemplate = request.trace
                return try result(of: try reportOf(planned, request.device), treeAsText: request.treeFormat != .json)
            case "run_plan":
                return try runPlan(try arguments.arguments(RunPlanArguments.self))
            case "diff_runs":
                let request = try arguments.arguments(DiffRunsArguments.self)
                let report = try request.differ.compare(
                    absolute(request.a), absolute(request.b), into: absolute(request.output ?? RunDiff.defaultOutput))
                return try .json(report)
            case "crawl":
                let request = try arguments.arguments(CrawlArguments.self)
                let automation = try automation(request.device)
                try ensureSession(automation)
                let crawler = Crawler(automation: automation, options: try request.options(), session: SessionOptions())
                let report = try StopSignals.during(beforeEnding: shutdown) { try crawler.run() }
                return try .json(report, isError: report.plansReaching != report.plansChecked)
            case "deep_links":
                let request = try arguments.arguments(DeepLinksArguments.self)
                if let fromApp = request.fromApp {
                    guard request.urls == nil else { return .text("give urls or fromApp, not both", isError: true) }
                    return try .json(try AppLinks.read(absolute(fromApp), expecting: request.bundleIdentifier))
                }
                let automation = try automation(request.device)
                try ensureSession(automation)
                let checker = DeepLinkChecker(
                    automation: automation, options: try request.options(), session: SessionOptions())
                let report = try StopSignals.during(beforeEnding: shutdown) { try checker.run() }
                return try .json(report, isError: !report.succeeded)
            case "screenshot":
                return try screenshot(try arguments.arguments(ScreenshotArguments.self))
            case "tree":
                return try tree(try arguments.arguments(TreeArguments.self))
            case "element_at":
                let request = try CommandArguments("elementAt", from: arguments, app: true)
                return try run(try steps(request), request.device)
            case "see", "find", "compare":
                return try screenStep(try CommandArguments(name, from: arguments, app: true))
            case "wait_for_screen":
                return try screenStep(try CommandArguments("waitScreen", from: arguments, app: false))
            case "watch":
                return try watch(try arguments.arguments(WatchArguments.self))
            case "location":
                return try location(arguments)
            case "start_recording":
                let request = try arguments.arguments(RecordingArguments.self)
                let automation = try automation(request.device)
                let frames = try request.request()
                let file = try automation.defaultRecordingFile()
                try ensureSession(automation)
                let worker = try RecordWorkerCommand.arguments(
                    device: automation.device.identifier, file: file, request: frames)
                return try .json(try automation.startRecording(into: file, worker: worker, options: SessionOptions()))
            case "stop_recording":
                let automation = try automation(try arguments.arguments(DeviceArguments.self).device)
                guard let recording = try ScreenRecorder().recording(for: automation.device.identifier) else {
                    return .text("\(automation.device.name) is not recording", isError: true)
                }
                return .text(try automation.stopRecording(recording).path)
            case "clip_video":
                let request = try arguments.arguments(ClipArguments.self)
                let source = URL(fileURLWithPath: request.video)
                let clip = VideoClip.defaultFile(for: source, from: request.from, to: request.to)
                try VideoClip.cut(source, from: request.from, to: request.to, into: clip)
                return .text(clip.path)
            case "journal":
                return try journal(try arguments.arguments(JournalArguments.self))
            case "report":
                return try report(try arguments.arguments(ReportArguments.self))
            default:
                return .text("no tool \(name)", isError: true)
            }
        } catch let error as DecodingError {
            return .text(error.explanation, isError: true)
        } catch {
            return .text(error.localizedDescription, isError: true)
        }
    }

    func shutdown() {
        for (launcher, record) in started { _ = try? launcher.stop(record) }
    }

    // MARK: - Running

    /// variables over the server's environment.
    static func values(_ variables: [String: String]?, secrets: [String]?) throws -> [String: String] {
        let values = ProcessInfo.processInfo.environment.merging(variables ?? [:]) { $1 }
        if let missing = secrets?.first(where: { values[$0] == nil }) {
            throw MobileControlError.message("the secret \(missing) has no value from variables or the environment")
        }
        return values
    }

    func automation(_ device: String?, followsSessions: Bool = true) throws -> Automation {
        try Automation.configured(
            projectRoot: projectRoot, device: device, team: nil, followsSessions: followsSessions)
    }

    func steps(_ request: CommandArguments) throws -> [Step] {
        guard let app = request.bundleIdentifier else { return [Step(request.command)] }
        return Plan.steps([request.command], on: app)
    }

    /// Runs steps in the device's session, starting one that lasts until shutdown.
    func reportOf(_ steps: [Step], _ device: String?) throws -> Report {
        try reportOf(PlanRun(steps: steps), device)
    }

    func reportOf(_ planned: PlanRun, _ device: String?) throws -> Report {
        let automation = try automation(device)
        try ensureSession(automation)
        return try play(planned, on: automation)
    }

    /// A signal during the run ends the server once the sessions it started stop.
    func play(_ planned: PlanRun, on automation: Automation) throws -> Report {
        try StopSignals.during(beforeEnding: shutdown) { try automation.run(planned, options: SessionOptions()) }
    }

    /// The device's session, or one started that lasts until shutdown.
    @discardableResult
    func ensureSession(_ automation: Automation) throws -> SessionRecord {
        try automation.session() ?? start(automation, options: SessionOptions())
    }

    @discardableResult
    private func start(_ automation: Automation, options: SessionOptions) throws -> SessionRecord {
        let record = try automation.launcher.start(on: automation.device, options: options)
        started.append((automation.launcher, record))
        return record
    }

    /// The report as compact JSON, with each screenshot as a scaled JPEG
    /// after it, then each action's pixels.
    private func run(_ steps: [Step], _ device: String?, treeAsText: Bool = true) throws -> ToolResult {
        try result(of: try reportOf(steps, device), treeAsText: treeAsText)
    }

    func result(of report: Report, treeAsText: Bool = true) throws -> ToolResult {
        var result = try ToolResult.json(treeAsText ? report.compacted() : report, isError: !report.succeeded)
        var screenshots: [String] = []
        for case .artifact(let artifact)? in report.allResults.map(\.output) where artifact.fileExtension == "png" {
            if let path = artifact.path { screenshots.append(path) }
        }
        screenshots += report.allResults.compactMap(\.context?.screenshot)
        for path in screenshots {
            if let png = FileManager.default.contents(atPath: path) {
                result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
            }
        }
        for path in report.allResults.compactMap(\.pixels?.image) {
            if let jpeg = FileManager.default.contents(atPath: path) { result.addImage(jpeg, mimeType: "image/jpeg") }
        }
        return result
    }
}
