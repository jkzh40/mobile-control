import CryptoKit
import Foundation

/// Builds and signs the XCUITest runner, and reuses a build while the runner's
/// inputs keep the fingerprint it was built from.
///
/// One build serves every simulator: it targets the generic simulator
/// platform. A device build targets the device, so Xcode registers it with
/// the team and provisions it. Later devices reuse the build once they have
/// been built for, since their build products share one directory.
public struct RunnerBuild: Sendable {
    static let scheme = "MobileControl"

    public let layout: ProjectLayout
    public let device: DiscoveredDevice
    public let team: String?

    public init(layout: ProjectLayout, device: DiscoveredDevice, team: String?) {
        self.layout = layout
        self.device = device
        self.team = team
    }

    /// The .xctestrun file of a build that matches the runner's inputs,
    /// building one when there is none or rebuild is set.
    public func testRun(rebuild: Bool) throws -> URL {
        let fingerprint = try RunnerFingerprint.compute(root: layout.root, xcode: Self.xcodeIdentity(), team: team)
        if !rebuild, let cached = loadCache()[platform], cached.serves(device, fingerprint: fingerprint),
            FileManager.default.fileExists(atPath: cached.testRun)
        {
            return URL(fileURLWithPath: cached.testRun)
        }
        return try build(fingerprint: fingerprint)
    }

    @discardableResult
    public func build() throws -> URL {
        try build(fingerprint: RunnerFingerprint.compute(root: layout.root, xcode: Self.xcodeIdentity(), team: team))
    }

    private func build(fingerprint: String) throws -> URL {
        try FileManager.default.createDirectory(at: layout.derivedData, withIntermediateDirectories: true)
        let destination = device.kind == .simulator ? "generic/platform=iOS Simulator" : "id=\(device.identifier)"
        var command = [
            "xcodebuild", "-project", layout.project.path, "-scheme", Self.scheme,
            "-destination", destination, "-destination-timeout", "30",
            "-derivedDataPath", layout.derivedData.path, "-quiet",
            "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
        ]
        if let team, !team.isEmpty { command.append("DEVELOPMENT_TEAM=\(team)") }
        command.append("build-for-testing")
        note("building the runner for \(device.kind == .simulator ? "simulators" : device.name)")
        try ProcessRunner.run(command, currentDirectory: layout.root)

        let testRun = try newestTestRun()
        var cache = loadCache()
        var entry = cache[platform]
        if entry?.fingerprint != fingerprint || entry?.testRun != testRun.path {
            entry = CachedBuild(fingerprint: fingerprint, testRun: testRun.path, devices: [])
        }
        if device.kind == .physical, entry?.devices.contains(device.identifier) == false {
            entry?.devices.append(device.identifier)
        }
        cache[platform] = entry
        try FileManager.default.createDirectory(
            at: layout.buildCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prettyPrinted.encode(cache).write(to: layout.buildCache, options: .atomic)
        return testRun
    }

    /// The SDK name in the build's products and .xctestrun file names.
    private var platform: String { device.kind == .simulator ? "iphonesimulator" : "iphoneos" }

    private func newestTestRun() throws -> URL {
        let products = layout.derivedData.appending(path: "Build/Products")
        let runs = try FileManager.default.contentsOfDirectory(
            at: products, includingPropertiesForKeys: [.contentModificationDateKey]
        ).filter {
            $0.pathExtension == "xctestrun" && $0.lastPathComponent.hasPrefix("\(Self.scheme)_\(platform)")
        }
        let modified = { (url: URL) in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        guard let newest = runs.max(by: { modified($0) < modified($1) }) else {
            throw MobileControlError.message("xcodebuild succeeded but wrote no \(platform) .xctestrun file")
        }
        return newest
    }

    /// An unreadable cache only costs a build, so it counts as empty.
    private func loadCache() -> [String: CachedBuild] {
        guard let data = FileManager.default.contents(atPath: layout.buildCache.path) else { return [:] }
        return (try? JSONDecoder().decode([String: CachedBuild].self, from: data)) ?? [:]
    }

    /// The selected Xcode's path and build version. A different Xcode builds
    /// a different runner.
    static func xcodeIdentity() throws -> String {
        let developer =
            try ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? ProcessRunner.run(["xcode-select", "-p"], capture: true).standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let versionPlist = URL(fileURLWithPath: developer).deletingLastPathComponent().appending(path: "version.plist")
        let version = (NSDictionary(contentsOf: versionPlist)?["ProductBuildVersion"] as? String) ?? "unknown"
        return "\(developer) \(version)"
    }
}

/// A build of one platform: the inputs it came from, its .xctestrun file, and
/// the devices it has been signed for.
struct CachedBuild: Codable, Equatable {
    var fingerprint: String
    var testRun: String
    var devices: [String]

    func serves(_ device: DiscoveredDevice, fingerprint: String) -> Bool {
        self.fingerprint == fingerprint && (device.kind == .simulator || devices.contains(device.identifier))
    }
}

/// A hash of what the runner is built from: its sources, the shared Kit, the
/// project, the Xcode that builds it and the signing team.
enum RunnerFingerprint {
    static let inputs = [
        "iOS", "Sources/MobileControlKit", "Package.swift", "Package.resolved", "project.yml",
        "MobileControl.xcodeproj/project.pbxproj", "MobileControl.xcodeproj/xcshareddata",
    ]

    static func compute(root: URL, xcode: String, team: String?) throws -> String {
        var hash = SHA256()
        hash.update(data: Data("\(xcode)\n\(team ?? "")\n".utf8))
        for path in try files(under: root) {
            hash.update(data: Data("\(path)\n".utf8))
            hash.update(data: try Data(contentsOf: root.appending(path: path)))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The input files, relative to root, in a stable order.
    private static func files(under root: URL) throws -> [String] {
        let manager = FileManager.default
        var found: [String] = []
        for input in inputs {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: root.appending(path: input).path, isDirectory: &isDirectory) else {
                continue
            }
            guard isDirectory.boolValue else {
                found.append(input)
                continue
            }
            let enumerator = manager.enumerator(atPath: root.appending(path: input).path)
            while let relative = enumerator?.nextObject() as? String {
                let path = "\(input)/\(relative)"
                var childIsDirectory: ObjCBool = false
                manager.fileExists(atPath: root.appending(path: path).path, isDirectory: &childIsDirectory)
                if !childIsDirectory.boolValue, !relative.hasSuffix(".DS_Store") { found.append(path) }
            }
        }
        return found.sorted()
    }
}
