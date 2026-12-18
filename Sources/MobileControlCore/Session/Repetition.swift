import Foundation
import MobileControlKit

/// How run --repeat plays a plan: times over, each repeat from a fresh
/// launch unless freshLaunch is off.
public struct Repetition: Sendable {
    public let times: Int
    public let freshLaunch: Bool

    public init(times: Int, freshLaunch: Bool) {
        self.times = times
        self.freshLaunch = freshLaunch
    }

    /// The run of each repeat. With freshLaunch, each starts with a launch,
    /// in place of an activate or a target. Without, the first plays as
    /// written and each later one activates the app the first started, in
    /// place of a launch.
    public func runs(of run: PlanRun) -> [PlanRun] {
        (1...times).map { index in
            guard let start = run.steps.first else { return run }
            var repeated = run
            switch start.command {
            case .activate(let app), .target(let app):
                guard freshLaunch else { return run }
                repeated.steps[0] = Step(id: "launch", .launch(Launch(bundleIdentifier: app)), isPrologue: true)
            case .launch(let launch):
                guard !freshLaunch, index > 1 else { return run }
                repeated.steps[0] = Step(
                    id: "activate", .activate(bundleIdentifier: launch.bundleIdentifier), isPrologue: true)
            default: return run
            }
            return repeated
        }
    }
}

/// The plans run --repeat plays, each repetition's times over, plan by plan.
public struct RepeatedPlans {
    public struct Plan {
        public var name: String
        public var app: String
        public var run: PlanRun
        /// The directory that holds the plan's repeat-<n>, "" for the run's own.
        public var directory: String

        public init(name: String, app: String, run: PlanRun, directory: String) {
            self.name = name
            self.app = app
            self.run = run
            self.directory = directory
        }
    }

    /// Plays runs in their directories, and calls its closure with each
    /// run's position and report before the next run plays.
    public typealias Play = (
        _ runs: [PlanRun], _ directories: [String], _ afterEach: (Int, Report) throws -> Void
    ) throws -> [Report]

    public let plans: [Plan]
    public let repetition: Repetition

    public init(_ plans: [Plan], repetition: Repetition) {
        self.plans = plans
        self.repetition = repetition
    }

    /// Plays each repeat, writes its report.json, and returns per plan its
    /// RepeatReport and its repeats' reports. With memory, reads the app's
    /// footprint after each repeat and runs leaks after the plan's last.
    public func play(memory: MemoryProbe?, with play: Play) throws -> [(report: RepeatReport, repeats: [Report])] {
        let runs = plans.map { repetition.runs(of: $0.run) }
        let directories = plans.flatMap { plan in (1...repetition.times).map { plan.directory + "repeat-\($0)" } }
        var footprints: [[Int?]] = plans.map { _ in [] }
        var leaks: [LeaksSummary?] = plans.map { _ in nil }
        let reports = try play(Array(runs.joined()), directories) { index, report in
            let directory = URL(fileURLWithPath: report.artifacts)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder.prettyPrinted.encode(report).write(to: directory.appending(path: "report.json"))
            guard let memory else { return }
            let (plan, offset) = index.quotientAndRemainder(dividingBy: repetition.times)
            let app = plans[plan].app
            guard let pid = try memory.pid(app) else {
                note("\(app) does not run after repeat \(offset + 1): no footprint")
                footprints[plan].append(nil)
                return
            }
            footprints[plan].append(try memory.footprint(pid, directory.appending(path: "footprint.json")))
            if offset == repetition.times - 1 {
                note("running leaks on \(app), which takes a few seconds")
                leaks[plan] = try memory.leaks(pid, directory.deletingLastPathComponent().appending(path: "leaks.txt"))
            }
        }
        return plans.indices.map { index in
            let ofPlan = Array(reports[index * repetition.times..<(index + 1) * repetition.times])
            var report = RepeatReport(
                plan: plans[index].name, repetition: repetition, runs: runs[index], reports: ofPlan,
                footprints: memory == nil ? nil : footprints[index])
            report.memory?.leaks = leaks[index]
            return (report, ofPlan)
        }
    }
}

/// What run --repeat found over the repeats of one plan.
public struct RepeatReport: Codable, Sendable {
    public var plan: String
    public var repeats: Int
    /// The repeats with no failed step.
    public var passed: Int
    public var freshLaunch: Bool
    public var steps: [StepStatistics]
    public var memory: MemoryTrend?
    public var runs: [RepeatedRun]

    /// Each element of runs is the run that gave the report at its index.
    public init(
        plan: String, repetition: Repetition, runs played: [PlanRun], reports: [Report], footprints: [Int?]? = nil
    ) {
        self.plan = plan
        repeats = reports.count
        passed = reports.count(where: \.succeeded)
        freshLaunch = repetition.freshLaunch
        steps = StepStatistics.over(reports.map(\.allResults), planned: played.map { $0.steps + $0.finally })
        memory = footprints.map(MemoryTrend.init(footprints:))
        runs = reports.enumerated().map { index, report in
            RepeatedRun(
                repeat: index + 1, succeeded: report.succeeded, artifacts: report.artifacts,
                failedStep: report.allResults.first { $0.status == .failed }?.id,
                footprint: footprints?[index])
        }
    }

