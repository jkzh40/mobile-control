import MobileControlKit
import XCTest

@testable import MobileControlCore

final class StandInTests: XCTestCase {
    private func event(_ message: String, thread: Int, process: String) throws -> String {
        let object: [String: Any] = [
            "eventMessage": message, "threadID": thread,
            "processImagePath": "/data/Containers/\(process).app/\(process)",
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func entry(_ url: String, source: String? = nil) throws -> String {
        let object: [String: Any] = [
            "request": ["url": url], "timings": ["send": -1, "wait": 12, "receive": -1, "dns": -1],
            "_sourceApplicationBundleIdentifier": source ?? NSNull(),
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// Fails when the pieces of a long entry join across threads, when
    /// another app's entry or the summary line gets in, or when a cached
    /// answer keeps the -1 timings that HAR 1.2 does not allow.
    func testJoinsAnEntrysPiecesByThreadAndKeepsTheAppsEntries() throws {
        let long = try entry("https://example.com/long")
        let split = long.index(long.startIndex, offsetBy: 20)
        let lines = [
            try event("<incomplete> " + long[..<split], thread: 1, process: "Fetch"),
            try event(try entry("https://other.example/"), thread: 2, process: "Safari"),
            try event(String(long[split...]), thread: 1, process: "Fetch"),
            try event(
                try entry("https://example.com/background", source: "dev.fetch"), thread: 3, process: "nsurlsessiond"),
            #"{"count":3,"finished":1}"#,
        ]
        let log = Data(lines.joined(separator: "\n").utf8)

        let entries = try NetworkRecording.entries(in: log, executable: "Fetch", bundleIdentifier: "dev.fetch")

        XCTAssertEqual(
            entries.map { ($0["request"] as? [String: Any])?["url"] as? String },
            ["https://example.com/long", "https://example.com/background"])
        XCTAssertEqual(entries.map { $0["_process"] as? String }, ["Fetch", "nsurlsessiond"])
        let timings = try XCTUnwrap(entries[0]["timings"] as? [String: Int])
        XCTAssertEqual(timings, ["send": 0, "wait": 12, "receive": 0, "dns": -1])
        XCTAssertEqual(try NetworkRecording.entries(in: log, executable: nil, bundleIdentifier: nil).count, 3)
    }

    /// Fails when a stand-in's library replaces the launch's own
    /// DYLD_INSERT_LIBRARIES, when a device launch gets the variable, or when
    /// a folder outside StandIns/ passes as a stand-in.
    func testAddsTheLibraryAfterTheLaunchsOwnAndRefusesADevice() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "StandIns/network")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "network.m"))
        let library = root.appending(path: ".build/stand-ins/network.dylib")
        try FileManager.default.createDirectory(
            at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: library)
        let launch = Launch(
            bundleIdentifier: "dev.fetch", environment: ["DYLD_INSERT_LIBRARIES": "/own.dylib"], standIns: ["network"])
        let simulator = DiscoveredDevice(
            name: "iPhone", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27.0")
        let device = DiscoveredDevice(
            name: "iPad", identifier: "PAD", kind: .physical, available: true, operatingSystemVersion: "27.2")

        let resolved = try StandInLibraries(root: root).launching(launch, on: simulator)

        XCTAssertEqual(resolved.environment["DYLD_INSERT_LIBRARIES"], "/own.dylib:\(library.path)")
        XCTAssertEqual(resolved.standIns, [])
        XCTAssertThrowsError(try StandInLibraries(root: root).launching(launch, on: device))
        var outside = launch
        outside.standIns = [".."]
        XCTAssertThrowsError(try StandInLibraries(root: root).launching(outside, on: simulator)) {
            XCTAssertTrue("\($0)".contains("no stand-in named .."), "\($0)")
        }
    }
}
