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

    public init(plan: String, repetition: Repetition, reports: [Report], footprints: [Int?]? = nil) {
        self.plan = plan
        repeats = reports.count
        passed = reports.count(where: \.succeeded)
        freshLaunch = repetition.freshLaunch
        steps = StepStatistics.over(reports.map(\.allResults))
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
    /// failed over played.
    public var failureRate: Double
    /// Each error the step failed or was skipped with, the most frequent first.
    public var errors: [ErrorCount]?
    /// Over the plays that passed: a failure's seconds hold its timeout.
    public var seconds: Spread?
    public var response: Spread?
    public var settled: Spread?

    /// The statistics of each step, in the order the repeats first played
    /// them. Each element of repeats holds one repeat's results.
    public static func over(_ repeats: [[StepResult]]) -> [StepStatistics] {
        var order: [String] = []
        var plays: [String: [StepResult]] = [:]
        for result in repeats.joined() {
            if plays[result.id] == nil { order.append(result.id) }
            plays[result.id, default: []].append(result)
        }
        return order.compactMap { id in plays[id].map(StepStatistics.init) }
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
