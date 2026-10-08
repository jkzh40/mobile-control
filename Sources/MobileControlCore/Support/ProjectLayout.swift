import Foundation

/// The checkout the CLI builds its runner from: the directory that holds
/// MobileControl.xcodeproj, and the build state under it.
public struct ProjectLayout: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    var project: URL { root.appending(path: "MobileControl.xcodeproj") }
    var derivedData: URL { root.appending(path: ".mobile-control/DerivedData") }
    var buildCache: URL { root.appending(path: ".mobile-control/builds.json") }

    /// explicit, then MOBILE_CONTROL_ROOT, then the directories above the
    /// working directory and above the executable, symlinks resolved. An
    /// installed CLI is a symlink to the checkout's build.
    public static func discover(explicit: String? = nil) throws -> ProjectLayout {
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        if let explicit {
            return try validated(URL(fileURLWithPath: explicit, relativeTo: current).standardizedFileURL)
        }
        if let root = ProcessInfo.processInfo.environment["MOBILE_CONTROL_ROOT"], !root.isEmpty {
            return try validated(URL(fileURLWithPath: root).standardizedFileURL)
        }
        var starts = [current]
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            starts.append(executable.deletingLastPathComponent())
        }
        for start in starts {
            var candidate = start.standardizedFileURL
            while candidate.path != "/" {
                if ProjectLayout(root: candidate).exists { return ProjectLayout(root: candidate) }
                candidate.deleteLastPathComponent()
            }
        }
        throw MobileControlError.message(
            "cannot find MobileControl.xcodeproj above \(current.path) or the executable; pass --project-root")
    }

    private var exists: Bool { FileManager.default.fileExists(atPath: project.path) }

    private static func validated(_ root: URL) throws -> ProjectLayout {
        let layout = ProjectLayout(root: root)
        guard layout.exists else { throw MobileControlError.message("no MobileControl.xcodeproj under \(root.path)") }
        return layout
    }
}
