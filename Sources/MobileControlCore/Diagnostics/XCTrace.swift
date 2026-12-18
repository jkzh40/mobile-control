import Foundation

/// What device log and plan traces read from a saved `xctrace` trace.
enum XCTrace {
    /// When the trace's recording started, on the Mac's clock: the zero of
    /// its timeline.
    static func startDate(of trace: URL) throws -> Date {
        let toc = try ProcessRunner.run(["xcrun", "xctrace", "export", "--input", trace.path, "--toc"], capture: true)
        guard let range = toc.standardOutput.range(of: #"(?<=<start-date>)[^<]+"#, options: .regularExpression),
            let date = ISO8601DateFormatter.withFractionalSeconds.date(from: String(toc.standardOutput[range]))
        else { throw MobileControlError.message("the table of contents of \(trace.path) has no start date") }
        return date
    }
}
