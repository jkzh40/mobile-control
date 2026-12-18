import XCTest

@testable import MobileControlCore

final class AppLinksTests: XCTestCase {
    /// An app bundle with two URL types and an executable signed ad hoc
    /// with associated domains, as Xcode signs a build.
    private func builtApp() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "app-links-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appending(path: "Sample.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.sample", "CFBundleExecutable": "Sample",
            "CFBundleURLTypes": [
                ["CFBundleURLName": "main", "CFBundleURLSchemes": ["sample", "sample-beta"]],
                ["CFBundleURLName": "oauth", "CFBundleURLSchemes": ["com.example.sample.oauth"]],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Info.plist"))
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app.appending(path: "Sample").path)
        let entitlements = directory.appending(path: "Sample.entitlements")
        try PropertyListSerialization.data(
            fromPropertyList: [
                AppLinks.associatedDomains: [
                    "applinks:example.com", "webcredentials:example.com", "applinks:*.example.org",
                    "applinks:staging.example.com?mode=developer",
                ]
            ], format: .xml, options: 0
        ).write(to: entitlements)
        try ProcessRunner.run(
            ["codesign", "--force", "--sign", "-", "--entitlements", entitlements.path, app.path], capture: true)
        return app
    }

    func testReadsTheSchemesAndTheUniversalLinkDomainsOfABuiltApp() throws {
        let links = try AppLinks.read(try builtApp())

        XCTAssertEqual(
            links,
            AppLinks(
                bundleIdentifier: "com.example.sample", schemes: ["sample", "sample-beta", "com.example.sample.oauth"],
                domains: ["example.com", "*.example.org", "staging.example.com"]))
        XCTAssertEqual(
            try LinksFile.urls(in: links.linksFile).map(\.absoluteString),
            [
                "sample://", "sample-beta://", "com.example.sample.oauth://", "https://example.com/",
                "https://staging.example.com/",
            ])
    }
}
