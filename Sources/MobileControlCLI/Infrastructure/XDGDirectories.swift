import Foundation

enum XDGDirectories {
    static var configuration: URL {
        configurationFile(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    static var artifacts: URL {
        artifactsDirectory(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    static func configurationFile(
        environment: [String: String],
        homeDirectory: URL
    ) -> URL {
        baseDirectory(
            environmentVariable: "XDG_CONFIG_HOME",
            environment: environment,
            homeDirectory: homeDirectory,
            fallbackComponent: ".config"
        )
        .appending(path: "mobile-control")
        .appending(path: "config.json")
    }

    static func artifactsDirectory(
        environment: [String: String],
        homeDirectory: URL
    ) -> URL {
        baseDirectory(
            environmentVariable: "XDG_STATE_HOME",
            environment: environment,
            homeDirectory: homeDirectory,
            fallbackComponent: ".local/state"
        )
        .appending(path: "mobile-control")
        .appending(path: "artifacts")
    }

    private static func baseDirectory(
        environmentVariable: String,
        environment: [String: String],
        homeDirectory: URL,
        fallbackComponent: String
    ) -> URL {
        if let configured = environment[environmentVariable],
            !configured.isEmpty,
            configured.hasPrefix("/")
        {
            return URL(fileURLWithPath: configured).standardizedFileURL
        }
        return homeDirectory.appending(path: fallbackComponent)
    }
}
