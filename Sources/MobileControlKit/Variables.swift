import Foundation

/// `${NAME}` in a step's strings names a variable. A run fills it from its
/// values just before it plays the step, so the journal keeps the name.
public enum PlanVariables {
    public static func names(in step: Step) throws -> Set<String> {
        var names = Set<String>()
        _ = visitStrings(try JSONSerialization.jsonObject(with: JSONEncoder().encode(step))) { text in
            names.formUnion(self.names(in: text))
            return text
        }
        return names
    }

    public static func names(in text: String) -> Set<String> {
        Set(text.matches(of: pattern).map { String($0.1) })
    }

    /// A name that values does not hold stays as it is.
    public static func fill(_ text: String, from values: [String: String]) -> String {
        text.replacing(pattern) { match in values[String(match.1)] ?? String(match.0) }
    }

    /// A name that values does not hold stays as it is. Throws when a filled
    /// field does not decode, such as a url without a scheme.
    public static func fill(_ step: Step, from values: [String: String]) throws -> Step {
        let object = visitStrings(try JSONSerialization.jsonObject(with: JSONEncoder().encode(step))) { text in
            fill(text, from: values)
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
