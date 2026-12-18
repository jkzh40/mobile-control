import Darwin
import Foundation

/// How a detached worker process reports that it started: a line of its log
/// with a prefix and a time.
enum WorkerStart {
    /// Waits for the line in log that starts with prefix and returns its
    /// time. Sends the worker SIGINT and throws, with the log, when it ends
    /// or timeout passes first.
    static func wait(
        for prefix: String, in log: URL, of pid: pid_t, timeout: TimeInterval, what: String
    ) throws -> Date {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if let line = text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }),
                let time = ISO8601DateFormatter.withFractionalSeconds.date(from: String(line.dropFirst(prefix.count)))
            {
                return time
            }
            guard ProcessRunner.isRunning(pid), Date() < deadline else {
                kill(pid, SIGINT)
                throw MobileControlError.message("\(what) did not start:\n\(text)")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// The line that wait finds.
    static func line(_ prefix: String, at time: Date) -> String {
        prefix + ISO8601DateFormatter.withFractionalSeconds.string(from: time)
    }
}
