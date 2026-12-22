import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision

/// The tools that shape their own replies.
extension MCPTools {
    func tree(_ request: TreeArguments) throws -> ToolResult {
        if request.template == true, request.format == .json {
            return .text("template and format json exclude each other", isError: true)
        }
        let steps = Plan.steps(
            [.tree(maxDepth: request.maxDepth, actions: request.actions ?? false)], on: request.bundleIdentifier)
        let report = try reportOf(steps, request.device)
        guard report.succeeded, case .tree(let tree)? = report.results.last?.output else {
            return try .json(report.compacted(), isError: true)
        }
        if request.format == .json { return try .json(tree) }
        let filter = request.filter
        if let root = filter.root, CompactTree.find(root, in: tree) == nil {
            return .text("the tree has no element \(root)", isError: true)
        }
        if request.template == true { return .text(TreeTemplate.text(tree, filter: filter)) }
        return .text(CompactTree.text(tree, filter: filter))
    }

    private struct PlanSummary: Encodable {
        let succeeded: Bool
        let steps: Int
        let report: String
        let failed: StepResult?
        let changes: ScreenChanges?
        let hint: String?
    }

    func runPlan(_ request: RunPlanArguments) throws -> ToolResult {
        let plan = absolute(request.path)
        var planned = try Plan.read(plan).run(
            variables: try Self.values(request.variables, secrets: request.secrets),
            secrets: Set(request.secrets ?? []), file: plan)
        planned.updatesBaselines = request.updateBaselines == true
        planned.measures = request.measure == true
        planned.capturesEachStep = request.screenshotEach == true
        let report: Report
        if planned.devices.isEmpty {
            report = try reportOf(planned, request.device)
        } else {
            guard request.device == nil else {
                return .text("a plan with devices runs on its own devices: drop device", isError: true)
            }
            let across = try RunDevices.configured(planned.devices, projectRoot: projectRoot, team: nil)
            for automation in across.automations.values { try ensureSession(automation) }
            report = try StopSignals.during(beforeEnding: shutdown) {
                try across.run(planned, options: SessionOptions())
            }
        }
        let file = URL(fileURLWithPath: report.artifacts).appending(path: "report.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prettyPrinted.encode(report).write(to: file)
        if request.verbose == true { return try result(of: report) }
        let compacted = report.compacted()
        let failed = compacted.allResults.first { $0.status == .failed }
        var result = try ToolResult.json(
            PlanSummary(
                succeeded: report.succeeded, steps: report.allResults.count, report: file.path, failed: failed,
                changes: report.results.last?.changes, hint: report.results.last?.hint),
            isError: !report.succeeded)
        if let path = failed?.context?.screenshot, let png = FileManager.default.contents(atPath: path) {
            result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
        }
        return result
    }

    func screenshot(_ request: ScreenshotArguments) throws -> ToolResult {
        let crop = try ScreenshotCrop(
            ref: request.ref, region: request.region, longEdge: request.maxSize ?? ModelImage.defaultLongEdge,
            type: .jpeg)
        let report = try reportOf(try request.steps(crop), request.device)
        guard report.succeeded else { return try .json(report, isError: true) }
        let (path, image) = try crop.image(from: report)
        var result = try ToolResult.json(ScreenshotReply(screenshot: path, mapping: image.mapping))
        result.addImage(image.data, mimeType: "image/jpeg")
        return result
    }

    private struct ScreenshotReply: Encodable {
        let screenshot: String
        let mapping: ImageMapping

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(screenshot, forKey: .screenshot)
            try mapping.encode(to: encoder)
        }

        enum CodingKeys: String, CodingKey { case screenshot }
    }

    /// The most frames watch returns as images: each costs the model far more
    /// than a scene's text.
    static let watchImages = 4

    /// A scene as a model reads it: text and controls as label @x,y,widthxheight
    /// in pixels. A watch that reads no controls leaves their list out.
    private struct CompactScene: Encodable {
        let time: Double
        let sequence: Int
        let settled: Bool
        let file: String
        let text: [String]
        let controls: [String]?

        init(_ scene: ScreenScene, controls read: Bool) {
            time = (scene.time * 100).rounded() / 100
            sequence = scene.sequence
            settled = scene.provenance.settled
            file = scene.file
            let elements = scene.analysis?.elements ?? []
            func line(_ element: MobileVisionElement) -> String {
                let box = CompactVision.box(element.frame)
                return element.label.map { "\($0) \(box)" } ?? box
            }
            text = elements.filter { $0.kind == .text }.map(line)
            controls = read ? elements.filter { $0.kind == .control }.map(line) : nil
        }
    }

