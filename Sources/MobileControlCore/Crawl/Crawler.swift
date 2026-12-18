import Foundation
import MobileControlKit
import MobileVision

/// What a crawl walks and where it stops.
public struct CrawlOptions: Sendable {
    public var bundleIdentifier: String
    public var rules: CrawlRules
    public var maxScreens: Int
    /// Screens this many edges from the first one are not walked further.
    public var maxDepth: Int
    public var seconds: Double
    public var output: URL
    /// Whether each screen's plan is replayed after the crawl, to check
    /// that it ends on the screen.
    public var checksPlans: Bool

    public static let defaultMaxScreens = 30
    public static let defaultMaxDepth = 3
    public static let defaultSeconds = 600.0
    /// Relative to the working directory.
    public static let defaultOutput = "crawl"

    public init(
        bundleIdentifier: String, rules: CrawlRules, maxScreens: Int = defaultMaxScreens,
        maxDepth: Int = defaultMaxDepth, seconds: Double = defaultSeconds, output: URL, checksPlans: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.rules = rules
        self.maxScreens = maxScreens
        self.maxDepth = maxDepth
        self.seconds = seconds
        self.output = output
        self.checksPlans = checksPlans
    }
}

/// What a crawl prints. The graph file holds the rest.
public struct CrawlReport: Encodable, Sendable {
    public enum Stop: String, Encodable, Sendable {
        /// Every target of every screen within the depth was acted on.
        case done
        case maxScreens
        case seconds
        /// A signal asked the crawl to stop.
        case signal
    }

    public var device: String
    public var graph: String
    public var stopped: Stop
    public var screens: Int
    public var edges: Int
    public var crashes: Int
    public var leftApp: Int
    /// Screens with audit issues, and with log errors.
    public var auditScreens: Int
    public var logErrorScreens: Int
    /// Edges with log errors that did not reach a new screen.
    public var logErrorEdges: Int
    /// The plans a replay checked, and those that ended on their screen.
    public var plansChecked: Int?
    public var plansReaching: Int?
}

/// Walks an app's screens breadth first from its launch, through a
/// session's steps, which the session's journal records:
/// 1. On a screen not seen before, it saves a screenshot, runs the
///    accessibility audit and keeps the log errors.
/// 2. It acts on each target of the screen in turn, and records the edge
///    to the screen the app then shows. A crash or another app in front
///    ends the edge, and the next action relaunches the app.
/// 3. To act on a screen it left, it taps the back button, swipes from the
///    left edge, or relaunches the app and replays the path to the screen.
///    When none returns, it acts on the screen it is on when that screen
///    has the same target.
/// 4. It writes each screen's plan, exported from the journal entries of
///    the launch and of the path's actions, and the graph.
public final class Crawler {
    private let automation: Automation
    private let options: CrawlOptions
    private let session: SessionOptions
    private let steps: URL
    private var graph = CrawlGraph()
    private var targets: [[CrawlTarget]] = []
    /// Each edge's target and the journal entry of its action.
    private var actions: [Int: (target: CrawlTarget, entry: JournalEntry)] = [:]
    private var launchEntry: JournalEntry?
    private var done: Set<String> = []
    /// The screen the app shows and its targets. Nil when unknown.
    private var current: (screen: Int, targets: [CrawlTarget])?
    private var sequence = 0
    private var deadline = Date.distantFuture

    public init(automation: Automation, options: CrawlOptions, session: SessionOptions) {
        self.automation = automation
        self.options = options
        self.session = session
        steps = options.output.appending(path: "steps")
    }

    public func run() throws -> CrawlReport {
        try prepareOutput()
        deadline = Date().addingTimeInterval(options.seconds)
        var stopped = CrawlReport.Stop.done
        do {
            stopped = try crawl()
        } catch is RunStopped {
            stopped = .signal
        } catch {
            try write()
            throw error
        }
        var checked: (Int, Int)?
        if options.checksPlans, stopped != .signal {
            do {
                checked = try checkPlans()
            } catch is RunStopped {
                stopped = .signal
            }
        }
        try write()
        return CrawlReport(
            device: automation.device.identifier, graph: graphFile.path, stopped: stopped,
            screens: graph.screens.count, edges: graph.edges.count,
            crashes: graph.edges.filter { $0.outcome == .crashed }.count,
            leftApp: graph.edges.filter { $0.outcome == .leftApp }.count,
            auditScreens: graph.screens.filter { !($0.audit ?? []).isEmpty }.count,
            logErrorScreens: graph.screens.filter { !($0.logErrors ?? []).isEmpty }.count,
            logErrorEdges: graph.edges.filter { !($0.logErrors ?? []).isEmpty }.count,
            plansChecked: checked?.0, plansReaching: checked?.1)
    }

