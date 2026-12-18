import Foundation
import MobileControlKit

/// The stand-in libraries in a checkout's StandIns/, which a simulator app
/// under test loads with DYLD_INSERT_LIBRARIES. See docs/stand-ins.md.
public struct StandInLibraries: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// launch with its stand-ins' libraries after any DYLD_INSERT_LIBRARIES
    /// it gives. A library builds when it is older than a file in its folder.
    /// Throws on a device, which loads only a library its app's team signed.
    func launching(_ launch: Launch, on device: DiscoveredDevice) throws -> Launch {
        guard !launch.standIns.isEmpty else { return launch }
        guard device.kind == .simulator else {
            throw MobileControlError.message(
                "standIns load only into a simulator app: a device loads only a library that the app's team signed "
                    + "into its bundle, and mobile-control does not sign apps again")
        }
        var resolved = launch
        let variable = "DYLD_INSERT_LIBRARIES"
        resolved.environment[variable] =
            ((launch.environment[variable].map { [$0] } ?? [])
            + (try launch.standIns.map(library))).joined(separator: ":")
        resolved.standIns = []
        return resolved
    }

    private func library(_ name: String) throws -> String {
        let folder = root.appending(path: "StandIns/\(name)")
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard !name.contains("/"), files.fileExists(atPath: folder.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            let names = try files.contentsOfDirectory(atPath: root.appending(path: "StandIns").path)
                .filter { $0 != "build" }.sorted()
            throw MobileControlError.message(
                "no stand-in named \(name): the stand-ins are \(names.joined(separator: ", "))")
        }
        let library = root.appending(path: ".build/stand-ins/\(name).dylib")
        let built =
            files.fileExists(atPath: library.path)
            ? try library.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate : nil
        let sources = try files.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        let changed = try sources.compactMap { try $0.resourceValues(forKeys: [.contentModificationDateKey]) }
            .compactMap(\.contentModificationDate).max()
        if let built, let changed, built >= changed { return library.path }
        try ProcessRunner.run([root.appending(path: "StandIns/build").path, name], capture: true)
        return library.path
    }
}