    public var succeeded: Bool { passed == repeats }
}

public struct RepeatedRun: Codable, Sendable {
    public var `repeat`: Int
    public var succeeded: Bool
    /// The repeat's directory, which holds its report.json.
    public var artifacts: String
    public var failedStep: String?
    /// The app's memory footprint in bytes after the repeat.
    public var footprint: Int?
}

/// One step's results over the repeats that played it, by its id.
public struct StepStatistics: Codable, Sendable, Equatable {
    public struct ErrorCount: Codable, Sendable, Equatable {
        public var error: String
        public var count: Int
    }

    public var id: String
    public var action: String
    /// The repeats that played the step. A failed step before it leaves it out.
    public var played: Int
    public var failed: Int
    public var skipped: Int
    /// failed over played, nil when no repeat played the step.
    public var failureRate: Double?
    /// Each error the step failed or was skipped with, the most frequent first.
    public var errors: [ErrorCount]?
    /// Over the plays that passed: a failure's seconds hold its timeout.
    public var seconds: Spread?
    public var response: Spread?
    public var settled: Spread?

    /// The statistics of each step, in the order the repeats first played
    /// them. Each element of repeats holds one repeat's results. A planned
    /// step that no repeat reached follows the planned step before it, with
    /// played 0.
    public static func over(_ repeats: [[StepResult]], planned: [[Step]] = []) -> [StepStatistics] {
        var order: [String] = []
        var plays: [String: [StepResult]] = [:]
        for result in repeats.joined() {
            if plays[result.id] == nil { order.append(result.id) }
            plays[result.id, default: []].append(result)
        }
        var actions: [String: String] = [:]
        for steps in planned {
            var next = 0
            for step in steps {
                guard let id = step.id else { continue }
                if let index = order.firstIndex(of: id) {
                    next = index + 1
                } else {
                    order.insert(id, at: next)
                    actions[id] = step.command.action
                    next += 1
                }
            }
        }
        return order.map { id in
            plays[id].map(StepStatistics.init) ?? StepStatistics(unplayed: id, action: actions[id]!)
        }
    }

    init(unplayed id: String, action: String) {
        self.id = id
        self.action = action
        played = 0
        failed = 0
        skipped = 0
    }

    init(_ plays: [StepResult]) {
        id = plays[0].id
        action = plays[0].action
        played = plays.count
        failed = plays.count { $0.status == .failed }
        skipped = plays.count { $0.status == .skipped }
        failureRate = Double(failed) / Double(played)
        var counts: [String: Int] = [:]
        var order: [String] = []
        for play in plays where play.status != .ok {
            let error = play.error ?? "\(play.action) failed"
            if counts[error] == nil { order.append(error) }
            counts[error, default: 0] += 1
        }
        let errors = order.map { ErrorCount(error: $0, count: counts[$0]!) }.sorted { $0.count > $1.count }
        self.errors = errors.isEmpty ? nil : errors
        let passed = plays.filter { $0.status == .ok }
        seconds = Spread(passed.map(\.seconds))
        response = Spread(passed.compactMap { $0.measurement?.response })
        settled = Spread(passed.compactMap { $0.measurement?.settled })
    }
}

/// The median of a step's samples and their range, which with a handful of
/// repeats says more than a deviation.
public struct Spread: Codable, Sendable, Equatable {
    public var samples: Int
    public var median: Double
    public var minimum: Double
    public var maximum: Double

    /// Nil without samples.
    init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        samples = sorted.count
        median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        minimum = sorted[0]
        maximum = sorted[sorted.count - 1]
    }
}

/// The app's footprint over the repeats. Without a fresh launch, a footprint
/// that grows on every repeat points to a leak.
public struct MemoryTrend: Codable, Sendable, Equatable {
    /// Bytes after each repeat. Nil where the app had exited.
    public var footprints: [Int?]
    /// The least-squares slope over the repeats that have a footprint, in
    /// bytes a repeat: one noisy sample moves it less than it moves the
    /// difference of the first and the last.
    public var growthPerRepeat: Double?
    /// True when each footprint exceeds the one before, over two or more.
    public var growsEveryRepeat: Bool
    public var leaks: LeaksSummary?

    init(footprints: [Int?]) {
        self.footprints = footprints
        let points = footprints.enumerated().compactMap { index, bytes in bytes.map { (Double(index), Double($0)) } }
        growthPerRepeat = Self.slope(points)
        let measured = footprints.compactMap { $0 }
        growsEveryRepeat =
            measured.count == footprints.count && measured.count > 1
            && zip(measured, measured.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// Nil under two points.
    static func slope(_ points: [(x: Double, y: Double)]) -> Double? {
        guard points.count > 1 else { return nil }
        let meanX = points.map(\.x).reduce(0, +) / Double(points.count)
        let meanY = points.map(\.y).reduce(0, +) / Double(points.count)
        let covariance = points.map { ($0.x - meanX) * ($0.y - meanY) }.reduce(0, +)
        let variance = points.map { ($0.x - meanX) * ($0.x - meanX) }.reduce(0, +)
        return covariance / variance
    }
}