    private var graphFile: URL { options.output.appending(path: "graph.json") }
    private static let ownFiles = ["graph.json", "steps", "screens", "plans"]

    /// Creates the output directory, or empties the one an earlier crawl
    /// wrote. Throws for a directory that holds other files.
    private func prepareOutput() throws {
        let files = FileManager.default
        // Finder adds .DS_Store to a directory someone opens to view the screenshots.
        let held =
            (files.fileExists(atPath: options.output.path)
            ? try files.contentsOfDirectory(atPath: options.output.path) : []).filter { $0 != ".DS_Store" }
        if !held.isEmpty {
            guard held.contains("graph.json"), Set(held).isSubset(of: Self.ownFiles) else {
                throw MobileControlError.message(
                    "\(options.output.path) holds files that are not a crawl's: give another --output")
            }
            for name in held { try files.removeItem(at: options.output.appending(path: name)) }
        }
        for directory in ["steps", "screens", "plans"] {
            try files.createDirectory(at: options.output.appending(path: directory), withIntermediateDirectories: true)
        }
    }

    private func write() throws {
        try JSONEncoder.prettyPrinted.encode(graph).write(to: graphFile)
    }

    private func crawl() throws -> CrawlReport.Stop {
        try relaunch()
        guard case .screen(let fingerprint, let tree, let shot, let errors) = try observe() else {
            throw MobileControlError.message("cannot read \(options.bundleIdentifier)'s first screen")
        }
        let first = graph.start(fingerprint)
        try found(first, tree: tree, screenshot: shot, logErrors: errors)
        if graph.screens.count >= options.maxScreens { return .maxScreens }
        var queue = [first]
        while !queue.isEmpty {
            let screen = queue.removeFirst()
            guard graph.screens[screen].depth < options.maxDepth else { continue }
            for target in targets[screen] where !done.contains(key(screen, target)) {
                if StopRequest.signal.get() != nil { return .signal }
                if Date() >= deadline { return .seconds }
                var from = screen
                if try !reach(screen) {
                    guard let current, graph.screens[current.screen].depth < options.maxDepth,
                        current.targets.contains(target), !done.contains(key(current.screen, target))
                    else {
                        graph.update(screen: screen) { $0.unreached = ($0.unreached ?? []) + [target.name] }
                        continue
                    }
                    from = current.screen
                }
                guard let added = try act(target, from: from) else { continue }
                if graph.screens.count >= options.maxScreens { return .maxScreens }
                queue.append(added)
            }
        }
        return .done
    }

    private func key(_ screen: Int, _ target: CrawlTarget) -> String { "\(screen)\u{1F}\(target.name)" }

    /// Acts on target from screen and records the edge. Returns a screen
    /// the action found.
    private func act(_ target: CrawlTarget, from screen: Int) throws -> Int? {
        done.insert(key(screen, target))
        let result = try play([Step(id: nextId(target.command.action), target.command, reportsChanges: true)])[0]
        let entry = try lastStepEntry()
        let from = graph.screens[screen].id
        if result.appExited == true {
            var edge = CrawlGraph.Edge(from: from, target: target, outcome: .crashed)
            edge.error = result.error
            edge.crash = result.crash
            edge.logErrors = Self.folded(result.logErrors ?? [])
            let index = graph.record(edge, reaching: nil).edge
            actions[index] = (target, entry)
            let plan = try writePlan(path: graph.path(to: screen) + [index], named: "crash-\(index)")
            graph.update(edge: index) { $0.plan = plan }
            note("\(target.name) on \(from) crashed \(options.bundleIdentifier)")
            current = nil
            return nil
        }
        if result.appState != .runningForeground {
            leftApp(
                from: from, target: target, entry: entry,
                error: result.error ?? "\(result.appState?.rawValue ?? "unknown")", logErrors: result.logErrors ?? [])
            return nil
        }
        let observed = try observe()
        guard case .screen(let fingerprint, let tree, let shot, let errors) = observed else {
            if case .unreadable(let error) = observed {
                leftApp(from: from, target: target, entry: entry, error: error, logErrors: result.logErrors ?? [])
            }
            return nil
        }
        var edge = CrawlGraph.Edge(from: from, target: target, outcome: result.status == .failed ? .failed : .screen)
        edge.error = result.error
        let logErrors = (result.logErrors ?? []) + errors
        let recorded = graph.record(edge, reaching: fingerprint)
        actions[recorded.edge] = (target, entry)
        guard let reached = recorded.screen else { return nil }
        guard recorded.added else {
            graph.update(edge: recorded.edge) { $0.logErrors = Self.folded(logErrors) }
            current = (reached, targets[reached])
            return nil
        }
        try found(reached, tree: tree, screenshot: shot, logErrors: logErrors)
        return reached
    }

