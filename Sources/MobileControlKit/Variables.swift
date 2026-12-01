import Foundation

/// `${NAME}` in a step's strings names a variable. A run fills it from its
/// values just before it plays the step, so the journal keeps the name.
public enum PlanVariables {
    /// The names in step's strings.
    public static func names(in step: Step) throws -> Set<String> {
        var names = Set<String>()
        _ = visitStrings(try JSONSerialization.jsonObject(with: JSONEncoder().encode(step))) { text in
            for match in text.matches(of: pattern) { names.insert(String(match.1)) }
            return text
        }
        return names
    }

    /// Step with each variable in values replaced by its value. A name
    /// values does not hold stays as it is. Throws when a filled field does
    /// not decode, such as a url without a scheme.
    public static func fill(_ step: Step, from values: [String: String]) throws -> Step {
        let object = visitStrings(try JSONSerialization.jsonObject(with: JSONEncoder().encode(step))) { text in
            text.replacing(pattern) { match in values[String(match.1)] ?? String(match.0) }
        }
        var filled = try JSONDecoder().decode(Step.self, from: JSONSerialization.data(withJSONObject: object))
        filled.isPrologue = step.isPrologue
        return filled
    }

    /// URL percent-encodes the braces of a variable in an openURL step's url.
    nonisolated(unsafe) private static let pattern = #/\$(?:\{|%7B)([A-Za-z_][A-Za-z0-9_]*)(?:\}|%7D)/#

    private static func visitStrings(_ value: Any, _ transform: (String) -> String) -> Any {
        switch value {
        case let text as String: transform(text)
        case let array as [Any]: array.map { visitStrings($0, transform) }
        case let object as [String: Any]: object.mapValues { visitStrings($0, transform) }
        default: value
        }
    }
}
