import Foundation

enum MobileControlError: LocalizedError, CustomStringConvertible {
    case message(String)
    case commandFailed(command: [String], status: Int32, output: String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .message(let message):
            message
        case .commandFailed(let command, let status, let output):
            "command failed (\(status)): \(command.joined(separator: " "))"
                + (output.isEmpty ? "" : "\n\(output)")
        }
    }
}

func writeError(_ message: String) {
    let data = Data((message + "\n").utf8)
    try? FileHandle.standardError.write(contentsOf: data)
}

extension JSONEncoder {
    static var prettyPrinted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
