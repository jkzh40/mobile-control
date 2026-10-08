import Foundation
import MobileControlProtocol
import XCTest

@testable import MobileControlCLI

final class MobileControlCLITests: XCTestCase {
    func testDecodesAndFiltersDiscoveredDevices() throws {
        let data = Data(
            """
            [
              {
                "name": "Test iPhone ",
                "identifier": "PHONE-1",
                "platform": "com.apple.platform.iphoneos",
                "simulator": false,
                "available": true,
                "operatingSystemVersion": "26.5"
              },
              {
                "name": "iPad Simulator",
                "identifier": "SIM-1",
                "platform": "com.apple.platform.iphonesimulator",
                "simulator": true,
                "available": false,
                "operatingSystemVersion": "26.4"
              },
              {
                "name": "Mac",
                "identifier": "MAC-1",
                "platform": "com.apple.platform.macosx"
              }
            ]
            """.utf8
        )

        let devices = try DeviceDiscovery.decode(data)
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0].name, "iPad Simulator")
        XCTAssertEqual(devices[0].kind, .simulator)
        XCTAssertEqual(devices[1].name, "Test iPhone")
        XCTAssertEqual(devices[1].kind, .physical)
        XCTAssertEqual(DeviceDiscovery.matching("phone", in: devices), [devices[1]])
        XCTAssertEqual(DeviceDiscovery.matching("sim-1", in: devices), [devices[0]])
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

    func testConfigurationUsesConfiguredXDGConfigHome() {
        let file = XDGDirectories.configurationFile(
            environment: ["XDG_CONFIG_HOME": "/tmp/custom-config"],
            homeDirectory: URL(fileURLWithPath: "/Users/example")
        )

        XCTAssertEqual(
            file.path,
            "/tmp/custom-config/mobile-control/config.json"
        )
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

    func testArtifactsUseConfiguredXDGStateHome() {
        let directory = XDGDirectories.artifactsDirectory(
            environment: ["XDG_STATE_HOME": "/tmp/custom-state"],
            homeDirectory: URL(fileURLWithPath: "/Users/example")
        )

        XCTAssertEqual(
            directory.path,
            "/tmp/custom-state/mobile-control/artifacts"
        )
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

    func testInstalledAppJSONHasStableKeys() throws {
        let app = InstalledApp(
            name: "Settings",
            bundleIdentifier: "com.apple.Preferences"
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(app))
                as? [String: String]
        )

        XCTAssertEqual(object["name"], "Settings")
        XCTAssertEqual(object["bundleIdentifier"], "com.apple.Preferences")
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

    func testPlanRoundTripsThroughJSON() throws {
        let plan = AutomationPlan(
            bundleIdentifier: "com.example.app",
            initialState: "launch",
            commands: [
                AutomationCommand(
                    id: "submit",
                    action: "tap",
                    selector: ElementSelector(
                        type: "button",
                        identifier: "login.submit"
                    ),
                    timeout: 7
                )
            ]
        )

        let decoded = try JSONDecoder().decode(
            AutomationPlan.self,
            from: JSONEncoder().encode(plan)
        )

        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.bundleIdentifier, "com.example.app")
        XCTAssertEqual(decoded.initialState, "launch")
        XCTAssertEqual(decoded.commands.first?.id, "submit")
        XCTAssertEqual(decoded.commands.first?.selector?.identifier, "login.submit")
        XCTAssertEqual(decoded.commands.first?.timeout, 7)
    }

    func testAppendingCapturePreservesPlanAndAddsFinalCommand() {
        let plan = AutomationPlan(
            bundleIdentifier: "com.example.app",
            initialState: "activate",
            commands: [AutomationCommand(action: "tap")]
        )

        let captured = plan.appending(
            AutomationCommand(
                id: "final-screenshot",
                action: "screenshot",
                name: "screenshot.png"
            )
        )

        XCTAssertEqual(captured.bundleIdentifier, plan.bundleIdentifier)
        XCTAssertEqual(captured.initialState, plan.initialState)
        XCTAssertEqual(captured.commands.count, 2)
        XCTAssertEqual(captured.commands.last?.action, "screenshot")
        XCTAssertEqual(captured.commands.last?.name, "screenshot.png")
    }

    func testCoordinateGestureRoundTripsThroughJSON() throws {
        let plan = AutomationPlan(
            bundleIdentifier: "com.example.app",
            commands: [
                AutomationCommand(
                    action: "coordinateSwipe",
                    duration: 0.05,
                    x: 603,
                    y: 2100,
                    endX: 603,
                    endY: 600,
                    coordinateSpace: "pixels",
                    velocity: "fast",
                    holdDuration: 0
                )
            ]
        )

        let decoded = try JSONDecoder().decode(
            AutomationPlan.self,
            from: JSONEncoder().encode(plan)
        )
        let gesture = try XCTUnwrap(decoded.commands.first)

        XCTAssertEqual(gesture.action, "coordinateSwipe")
        XCTAssertEqual(gesture.coordinateSpace, "pixels")
        XCTAssertEqual(gesture.x, 603)
        XCTAssertEqual(gesture.y, 2100)
        XCTAssertEqual(gesture.endX, 603)
        XCTAssertEqual(gesture.endY, 600)
        XCTAssertEqual(gesture.velocity, "fast")
        XCTAssertEqual(gesture.holdDuration, 0)
    }

    /// Plan files spell these keys. A renamed property would drop them silently.
    func testTouchGesturePlanDecodesFromItsJSONKeys() throws {
        let json = """
            {"version": 1, "bundleIdentifier": "com.example.app", "waitsForIdle": false,
             "commands": [{"action": "gesture", "coordinateSpace": "points",
                           "touches": [[{"x": 10, "y": 20, "t": 0}, {"x": 30, "y": 40, "t": 0.5}]]}]}
            """
        let plan = try JSONDecoder().decode(AutomationPlan.self, from: Data(json.utf8))
        let touches = try XCTUnwrap(plan.commands.first?.touches)

        XCTAssertEqual(plan.waitsForIdle, false)
        XCTAssertEqual(touches.count, 1)
        XCTAssertEqual(touches[0].last?.x, 30)
        XCTAssertEqual(touches[0].last?.y, 40)
        XCTAssertEqual(touches[0].last?.t, 0.5)
    }

    func testInjectPlanAddsRunnerEnvironmentVariable() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "mobile-control-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appending(path: "MobileControl.xcodeproj"),
            withIntermediateDirectories: true
        )

        let source = root.appending(path: "input.xctestrun")
        let original: [String: Any] = [
            "MobileControlUITests": [
                "BlueprintName": "MobileControlUITests",
                "EnvironmentVariables": ["EXISTING": "value"],
            ]
        ]
        let originalData = try PropertyListSerialization.data(
            fromPropertyList: original,
            format: .xml,
            options: 0
        )
        try originalData.write(to: source)

        let plan = AutomationPlan(
            bundleIdentifier: "com.example.app",
            commands: [AutomationCommand(action: "tree")]
        )
        let executor = MobileControlExecutor(
            layout: ProjectLayout(root: root),
            device: "device",
            team: nil
        )
        let destination = try executor.inject(
            plan: plan,
            into: source,
            recordVideo: true
        )

        let patched =
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: destination),
                format: nil
            ) as? [String: Any]
        let test = patched?["MobileControlUITests"] as? [String: Any]
        let environment = test?["EnvironmentVariables"] as? [String: String]
        let encoded = try XCTUnwrap(
            environment?["MOBILE_CONTROL_PLAN_BASE64"]
        )
        let planData = try XCTUnwrap(Data(base64Encoded: encoded))
        let decoded = try JSONDecoder().decode(
            AutomationPlan.self,
            from: planData
        )

        XCTAssertEqual(environment?["EXISTING"], "value")
        XCTAssertEqual(test?["UserAttachmentLifetime"] as? String, "keepAlways")
        XCTAssertEqual(test?["SystemAttachmentLifetime"] as? String, "keepAlways")
        XCTAssertEqual(
            test?["PreferredScreenCaptureFormat"] as? String,
            "screenRecording"
        )
        XCTAssertEqual(decoded.bundleIdentifier, "com.example.app")
        XCTAssertEqual(decoded.commands.first?.action, "tree")
    }
}
