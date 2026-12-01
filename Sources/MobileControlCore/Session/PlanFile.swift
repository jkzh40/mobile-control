import Foundation
import MobileControlKit

extension Plan {
    /// Decodes a plan and resolves its references against directory: the
    /// plan file's, or the current one for standard input. source names the
    /// plan in the error.
    public static func decode(_ data: Data, source: String, referencesIn directory: URL) throws -> Plan {
        do {
            return try JSONDecoder().decode(Plan.self, from: data).resolvingReferences(relativeTo: directory)
        } catch {
            throw MobileControlError.message("cannot read the plan from \(source): \(error)")
        }
    }

    /// The plan in file, its references resolved against the file's directory.
    public static func read(_ file: URL) throws -> Plan {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw MobileControlError.message("cannot read the plan from \(file.path): \(error.localizedDescription)")
        }
        return try decode(data, source: file.path, referencesIn: file.deletingLastPathComponent())
    }
}