    private func leftApp(from: String, target: CrawlTarget, entry: JournalEntry, error: String, logErrors: [LogLine]) {
        var edge = CrawlGraph.Edge(from: from, target: target, outcome: .leftApp)
        edge.error = error
        edge.logErrors = Self.folded(logErrors)
        actions[graph.record(edge, reaching: nil).edge] = (target, entry)
        current = nil
    }

    /// Records what a new screen shows: its screenshot, targets, audit,
    /// log errors and plan.
    private func found(_ screen: Int, tree: ElementNode, screenshot: URL, logErrors: [LogLine]) throws {
        let id = graph.screens[screen].id
        let (found, skipped) = options.rules.targets(in: tree)
        targets.append(found)
        current = (screen, found)
        try FileManager.default.copyItem(at: screenshot, to: options.output.appending(path: "screens/\(id).png"))
        let audit = try play([Step(id: nextId("audit"), .audit)])[0]
        let plan = try writePlan(path: graph.path(to: screen), named: id)
        graph.update(screen: screen) {
            $0.screenshot = "screens/\(id).png"
            $0.plan = plan
            $0.targets = found.count
            $0.skipped = skipped.isEmpty ? nil : skipped
            $0.audit = audit.status == .failed ? Self.folded(audit.error ?? "the audit failed without an error") : nil
            let errors = LogLine.folded(logErrors + (audit.logErrors ?? []))
            $0.logErrors = errors.isEmpty ? nil : errors
        }
        let titles = graph.screens[screen].titles.joined(separator: ", ")
        note("found \(id)\(titles.isEmpty ? "" : " (\(titles))") at depth \(graph.screens[screen].depth)")
    }

    /// The log errors folded, or nil without any.
    static func folded(_ logErrors: [LogLine]) -> [LogLine]? {
        let folded = LogLine.folded(logErrors)
        return folded.isEmpty ? nil : folded
    }

