import MobileControlKit
import XCTest

@testable import MobileControlCore

final class SimulatorClockTests: XCTestCase {
    /// Fails when Core's writer and StandIns/clock's reader stop agreeing on
    /// the state file: a key, a unit or where an app's own clock goes.
    func testWritesTheStateFileThatTheLibrarysFixtureHolds() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../StandIns/clock/clock.json")
        let state = ClockState(
            device: ClockState.Entry(offset: -86_400, anchor: 1_800_000_000, rate: 2, zone: "Europe/Stockholm"),
            apps: [
                "dev.local.mobilecontrol.clock": ClockState.Entry(
                    offset: 3600, anchor: 1_800_000_000, rate: 0, zone: "Asia/Tokyo")
            ])

        XCTAssertEqual(
            String(decoding: try state.encoded(), as: UTF8.self), try String(contentsOf: fixture, encoding: .utf8))
        XCTAssertEqual(try ClockState.read(fixture), state)
    }

    /// Fails when StandIns/clock/clock.m stops reading a key of the fixture,
    /// or reads another path or notification than Core writes and posts.
    func testTheLibraryReadsWhatCoreWrites() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../StandIns/clock")
        let library = try String(contentsOf: folder.appending(path: "clock.m"), encoding: .utf8)
        let fixture = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "clock.json"))) as? [String: Any]
        )
        let entry = try XCTUnwrap(fixture["device"] as? [String: Any])

        for key in Array(fixture.keys) + Array(entry.keys) {
            XCTAssertTrue(library.contains("[@\"\(key)\"]"), "clock.m does not read \(key)")
        }
        XCTAssertTrue(library.contains("@\"\(SimulatorClock.statePath)\""))
        XCTAssertTrue(library.contains("notify_register_dispatch(\"\(SimulatorClock.changed)\""))
    }

    /// Fails when a change makes the clock jump: now read in another zone
    /// than the one set with it, a rate that restarts the clock from the
    /// Mac's time, or a reset that keeps the zone.
    func testEachChangeMovesTheClockFromWhereItShows() throws {
        let real = 1_800_000_000.25
        let now = try ClockState.applying(
            ClockChange(zone: "Europe/Stockholm", now: "2027-03-28T01:59:50"), to: nil, at: real)
        let expected = try XCTUnwrap(
            ClockChange.date("2027-03-28T00:59:50Z", in: TimeZone(identifier: "UTC")!)?.timeIntervalSince1970)
        XCTAssertEqual(ClockState.moved(now, real), expected, accuracy: 0.001)
        XCTAssertEqual(ClockState.moved(now, real + 10), expected + 10, accuracy: 0.001)

        let stopped = try ClockState.applying(ClockChange(rate: 0), to: now, at: real + 10)
        XCTAssertEqual(ClockState.moved(stopped, real + 100), expected + 10, accuracy: 0.001)
        XCTAssertEqual(stopped?.zone, "Europe/Stockholm")

        let fast = try ClockState.applying(ClockChange(shift: "+1d", rate: 60), to: stopped, at: real + 100)
        XCTAssertEqual(ClockState.moved(fast, real + 101), expected + 10 + 86_400 + 60, accuracy: 0.001)

        XCTAssertNil(try ClockState.applying(ClockChange(reset: true), to: fast, at: real + 200))
    }
}
