import Foundation

public enum MobileControlError: LocalizedError, CustomStringConvertible {
    case message(String)
    case commandFailed(command: [String], status: Int32, output: String)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .message(let message):
            message
        case .commandFailed(let command, let status, let output):
            "command failed (\(status)): \(command.joined(separator: " "))" + (output.isEmpty ? "" : "\n\(output)")
        }
    }
}

/// Progress for the person or agent running the tool. It goes to standard
/// error, so standard output carries only results: JSON, or MCP messages.
public func note(_ message: String) {
    FileHandle.standardError.write(Data(("mobile-control: " + message + "\n").utf8))
}

extension JSONEncoder {
    public static var prettyPrinted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// One line, no spaces: what a program or a model reads.
    public static var compact: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
