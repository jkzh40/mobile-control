import Foundation

/// The environment the CLI gives the runner through the .xctestrun file.
public enum RunnerEnvironment {
    /// The TCP port the runner listens on.
    public static let port = "MOBILE_CONTROL_PORT"
    /// The secret each request carries.
    public static let token = "MOBILE_CONTROL_TOKEN"
    /// Seconds without a request after which the runner ends its session.
    public static let idleTimeout = "MOBILE_CONTROL_IDLE_TIMEOUT"
}

/// What the CLI asks the runner. Every request carries the session's token.
public struct Request: Codable, Sendable, Equatable {
    public enum Body: Codable, Sendable, Equatable {
        case ping
        /// redactsText types a type step's text so that XCTest's log does not
        /// record it.
        case step(Step, redactsText: Bool = false)
        /// Streams captures on the connection: FrameEvent lines, each frame's
        /// followed by its JPEG bytes. It runs beside steps, until the request's
        /// count is sent or the connection closes.
        case frames(FrameRequest)
        /// Ends the session: the runner replies, then its test returns.
        case stop
    }

    public var token: String
    public var body: Body

    public init(token: String, _ body: Body) {
        self.token = token
        self.body = body
    }
}

public struct RunnerInfo: Codable, Sendable, Equatable {
    public var deviceName: String
    public var systemVersion: String

    public init(deviceName: String, systemVersion: String) {
        self.deviceName = deviceName
        self.systemVersion = systemVersion
    }
}

public enum Response: Codable, Sendable, Equatable {
    case pong(RunnerInfo)
    case result(StepResult)
    case stopping
    /// The request had the wrong token or could not be read.
    case rejected(String)
}

/// Messages are JSON, one per line. JSONEncoder escapes newlines inside
/// strings and writes base64 data without them.
public enum LineFraming {
    public static func encode(_ message: some Encodable) throws -> Data {
        var data = try JSONEncoder().encode(message)
        data.append(0x0A)
        return data
    }

    /// Removes and returns every complete line in buffer, without its newline.
    public static func takeLines(from buffer: inout Data) -> [Data] {
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines
    }
}
