import Foundation

/// The .xcresult of a session's xcodebuild run.
struct ResultBundle {
    let path: URL
    let root: URL

    /// Copies the bundle's screen recordings into directory as recording.mp4,
    /// recording-2.mp4 and so on, in the order the bundle lists them.
    func copyVideos(into directory: URL) throws -> [URL] {
        let exported = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: exported) }
        try ProcessRunner.run(
            [
                "xcrun", "xcresulttool", "export", "attachments", "--path", path.path, "--output-path", exported.path,
            ], currentDirectory: root, capture: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let videos = try FileManager.default.contentsOfDirectory(at: exported, includingPropertiesForKeys: nil)
            .filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try videos.enumerated().map { index, video in
            let name = index == 0 ? "recording" : "recording-\(index + 1)"
            let destination = directory.appending(path: "\(name).\(video.pathExtension.lowercased())")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: video, to: destination)
            return destination
        }
    }
}
