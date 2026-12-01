import Foundation
import XCTest

@testable import MobileControlCore

final class AppInstallationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func app(_ path: String, _ bundleIdentifier: String) throws {
        let app = root.appending(path: path)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": bundleIdentifier], format: .binary, options: 0
        ).write(to: app.appending(path: "Info.plist"))
    }

    /// Fails if an .ipa's identifier is read from another Info.plist that
    /// its Payload pattern matches, such as a watch app's inside the app.
    func testAnIPAsBundleIdentifierIsItsOwnAppsNotANestedOnes() throws {
        try app("Payload/Example.app", "com.example.app")
        try app("Payload/Example.app/Watch/Watch.app", "com.example.app.watch")
        try ProcessRunner.run(["zip", "-qr", "Example.ipa", "Payload"], currentDirectory: root, capture: true)

        XCTAssertEqual(
            try AppInstallation.bundleIdentifier(at: root.appending(path: "Example.ipa").path), "com.example.app")
    }

    /// Fails if a reset uninstalls the app before it checks that path holds
    /// the same app, which would leave the device without it.
    func testAResetFromAnotherAppsBundleFailsBeforeItUninstalls() throws {
        try app("Other.app", "com.example.other")
        let device = DiscoveredDevice(
            name: "Nowhere", identifier: "NONE", kind: .physical, available: true, operatingSystemVersion: "27.0")

        XCTAssertThrowsError(
            try AppInstallation.reset("com.example.app", from: root.appending(path: "Other.app").path, on: device)
        ) {
            XCTAssertEqual(
                $0.localizedDescription,
                "\(root.appending(path: "Other.app").path) holds com.example.other, not com.example.app")
        }
    }
}
