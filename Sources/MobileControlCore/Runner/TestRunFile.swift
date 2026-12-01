import Foundation
import MobileControlKit

/// A copy of the build's .xctestrun file that runs one session with the
/// runner's environment.
enum TestRunFile {
    static let runnerTarget = "MobileControlRunner"
    static let testIdentifier = "MobileControlRunner/RunnerTests/testServe"
    /// Starts the name of each session's copy, which a build is not.
    static let sessionPrefix = "Session-"

    static func write(
        from source: URL, to destination: URL, environment: [String: String]
    ) throws {
        let propertyList = try PropertyListSerialization.propertyList(from: Data(contentsOf: source), format: nil)
        let (patched, count) = patch(propertyList, environment: environment)
        guard count > 0 else { throw MobileControlError.message("\(source.lastPathComponent) has no \(runnerTarget)") }
        try PropertyListSerialization.data(fromPropertyList: patched, format: .binary, options: 0).write(
            to: destination)
    }

    /// The test target's dictionaries, wherever the file's format version puts them.
    static func patch(_ value: Any, environment: [String: String]) -> (Any, Int) {
        if var dictionary = value as? [String: Any] {
            var count = 0
            if dictionary["BlueprintName"] as? String == runnerTarget {
                var variables = dictionary["EnvironmentVariables"] as? [String: String] ?? [:]
                variables.merge(environment) { $1 }
                dictionary["EnvironmentVariables"] = variables
                count += 1
            }
            for (key, child) in dictionary {
                let (newValue, childCount) = patch(child, environment: environment)
                dictionary[key] = newValue
                count += childCount
            }
            return (dictionary, count)
        }
        if let array = value as? [Any] {
            var count = 0
            let patched = array.map { child -> Any in
                let (newValue, childCount) = patch(child, environment: environment)
                count += childCount
                return newValue
            }
            return (patched, count)
        }
        return (value, 0)
    }
}
