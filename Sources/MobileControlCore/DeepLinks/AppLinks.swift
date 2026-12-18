import Foundation

/// The deep links a built app declares: the URL schemes of its Info.plist's
/// CFBundleURLTypes, and the domains of the applinks entries of its
/// signature's associated domains.
public struct AppLinks: Encodable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var schemes: [String]
    /// Without the applinks: service and a ?mode= suffix. A domain may
    /// start with a *. wildcard.
    public var domains: [String]

    static let associatedDomains = "com.apple.developer.associated-domains"

    public init(bundleIdentifier: String, schemes: [String], domains: [String]) {
        self.bundleIdentifier = bundleIdentifier
        self.schemes = schemes
        self.domains = domains
    }

    /// Reads app, an iOS .app directory. An unsigned app has no domains.
    /// It throws when app's bundle identifier is not expected, when given.
    public static func read(_ app: URL, expecting expected: String? = nil) throws -> AppLinks {
        let infoFile = app.appending(path: "Info.plist")
        guard
            let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoFile), format: nil)
                as? [String: Any], let bundleIdentifier = info["CFBundleIdentifier"] as? String
        else {
            throw MobileControlError.message("\(infoFile.path) has no CFBundleIdentifier")
        }
        if let expected, expected != bundleIdentifier {
            throw MobileControlError.message("\(app.path) is \(bundleIdentifier), not \(expected)")
        }
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let entitlements = try entitlements(of: app)
        let domains = (entitlements[associatedDomains] as? [String] ?? []).compactMap { entry -> String? in
            guard entry.hasPrefix("applinks:") else { return nil }
            let domain = entry.dropFirst("applinks:".count)
            return String(domain.split(separator: "?", maxSplits: 1).first ?? domain)
        }
        return AppLinks(bundleIdentifier: bundleIdentifier, schemes: schemes, domains: domains)
    }

    private static func entitlements(of app: URL) throws -> [String: Any] {
        let result = try ProcessRunner.run(
            ["codesign", "--display", "--entitlements", "-", "--xml", app.path], capture: true, check: false)
        if result.status != 0 {
            if result.standardError.contains("not signed at all") { return [:] }
            throw MobileControlError.commandFailed(
                command: ["codesign", "--display", "--entitlements", "-", "--xml", app.path], status: result.status,
                output: result.standardError)
        }
        // An app signed without entitlements prints nothing.
        guard !result.standardOutput.isEmpty else { return [:] }
        guard
            let entitlements = try PropertyListSerialization.propertyList(
                from: Data(result.standardOutput.utf8), format: nil) as? [String: Any]
        else {
            throw MobileControlError.message("the entitlements of \(app.path) are not a dictionary")
        }
        return entitlements
    }

    /// A starting links file: a URL per scheme and per domain, to which
    /// the paths the app handles are added. A wildcard domain names no
    /// host, so its line is a comment.
    public var linksFile: String {
        var lines = ["# The deep links \(bundleIdentifier) declares. Add the paths its code handles."]
        lines += schemes.map { "\($0)://" }
        lines += domains.map {
            $0.hasPrefix("*.") ? "# https://\($0)/ needs a host for its wildcard" : "https://\($0)/"
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// The URLs of a links file: one per line, and # starts a comment line.
public enum LinksFile {
    public static func urls(in text: String) throws -> [URL] {
        var urls: [URL] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let url = URL(string: trimmed), url.scheme?.isEmpty == false else {
                throw MobileControlError.message("line \(index + 1), \(trimmed), is not a URL with a scheme")
            }
            urls.append(url)
        }
        guard !urls.isEmpty else { throw MobileControlError.message("the links file holds no URL") }
        return urls
    }
}
