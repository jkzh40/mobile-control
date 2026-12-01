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
