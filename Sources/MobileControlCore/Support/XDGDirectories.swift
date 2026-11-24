import Foundation

/// Where the tool keeps its files, by the XDG Base Directory specification. A
/// relative XDG variable is ignored, as the specification requires.
public enum XDGDirectories {
    public static var configuration: URL { configurationFile(environment: environment, homeDirectory: home) }
    public static var artifacts: URL { artifactsDirectory(environment: environment, homeDirectory: home) }
    public static var sessions: URL {
        stateDirectory(environment: environment, homeDirectory: home).appending(path: "sessions")
    }
    public static var recordings: URL {
        stateDirectory(environment: environment, homeDirectory: home).appending(path: "recordings")
    }

    public static func configurationFile(environment: [String: String], homeDirectory: URL) -> URL {
        base("XDG_CONFIG_HOME", environment, homeDirectory, fallback: ".config")
            .appending(path: "mobile-control").appending(path: "config.json")
    }

    public static func artifactsDirectory(environment: [String: String], homeDirectory: URL) -> URL {
        stateDirectory(environment: environment, homeDirectory: homeDirectory).appending(path: "artifacts")
    }

    static func stateDirectory(environment: [String: String], homeDirectory: URL) -> URL {
        base("XDG_STATE_HOME", environment, homeDirectory, fallback: ".local/state").appending(path: "mobile-control")
    }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private static func base(
        _ variable: String, _ environment: [String: String], _ homeDirectory: URL, fallback: String
    ) -> URL {
        if let configured = environment[variable], configured.hasPrefix("/") {
            return URL(fileURLWithPath: configured).standardizedFileURL
        }
        return homeDirectory.appending(path: fallback)
    }
}
