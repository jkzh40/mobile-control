import Foundation
import XCTest

@testable import MobileControlCore

final class DiscoveryTests: XCTestCase {
    func testDiscoveryKeepsConnectedIOSDevicesAndIOSSimulators() throws {
        let devicectl = Data(
            """
            {"result": {"devices": [
              {"properties": {"hardware": {"udid": "PAD-1", "platform": "iOS", "reality": "physical"},
                              "state": {"name": "Test iPad "},
                              "software": {"osVersionNumber": {"stringValue": "27.0"}},
                              "connection": {"transportType": "wired"}}},
              {"properties": {"hardware": {"udid": "OFF-1", "platform": "iOS", "reality": "physical"},
                              "state": {"name": "Away"}, "connection": {}}},
              {"properties": {"hardware": {"udid": "SIM-X", "platform": "iOS", "reality": "simulated"},
                              "state": {"name": "Listed simulator"}}},
              {"properties": {"hardware": {"udid": "WATCH-1", "platform": "watchOS", "reality": "physical"},
                              "state": {"name": "Watch"}}}
            ]}}
            """.utf8)
        let simctl = Data(
            """
            {"devices": {
              "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [{"udid": "SIM-1", "name": "iPad Sim", "isAvailable": true}],
              "com.apple.CoreSimulator.SimRuntime.watchOS-12-0": [{"udid": "SIM-W", "name": "Watch Sim", "isAvailable": true}]
            }}
            """.utf8)

        XCTAssertEqual(
            try DeviceDiscovery.decodePhysical(devicectl),
            [
                DiscoveredDevice(
                    name: "Test iPad", identifier: "PAD-1", kind: .physical, available: true,
                    operatingSystemVersion: "27.0"),
                DiscoveredDevice(
                    name: "Away", identifier: "OFF-1", kind: .physical, available: false,
                    operatingSystemVersion: "unknown"),
            ])
        XCTAssertEqual(
            try DeviceDiscovery.decodeSimulators(simctl),
            [
                DiscoveredDevice(
                    name: "iPad Sim", identifier: "SIM-1", kind: .simulator, available: true,
                    operatingSystemVersion: "27.0")
            ])
    }

    /// A devicectl response that does not decode names the subcommand, as a
    /// bare DecodingError would not.
    func testInvalidDevicectlOutputNamesTheSubcommand() throws {
        let output = FileManager.default.temporaryDirectory.appending(path: "devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        try Data("{}".utf8).write(to: output)
        let arguments = ["device", "info", "apps", "--device", "PAD-1", "--include-all-apps"]

        for file in [output, output.appending(path: "missing")] {
            XCTAssertThrowsError(try Devicectl.read(file, from: arguments, decode: InstalledApps.decodeDeviceApps)) {
                XCTAssertTrue(
                    "\($0)".hasPrefix("devicectl device info apps returned invalid JSON: "), "\($0)")
            }
        }
    }

    func testResolvesExactAndUnambiguousDeviceMatches() throws {
        let devices = [
            DiscoveredDevice(
                name: "Personal iPhone",
                identifier: "PHONE-1",
                kind: .physical,
                available: true,
                operatingSystemVersion: "26.5"
            ),
            DiscoveredDevice(
                name: "iPhone Simulator",
                identifier: "SIM-1",
                kind: .simulator,
                available: true,
                operatingSystemVersion: "26.5"
            ),
        ]

        XCTAssertEqual(
            try DeviceDiscovery.resolve("PHONE-1", in: devices),
            devices[0]
        )
        XCTAssertEqual(
            try DeviceDiscovery.resolve("simulator", in: devices),
            devices[1]
        )
        XCTAssertThrowsError(try DeviceDiscovery.resolve("iphone", in: devices))
    }

    func testConfigurationUsesXDGDefaultForMissingOrRelativeConfigHome() {
        let home = URL(fileURLWithPath: "/Users/example")

        XCTAssertEqual(
            XDGDirectories.configurationFile(
                environment: [:],
                homeDirectory: home
            ).path,
            "/Users/example/.config/mobile-control/config.json"
        )
        XCTAssertEqual(
            XDGDirectories.configurationFile(
                environment: ["XDG_CONFIG_HOME": "relative/config"],
                homeDirectory: home
            ).path,
            "/Users/example/.config/mobile-control/config.json"
        )
    }

    func testGlobalConfigStoreRoundTrips() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "mobile-control-config-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let global = root.appending(path: "nested/config.json")
        let configured = MobileControlConfig(device: "simulator", team: "TEAM123")

        let store = MobileControlConfigStore(file: global)
        XCTAssertEqual(try store.load(), MobileControlConfig())
        try store.save(configured)
        XCTAssertEqual(try store.load(), configured)
    }

    func testArtifactsUseXDGDefaultForMissingOrRelativeStateHome() {
        let home = URL(fileURLWithPath: "/Users/example")

        XCTAssertEqual(
            XDGDirectories.artifactsDirectory(
                environment: [:],
                homeDirectory: home
            ).path,
            "/Users/example/.local/state/mobile-control/artifacts"
        )
        XCTAssertEqual(
            XDGDirectories.artifactsDirectory(
                environment: ["XDG_STATE_HOME": "relative/state"],
                homeDirectory: home
            ).path,
            "/Users/example/.local/state/mobile-control/artifacts"
        )
    }

    func testInstalledAppsMatchNamesAndBundleIdentifiers() {
        let apps = [
            InstalledApp(name: "Settings", bundleIdentifier: "com.apple.Preferences"),
            InstalledApp(name: "Example", bundleIdentifier: "com.example.mobile"),
        ]

        XCTAssertEqual(
            InstalledApps.matching("settings", in: apps),
            [apps[0]]
        )
        XCTAssertEqual(
            InstalledApps.matching("EXAMPLE.MOB", in: apps),
            [apps[1]]
        )
        XCTAssertEqual(InstalledApps.matching(nil, in: apps), apps)
    }

    func testDecodesDeviceAppResponse() throws {
        let data = Data(
            """
            {
              "result": {
                "apps": [
                  {"name": "Settings", "bundleIdentifier": "com.apple.Preferences"},
                  {"name": "Example", "bundleIdentifier": "com.example.mobile"},
                  {"name": "Missing identifier"}
                ]
              }
            }
            """.utf8
        )

        XCTAssertEqual(
            try InstalledApps.decodeDeviceApps(data),
            [
                InstalledApp(name: "Example", bundleIdentifier: "com.example.mobile"),
                InstalledApp(name: "Settings", bundleIdentifier: "com.apple.Preferences"),
            ]
        )
    }

    func testDecodesSimulatorAppPropertyList() throws {
        let propertyList: [String: Any] = [
            "com.apple.Preferences": ["CFBundleDisplayName": "Settings"],
            "com.example.mobile": ["CFBundleName": "Example"],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: propertyList,
            format: .xml,
            options: 0
        )

        XCTAssertEqual(
            try InstalledApps.decodeSimulatorApps(data),
            [
                InstalledApp(name: "Example", bundleIdentifier: "com.example.mobile"),
                InstalledApp(name: "Settings", bundleIdentifier: "com.apple.Preferences"),
            ]
        )
    }
}
