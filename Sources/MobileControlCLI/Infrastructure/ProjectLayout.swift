import Foundation

struct ProjectLayout: Sendable {
    let root: URL

    var project: URL { root.appending(path: "MobileControl.xcodeproj") }
    var state: URL { root.appending(path: ".mobile-control") }
    var derivedData: URL { state.appending(path: "DerivedData") }
    var buildCache: URL { state.appending(path: "builds.json") }

    static func discover(explicit: String? = nil) throws -> ProjectLayout {
        let fileManager = FileManager.default
        let current = URL(fileURLWithPath: fileManager.currentDirectoryPath)

        if let explicit {
            let candidate = URL(fileURLWithPath: explicit, relativeTo: current)
                .standardizedFileURL
            return try validate(candidate)
        }

        if let environmentRoot = ProcessInfo.processInfo.environment[
            "MOBILE_CONTROL_ROOT"
        ], !environmentRoot.isEmpty {
            return try validate(
                URL(fileURLWithPath: environmentRoot).standardizedFileURL
            )
        }

        var startingPoints = [current]
        if let executable = Bundle.main.executableURL {
            startingPoints.append(executable.deletingLastPathComponent())
        }

        for start in startingPoints {
            var candidate = start.standardizedFileURL
            while candidate.path != "/" {
                if fileManager.fileExists(
                    atPath: candidate.appending(path: "MobileControl.xcodeproj").path
                ) {
                    return ProjectLayout(root: candidate)
                }
                candidate.deleteLastPathComponent()
            }
        }

        throw MobileControlError.message(
            "could not locate MobileControl.xcodeproj; run inside the project " + "or pass --project-root"
        )
    }

    private static func validate(_ root: URL) throws -> ProjectLayout {
        let project = root.appending(path: "MobileControl.xcodeproj")
        guard FileManager.default.fileExists(atPath: project.path) else {
            throw MobileControlError.message(
                "no MobileControl.xcodeproj under \(root.path)"
            )
        }
        return ProjectLayout(root: root)
    }
}