    func watch(_ request: WatchArguments) throws -> ToolResult {
        let thresholds = try request.thresholds()
        let automation = try automation(request.device)
        let session = try ensureSession(automation)
        let scenes = Locked<[ScreenScene]>([])
        let totals = try ScreenWatcher.watch(
            session: session, request: try FrameRequest(), thresholds: thresholds,
            analyzer: MobileVisionAnalyzer(request.reading), directory: session.newRunDirectory(),
            seconds: request.seconds, scenes: request.scenes
        ) { scene in scenes.modify { $0.append(scene) } }
        let taken = scenes.get()
        struct Reply: Encodable {
            let scenes: [CompactScene]
            let totals: WatchTotals
        }
        var result = try ToolResult.json(
            Reply(scenes: taken.map { CompactScene($0, controls: request.reading.controls) }, totals: totals))
        if request.images == true {
            for scene in Self.spread(taken, most: Self.watchImages) {
                result.addImage(
                    try ModelImage.jpeg(png: try Data(contentsOf: URL(fileURLWithPath: scene.file))),
                    mimeType: "image/jpeg")
            }
        }
        return result
    }

    /// Up to most items, evenly spaced, with the first and the last.
    static func spread<T>(_ items: [T], most: Int) -> [T] {
        guard items.count > most, most > 1 else { return Array(items.prefix(most)) }
        return (0..<most).map { items[$0 * (items.count - 1) / (most - 1)] }
    }

    func location(_ arguments: JSONValue) throws -> ToolResult {
        let clear = try arguments["clear"]?.decode(Bool.self) == true
        let action = clear ? "clearLocation" : arguments["waypoints"] != nil ? "locationRoute" : "location"
        let request = try CommandArguments(action, from: arguments, app: false, except: ["clear"])
        let report = try play(PlanRun(steps: [Step(id: action, request.command)]), on: automation(request.device))
        return try .json(report, isError: !report.succeeded)
    }

    func journal(_ request: JournalArguments) throws -> ToolResult {
        let automation = try automation(request.device)
        guard let session = try automation.session() else {
            return .text("\(automation.device.name) has no session", isError: true)
        }
        if request.mark != nil || request.note != nil {
            let others: [Any?] = [
                request.exportPlan, request.run, request.lastRun, request.marked, request.keepReads, request.since,
                request.lastSteps,
            ]
            guard others.allSatisfy({ $0 == nil }), request.mark == nil || request.note == nil else {
                return .text("mark and note each go with no argument other than device", isError: true)
            }
        }
        if let mark = request.mark {
            let seq = try session.journal.mark(mark.edge, mark.name)
            return .text("#\(seq) mark \(mark.edge.rawValue) \(mark.name)")
        }
        if let note = request.note { return .text("#\(try session.journal.note(note)) note") }
        let entries = try session.journal.entries()
        let range = try JournalRange(run: request.run, lastRun: request.lastRun ?? false, mark: request.marked)
        guard let path = request.exportPlan else {
            guard range == .all, request.keepReads == nil else {
                return .text("run, lastRun, marked and keepReads go with exportPlan", isError: true)
            }
            return .text(
                JournalExport.summary(
                    entries, since: request.since ?? 0, lastSteps: request.lastSteps ?? JournalExport.defaultLastSteps))
        }
        return .text(
            try JournalExport.writePlan(
                entries, range: range, keepsReads: request.keepReads ?? false, to: URL(fileURLWithPath: path)
            ).joined(separator: "\n"))
    }

    func report(_ request: ReportArguments) throws -> ToolResult {
        let automation = try automation(request.device)
        guard let session = try automation.session() else {
            return .text("\(automation.device.name) has no session", isError: true)
        }
        let written = try BugReport.write(
            session.journal,
            failure: try ReportedFailure(run: request.run, lastRun: request.lastRun ?? false, seq: request.seq),
            seconds: request.seconds ?? BugReport.defaultSeconds, into: request.output.map { URL(fileURLWithPath: $0) },
            session: session)
        return .text(written.lines.joined(separator: "\n"))
    }

    func screenStep(_ request: CommandArguments) throws -> ToolResult {
        let report = try reportOf(try steps(request), request.device)
        var result = try ToolResult.json(report.compacted(), isError: !report.succeeded)
        if let overlay = report.results.last?.output?.overlay, let png = FileManager.default.contents(atPath: overlay) {
            result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
        }
        return result
    }
}