    /// The audit's issues, one per line, each once with its count.
    static func folded(_ issues: String) -> [String] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for issue in issues.split(separator: "\n").map(String.init) {
            if counts[issue] == nil { order.append(issue) }
            counts[issue, default: 0] += 1
        }
        return order.map { counts[$0] == 1 ? $0 : "\($0) (\(counts[$0] ?? 0)×)" }
    }

    /// Whether the app shows screen, after the back button, a swipe from
    /// the left edge, or a relaunch and a replay of the path to it.
    private func reach(_ screen: Int) throws -> Bool {
        if current?.screen == screen { return true }
        if let shown = current?.screen, !graph.screens[shown].titles.isEmpty {
            let back = ElementSelector(type: .button, identifier: CrawlRules.backButton)
            for command in [
                Command.tap(ElementQuery(back, timeout: 0)),
                .drag(Drag(from: Point(x: 0.005, y: 0.5), to: Point(x: 0.8, y: 0.5), space: .normalized)),
            ] {
                let result = try play([Step(id: nextId(command.action), command, reportsChanges: true)])[0]
                guard result.status == .ok, result.appState == .runningForeground else { continue }
                try locate()
                if current?.screen == screen { return true }
                guard let shown = current?.screen, !graph.screens[shown].titles.isEmpty else { break }
            }
        }
        try relaunch()
        for edge in graph.path(to: screen) {
            let command = action(of: edge).target.command
            let result = try play([Step(id: nextId(command.action), command, reportsChanges: true)])[0]
            guard result.status == .ok, result.appState == .runningForeground else {
                current = nil
                return false
            }
        }
        try locate()
        return current?.screen == screen
    }

    /// Sets current to the known screen the app shows, or nil.
    private func locate() throws {
        guard case .screen(let fingerprint, _, _, _) = try observe(), let screen = graph.index(of: fingerprint) else {
            current = nil
            return
        }
        current = (screen, targets[screen])
    }

    /// Launches the app afresh. Throws when it does not come to the front,
    /// as when a system alert covers it.
    private func relaunch() throws {
        current = nil
        let result = try play([
            Step(id: nextId("launch"), .launch(Launch(bundleIdentifier: options.bundleIdentifier)))
        ])[0]
        guard result.status == .ok, result.appState == .runningForeground else {
            throw MobileControlError.message(
                "\(options.bundleIdentifier) did not come to the front after its launch: "
                    + (result.error ?? result.appState?.rawValue ?? "no state"))
        }
        if launchEntry == nil { launchEntry = try lastStepEntry() }
    }

    private enum Observation {
        case screen(ScreenFingerprint, ElementNode, screenshot: URL, logErrors: [LogLine])
        /// The tree cannot be read, as when another app is in front.
        case unreadable(String)
    }

    private func observe() throws -> Observation {
        let results = try play([
            Step(id: nextId("tree"), .tree(maxDepth: nil)), Step(id: nextId("screenshot"), .screenshot),
        ])
        guard results.count == 2, case .tree(let tree)? = results[0].output else {
            return .unreadable(results[0].error ?? "no tree")
        }
        guard case .artifact(let artifact)? = results[1].output, let path = artifact.path else {
            throw MobileControlError.message("cannot take a screenshot: \(results[1].error ?? "no image")")
        }
        let file = URL(fileURLWithPath: path)
        let fingerprint = ScreenFingerprint(tree: tree, screenshot: try ScreenImage.upright(at: file))
        return .screen(fingerprint, tree, screenshot: file, logErrors: results.flatMap { $0.logErrors ?? [] })
    }

    /// The results of the steps after a target of the app, up to the first
    /// that fails.
    private func play(_ commands: [Step]) throws -> [StepResult] {
        let prologue = Step(id: nextId("target"), .target(bundleIdentifier: options.bundleIdentifier), isPrologue: true)
        let report = try automation.run(PlanRun(steps: [prologue] + commands), options: session, artifacts: steps)
        guard report.results.count > 1 else {
            throw MobileControlError.message(
                "cannot target \(options.bundleIdentifier): \(report.results.first?.error ?? "no result")")
        }
        return Array(report.results.dropFirst())
    }

    /// Every edge on a path has its action: act records it with the edge.
    private func action(of edge: Int) -> (target: CrawlTarget, entry: JournalEntry) {
        guard let action = actions[edge] else { preconditionFailure("edge \(edge) has no action") }
        return action
    }

    private func nextId(_ action: String) -> String {
        sequence += 1
        return String(format: "%04d-%@", sequence, action)
    }

    private func lastStepEntry() throws -> JournalEntry {
        guard let entry = try automation.session()?.journal.entries().last(where: { $0.event == .step }) else {
            throw MobileControlError.message("the session's journal has no step")
        }
        return entry
    }

    /// Writes the plan of the launch and the actions of path, exported
    /// from their journal entries. Returns its path in the output.
    private func writePlan(path: [Int], named name: String) throws -> String {
        guard let launchEntry else { preconditionFailure("the crawl launched the app first") }
        let entries = [launchEntry] + path.map { action(of: $0).entry }
        guard let plan = try JournalExport.plan(entries).plan else {
            throw MobileControlError.message("the journal's entries hold no plan for \(name)")
        }
        let relative = "plans/\(name).json"
        try JSONEncoder.prettyPrinted.encode(plan).write(to: options.output.appending(path: relative))
        return relative
    }

    /// Replays each screen's plan and checks that it ends on the screen.
    /// Returns the plans replayed and those that reached their screens.
    private func checkPlans() throws -> (Int, Int) {
        var reaching = 0
        // A plan ends at its last action, and the crawl read each screen once it settled.
        let settle = Command.waitStable(quietSeconds: ScreenChanges.quietSeconds, timeout: JournalExport.settleTimeout)
        for index in graph.screens.indices {
            guard let relative = graph.screens[index].plan else { continue }
            let plan = try Plan.read(options.output.appending(path: relative))
            let report = try automation.run(try plan.run(variables: [:]), options: session, artifacts: steps)
            let ended: Int?
            if let failed = report.results.first(where: { $0.status == .failed }) {
                note("\(relative) fails at \(failed.id): \(failed.error ?? "no error")")
                ended = nil
            } else if try play([Step(id: nextId("waitStable"), settle)])[0].status == .ok,
                case .screen(let fingerprint, _, _, _) = try observe()
            {
                ended = graph.index(of: fingerprint)
                note("\(relative) ends on \(ended.map { graph.screens[$0].id } ?? "a screen the crawl did not find")")
            } else {
                note("\(relative) ends on a screen that does not settle or cannot be read")
                ended = nil
            }
            if ended == index { reaching += 1 }
            graph.update(screen: index) { $0.planReaches = ended == index }
        }
        return (graph.screens.count, reaching)
    }
}
