import Foundation
import XCTest

@testable import MobileControlCore

final class BuildTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-build-\(UUID().uuidString)")
        for (path, text) in [
            "iOS/MobileControlRunner/CommandExecutor.swift": "runner", "Sources/MobileControlKit/Plan.swift": "kit",
            "Sources/MobileControlCLI/Main.swift": "cli", "project.yml": "project",
        ] {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func fingerprint(xcode: String = "Xcode 27B52", team: String? = "TEAM") throws -> String {
        try RunnerFingerprint.compute(root: root, xcode: xcode, team: team)
    }

    /// A build is reused while its fingerprint holds, so a change the runner
    /// is built from must change it, and a change it is not built from must not.
    func testTheFingerprintFollowsWhatTheRunnerIsBuiltFrom() throws {
        let original = try fingerprint()
        try Data("cli changed".utf8).write(to: root.appending(path: "Sources/MobileControlCLI/Main.swift"))
        XCTAssertEqual(try fingerprint(), original)

        try Data("kit changed".utf8).write(to: root.appending(path: "Sources/MobileControlKit/Plan.swift"))
        let kitChanged = try fingerprint()
        XCTAssertNotEqual(kitChanged, original)
        try Data("added".utf8).write(to: root.appending(path: "iOS/MobileControlRunner/New.swift"))
        XCTAssertNotEqual(try fingerprint(), kitChanged)
        XCTAssertNotEqual(try fingerprint(xcode: "Xcode 27C1"), try fingerprint())
        XCTAssertNotEqual(try fingerprint(team: "OTHER"), try fingerprint())
    }

    func testOneSimulatorBuildServesEverySimulatorAndADeviceBuildOnlyItsDevices() {
        let build = CachedBuild(fingerprint: "f", testRun: "/x.xctestrun", devices: ["PAD"])
        let simulator = DiscoveredDevice(
            name: "Sim", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27")
        let pad = DiscoveredDevice(
            name: "Pad", identifier: "PAD", kind: .physical, available: true, operatingSystemVersion: "27")
        let phone = DiscoveredDevice(
            name: "Phone", identifier: "PHONE", kind: .physical, available: true, operatingSystemVersion: "27")

        XCTAssertTrue(build.serves(simulator, fingerprint: "f"))
        XCTAssertTrue(build.serves(pad, fingerprint: "f"))
        XCTAssertFalse(build.serves(phone, fingerprint: "f"))
        XCTAssertFalse(build.serves(pad, fingerprint: "g"))
    }
}
