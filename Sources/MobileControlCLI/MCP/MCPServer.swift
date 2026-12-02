import Foundation
import MobileControlCore
import MobileControlKit

/// A Model Context Protocol server over standard input and output: JSON-RPC
/// 2.0, one message per line. It answers requests one at a time, in order.
struct MCPServer {
    static let protocolVersion = "2025-06-18"

    let tools: MCPTools

    func serve() {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
                send(error: -32700, "cannot parse the message", id: .null)
                continue
            }
            handle(message)
        }
        tools.shutdown()
    }

    private func handle(_ message: JSONValue) {
        // A message without an id is a notification: it gets no answer.
        guard let id = message["id"], let method = message["method"]?.string else { return }
        let params = message["params"] ?? .object([:])
        switch method {
        case "initialize":
            let version = params["protocolVersion"]?.string ?? Self.protocolVersion
            send(
                result: .object([
                    "protocolVersion": .string(version),
                    "capabilities": .object(["tools": .object([:])]),
                    "instructions": .string(MCPToolCatalog.instructions),
                    "serverInfo": .object([
                        "name": .string("mobile-control"), "version": .string(MobileControl.configuration.version),
                    ]),
                ]), id: id)
        case "ping":
            send(result: .object([:]), id: id)
        case "tools/list":
            send(result: .object(["tools": .array(MCPToolCatalog.definitions)]), id: id)
        case "tools/call":
            guard let name = params["name"]?.string else {
                return send(error: -32602, "tools/call needs a name", id: id)
            }
            send(result: tools.call(name, arguments: params["arguments"] ?? .object([:])).json, id: id)
        default:
            send(error: -32601, "no method \(method)", id: id)
        }
    }

    private func send(result: JSONValue, id: JSONValue) {
        write(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
    }

    private func send(error code: Int, _ message: String, id: JSONValue) {
        write(
            .object([
                "jsonrpc": .string("2.0"), "id": id,
                "error": .object(["code": .number(Double(code)), "message": .string(message)]),
            ]))
    }

    private func write(_ message: JSONValue) {
        guard var data = try? JSONEncoder().encode(message) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

/// A tool call's answer: text and images, flagged when the call failed.
struct ToolResult {
    var content: [JSONValue]
    var isError: Bool

    static func text(_ text: String, isError: Bool = false) -> ToolResult {
        ToolResult(content: [.object(["type": .string("text"), "text": .string(text)])], isError: isError)
    }

    /// Compact JSON: a model reads it, and indentation costs tokens.
    static func json(_ value: some Encodable, isError: Bool = false) throws -> ToolResult {
        text(String(decoding: try JSONEncoder.compact.encode(value), as: UTF8.self), isError: isError)
    }

    mutating func addImage(_ data: Data, mimeType: String) {
        content.append(
            .object([
                "type": .string("image"), "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType),
            ]))
    }

    var json: JSONValue { .object(["content": .array(content), "isError": .bool(isError)]) }
}
