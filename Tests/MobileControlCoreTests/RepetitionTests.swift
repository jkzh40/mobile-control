import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class RepetitionTests: XCTestCase {
    private func result(
        _ id: String, _ status: StepResult.Status = .ok, seconds: Double, error: String? = nil,
        response: Double? = nil
    ) -> StepResult {
        var result = StepResult(id: id, action: "tap", status: status, seconds: seconds, error: error, output: nil)
        result.measurement = response.map {
            ResponseMeasurement(
                response: $0, settled: $0 + 0.3, quiet: 0.3, timeout: 5, frames: 20, framesPerSecond: 58,
                captureSeconds: 0.02)
        }
        return result
    }

    private func assert(
        _ spread: Spread?, samples: Int, median: Double, minimum: Double, maximum: Double, line: UInt = #line
    ) {
        guard let spread else { return XCTFail("no spread", line: line) }
        XCTAssertEqual(spread.samples, samples, line: line)
        XCTAssertEqual(spread.median, median, accuracy: 1e-9, line: line)
        XCTAssertEqual(spread.minimum, minimum, accuracy: 1e-9, line: line)
        XCTAssertEqual(spread.maximum, maximum, accuracy: 1e-9, line: line)
    }

    /// Fails if a failure's timeout enters the spread, if a step a failure
    /// left unplayed counts as played, or if errors lose their counts.
    func testStatisticsOverRepeatsWithAFlakyStep() {
        let missing = "no element matches label General"
        let repeats = [
            [
                result("launch", seconds: 1.9), result("general", seconds: 0.52, response: 0.11),
                result("about", seconds: 0.40),
            ],
            [result("launch", seconds: 2.1), result("general", .failed, seconds: 5.0, error: missing)],
            [
                result("launch", seconds: 2.0), result("general", seconds: 0.48, response: 0.09),
                result("about", seconds: 0.44),
            ],
            [result("launch", seconds: 2.4), result("general", .failed, seconds: 5.0, error: missing)],
            [
                result("launch", seconds: 1.8), result("general", seconds: 0.61, response: 0.15),
                result("about", .skipped, seconds: 0.1, error: "optional"),
            ],
        ]

        let statistics = StepStatistics.over(repeats)

        XCTAssertEqual(statistics.map(\.id), ["launch", "general", "about"])
        let launch = statistics[0]
        XCTAssertEqual(launch.failureRate, 0)
        XCTAssertNil(launch.errors)
        assert(launch.seconds, samples: 5, median: 2.0, minimum: 1.8, maximum: 2.4)
        let general = statistics[1]
        XCTAssertEqual([general.played, general.failed], [5, 2])
        XCTAssertEqual(general.failureRate, 0.4)
        XCTAssertEqual(general.errors, [.init(error: missing, count: 2)])
        assert(general.seconds, samples: 3, median: 0.52, minimum: 0.48, maximum: 0.61)
        XCTAssertEqual(general.response?.median, 0.11)
        XCTAssertEqual(general.settled?.maximum ?? 0, 0.45, accuracy: 1e-9)
        let about = statistics[2]
        XCTAssertEqual([about.played, about.failed, about.skipped], [3, 0, 1])
        assert(about.seconds, samples: 2, median: 0.42, minimum: 0.40, maximum: 0.44)
        XCTAssertNil(about.response)
    }

    /// Fails if a step that no repeat reached drops out of the report, or
    /// lands away from its place in the plan.
    func testAStepNoRepeatReachedIsListedUnplayed() {
        let planned = Plan(
            bundleIdentifier: "com.apple.Preferences", initialState: .launch,
            commands: [
                Step(id: "general", .tap(ElementQuery(ElementSelector(label: "General")))),
                Step(id: "missing", .tap(ElementQuery(ElementSelector(label: "No Such Row")))),
                Step(id: "about", .tap(ElementQuery(ElementSelector(label: "About")))),
            ]
        ).steps
        let failing = [
            result("launch", seconds: 2), result("idle-waits", seconds: 0), result("general", seconds: 0.3),
            result("missing", .failed, seconds: 2, error: "no element"), result("final", seconds: 0.1),
        ]

        let statistics = StepStatistics.over([failing, failing], planned: [planned, planned])

        XCTAssertEqual(statistics.map(\.id), ["launch", "idle-waits", "general", "missing", "about", "final"])
        XCTAssertEqual([statistics[4].played, statistics[4].failed], [0, 0])
        XCTAssertEqual(statistics[4].action, "tap")
        XCTAssertNil(statistics[4].failureRate)
        XCTAssertEqual(statistics[3].failureRate, 1)
    }

    /// Fails if a footprint or a leaks report lands on the wrong plan, or
    /// leaks runs after a repeat other than a plan's last.
    func testMemoryGroupsByPlan() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func plan(_ name: String, _ app: String) -> RepeatedPlans.Plan {
            RepeatedPlans.Plan(
                name: name, app: app, run: PlanRun(steps: Plan.steps([.screenshot], on: app)), directory: name + "/")
        }
        let repeated = RepeatedPlans(
            [plan("settings", "com.apple.Preferences"), plan("maps", "com.apple.Maps")],
            repetition: Repetition(times: 3, freshLaunch: false))
        var footprint = 0
        var leaked: [String] = []
        let probe = MemoryProbe(
            pid: { $0 == "com.apple.Maps" ? 2 : 1 },
            footprint: { pid, _ in
                footprint += 1
                return Int(pid) * 100 + footprint
            },
            leaks: { pid, file in
                leaked.append(file.deletingLastPathComponent().lastPathComponent)
                return LeaksSummary(leaks: Int(pid), bytes: 0, file: file.path)
            })

        let played = try repeated.play(memory: probe) { runs, directories, afterEach in
            XCTAssertEqual(directories.first, "settings/repeat-1")
            XCTAssertEqual(directories.last, "maps/repeat-3")
            return try runs.indices.map { index in
                let report = Report(
                    device: "iPad", artifacts: root.appending(path: directories[index]),
                    results: [result("1-screenshot", seconds: 0.1)], videos: [])
                try afterEach(index, report)
                return report
            }
        }

        XCTAssertEqual(played.map { $0.report.memory?.footprints }, [[101, 102, 103], [204, 205, 206]])
        XCTAssertEqual(played.map { $0.report.memory?.leaks?.leaks }, [1, 2])
        XCTAssertEqual(leaked, ["settings", "maps"])
        XCTAssertEqual(played.map(\.repeats.count), [3, 3])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "maps/repeat-2/report.json").path))
    }

    /// Fails if a repeat keeps a running app when it should start afresh,
    /// or relaunches it when it should keep it.
    func testRepeatsStartFromALaunchUnlessFreshLaunchIsOff() {
        let activates = PlanRun(steps: Plan.steps([.screenshot], on: "com.apple.Preferences"))
        let launches = PlanRun(
            steps: Plan(bundleIdentifier: "com.apple.Preferences", initialState: .launch, commands: []).steps)
        func starts(_ run: PlanRun, fresh: Bool) -> [String] {
            Repetition(times: 3, freshLaunch: fresh).runs(of: run).map { $0.steps[0].command.action }
        }

        XCTAssertEqual(starts(activates, fresh: true), ["launch", "launch", "launch"])
        XCTAssertEqual(starts(launches, fresh: true), ["launch", "launch", "launch"])
        XCTAssertEqual(starts(activates, fresh: false), ["activate", "activate", "activate"])
        XCTAssertEqual(starts(launches, fresh: false), ["launch", "activate", "activate"])
    }

    /// Fails if one noisy sample decides the trend, or a missing sample
    /// counts as growth.
    func testMemoryTrendIsTheSlopeOverTheRepeats() {
        let growing = MemoryTrend(footprints: [100, 110, 120, 130])
        XCTAssertEqual(growing.growthPerRepeat, 10)
        XCTAssertTrue(growing.growsEveryRepeat)

        let noisy = MemoryTrend(footprints: [100, 160, 100, 100, 100])
        XCTAssertEqual(noisy.growthPerRepeat ?? .nan, -6, accuracy: 1e-9)
        XCTAssertFalse(noisy.growsEveryRepeat)

        let exited = MemoryTrend(footprints: [100, nil, 120])
        XCTAssertEqual(exited.growthPerRepeat, 10)
        XCTAssertFalse(exited.growsEveryRepeat)
    }

    /// The formats of launchctl list, footprint --json and leaks on a
    /// simulator of iOS 26.5, Xcode 27.2.
    func testReadsTheSimulatorToolsOutput() throws {
        let list = """
            PID\tStatus\tLabel
            50769\t0\tUIKitApplication:com.apple.Spotlight[e91e][rb-legacy]
            -\t0\tUIKitApplication:com.apple.mobilecal.widget[1a2b][rb-legacy]
            51130\t0\tUIKitApplication:com.apple.mobilecal[4ecf][rb-legacy]
            """
        XCTAssertEqual(AppMemory.pid(of: "com.apple.mobilecal", inLaunchctlList: list), 51130)
        XCTAssertNil(AppMemory.pid(of: "com.apple.Preferences", inLaunchctlList: list))

        let json = Data(
            #"{"unit":"byte","bytes per unit":1,"processes":[{"name":"MobileCal","pid":51130,"footprint":49563880}]}"#
                .utf8)
        XCTAssertEqual(try AppMemory.footprint(inJSON: json, pid: 51130), 49_563_880)

        let file = URL(fileURLWithPath: "/tmp/leaks.txt")
        XCTAssertEqual(
            AppMemory.summary(inLeaksReport: "Process 51130: 3 leaks for 144 total leaked bytes.\n", file: file),
            LeaksSummary(leaks: 3, bytes: 144, file: file.path))
        XCTAssertEqual(
            AppMemory.summary(inLeaksReport: "Process 51130: 1 leak for 48 total leaked bytes.\n", file: file)?.leaks, 1
        )
    }
}
