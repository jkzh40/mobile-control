import Foundation

/// Any key of a JSON object, to read the keys a typed container drops.
struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension Decoder {
    /// Throws when the object holds a key outside allowed, so that a typo
    /// fails instead of falling back to a default.
    public func rejectUnknownKeys(_ allowed: Set<String>, in what: String) throws {
        let unknown = try container(keyedBy: AnyKey.self).allKeys.map(\.stringValue).filter { !allowed.contains($0) }
        guard let first = unknown.sorted().first else { return }
        let known = allowed.isEmpty ? "it takes no fields" : "it takes \(allowed.sorted().joined(separator: ", "))"
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: codingPath, debugDescription: "unknown key \(first) in \(what): \(known)")
        )
    }
}

extension DecodingError {
    /// Where the JSON is wrong and how, such as "steps.0: missing
    /// bundleIdentifier". Foundation's own description names its key types.
    public var explanation: String {
        let context: Context
        let problem: String
        switch self {
        case .keyNotFound(let key, let c):
            context = c
            problem = "missing \(key.stringValue)"
        case .typeMismatch(let type, let c):
            context = c
            problem = "expected \(Self.name(of: type))"
        case .valueNotFound(let type, let c):
            context = c
            problem = "expected \(Self.name(of: type)), found null"
        case .dataCorrupted(let c):
            context = c
            problem = c.debugDescription
        @unknown default: return localizedDescription
        }
        let path = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        return path.isEmpty ? problem : "\(path): \(problem)"
    }

    private static func name(of type: Any.Type) -> String {
        switch type {
        case is String.Type: "a string"
        case is Bool.Type: "a boolean"
        case is Int.Type: "an integer"
        case is Double.Type: "a number"
        case is [Any].Type: "an array"
        case is [String: Any].Type: "an object"
        default: "\(type)"
        }
    }
}
