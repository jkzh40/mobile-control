import Foundation

/// Builds and signs the XCUITest runner for a destination, and remembers the
/// .xctestrun file each build produced.
public struct RunnerBuild: Sendable {
    static let scheme = "MobileControl"

    public let layout: ProjectLayout
    public let device: String
    public let team: String?

    public init(layout: ProjectLayout, device: String, team: String?) {
        self.layout = layout
        self.device = device
        self.team = team
    }

    /// Builds, or with reuse, returns the device's last build when it has one.
    public func testRun(reuse: Bool) throws -> URL {
        if reuse, let cached = try cached() { return cached }
        return try build()
    }

    @discardableResult
    public func build() throws -> URL {
        try FileManager.default.createDirectory(at: layout.derivedData, withIntermediateDirectories: true)
        var command = [
            "xcodebuild", "-project", layout.project.path, "-scheme", Self.scheme,
            "-destination", "id=\(device)", "-destination-timeout", "30",
            "-derivedDataPath", layout.derivedData.path, "-quiet",
            "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
        ]
        if let team, !team.isEmpty { command.append("DEVELOPMENT_TEAM=\(team)") }
        command.append("build-for-testing")
        note("building the runner for \(device)")
        try ProcessRunner.run(command, currentDirectory: layout.root)

        let testRun = try newestTestRun()
        var cache = (try? loadCache()) ?? [:]
        cache[device] = testRun.path
        try JSONEncoder.prettyPrinted.encode(cache).write(to: layout.buildCache)
        return testRun
    }

    private func cached() throws -> URL? {
        guard let path = try loadCache()[device], FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func newestTestRun() throws -> URL {
        let products = layout.derivedData.appending(path: "Build/Products")
        let runs = try FileManager.default.contentsOfDirectory(
            at: products, includingPropertiesForKeys: [.contentModificationDateKey]
        ).filter { $0.pathExtension == "xctestrun" && !$0.lastPathComponent.hasPrefix(TestRunFile.sessionPrefix) }
        let modified = { (url: URL) in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        guard let newest = runs.max(by: { modified($0) < modified($1) }) else {
            throw MobileControlError.message("xcodebuild succeeded but wrote no .xctestrun file")
        }
        return newest
    }

    private func loadCache() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: layout.buildCache.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: layout.buildCache))
    }
}
