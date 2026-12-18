import Foundation
import MobileControlKit

/// The screen after one step of a run with screenshot-each: what diff
/// compares. It is written as `NN-<id>-after.json` beside its screenshot.
public struct StepCapture: Codable, Sendable {
    static let suffix = "-after"

    /// The step's id.
    public var id: String
    /// The screenshot's file name, in the capture's directory.
    public var screenshot: String
    /// Screenshot pixels per point, which places the tree's frames on it.
    public var scale: Double
    /// Nil when the tree could not be read, as when the app was not running.
    public var tree: ElementNode?

    /// The captures in a run's directory, in step order.
    static func read(in directory: URL) throws -> [(name: String, capture: StepCapture)] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw MobileControlError.message("cannot read the run \(directory.path): \(error.localizedDescription)")
        }
        return try names.filter { $0.hasSuffix(suffix + ".json") }.sorted().map { file in
            let url = directory.appending(path: file)
            do {
                return (
                    String(file.dropLast(suffix.count + ".json".count)),
                    try JSONDecoder().decode(StepCapture.self, from: Data(contentsOf: url))
                )
            } catch {
                throw MobileControlError.message("cannot read \(url.path): \(error.localizedDescription)")
            }
        }
    }
}
