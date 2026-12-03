import Foundation
import MobileControlKit

/// A request from outside the process to stop the run that plays: the
/// signal that asked. A run reads it at each step boundary, then plays its
/// finally steps and throws RunStopped.
public enum StopRequest {
    public static let signal = Locked<Int32?>(nil)

    static func name(of signal: Int32) -> String {
        switch signal {
        case SIGINT: "SIGINT"
        case SIGTERM: "SIGTERM"
        default: "signal \(signal)"
        }
    }
}

public struct RunStopped: LocalizedError {
    public let signal: Int32
    /// The id of the first step that did not play.
    public let before: String

    public var errorDescription: String? {
        "\(StopRequest.name(of: signal)) stopped the run before step \(before), then its finally steps played"
    }
}
