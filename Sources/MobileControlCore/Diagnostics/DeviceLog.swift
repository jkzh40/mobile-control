import Darwin
import Foundation
import MobileControlKit

/// Records a device's log for a whole session with `xctrace record
/// --template Logging`, which needs no root, and on stop writes the logged
/// apps' lines in the format of a simulator's stream.
///
/// xctrace records every process: it cannot attach to one on a device. It
/// starts seconds after the session, keeps the last two minutes, takes up to
/// a minute to save, and its trace can be read only after it is saved, so
/// the log arrives when the session stops, not after each step.
/// A shell watches the session's xcodebuild and stops the recording when it
/// ends, so a session that times out does not leave it running.
enum DeviceLog {
    static let stopTimeout: TimeInterval = 180
    /// The part of the log a recording keeps, up to its end. While XCTest
    /// drives an app, the app's process alone logs thousands of lines a
    /// second, so a whole session's trace runs to gigabytes and takes
    /// minutes to save.
    static let window = "2m"

    static func trace(of session: SessionRecord) -> URL { session.directory.appending(path: "device-log.trace") }

    /// Starts recording. The returned pid leads the recorder's process group;
    /// SIGINT to it saves the trace.
    static func start(_ session: SessionRecord) throws -> Int32 {
        let script = """
            xcrun xctrace record --template Logging --device "$1" --all-processes --window "$4" --output "$2" &
            recorder=$!
            trap 'kill -INT "$recorder"; wait "$recorder"; exit 0' INT TERM
            while kill -0 "$3" 2>/dev/null && kill -0 "$recorder" 2>/dev/null; do sleep 2 & wait $!; done
            kill -INT "$recorder" 2>/dev/null
            wait "$recorder"
            """
        return try ProcessRunner.spawnDetached(
            [
                "/bin/sh", "-c", script, "sh", session.device.identifier, trace(of: session).path, String(session.pid),
                window,
            ],
            currentDirectory: session.directory, log: session.directory.appending(path: "device-log.txt"))
    }

    /// Stops the recording, and writes the lines of each app the session
    /// acted on to its log file. An app the device does not have gets no
    /// file: a step may name an app that is not installed, and one app must
    /// not cost the others their logs.
    static func stop(
        _ session: SessionRecord, recorder: Int32, apps: [String]
    ) throws -> (files: [URL], notInstalled: [String]) {
        kill(recorder, SIGINT)
        let deadline = Date().addingTimeInterval(stopTimeout)
        while ProcessRunner.isRunning(recorder), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if ProcessRunner.isRunning(recorder) {
            kill(-recorder, SIGTERM)
            throw MobileControlError.message("xctrace did not save the device log in \(Int(stopTimeout)) s")
        }
        let trace = trace(of: session)
        guard FileManager.default.fileExists(atPath: trace.path) else {
            throw MobileControlError.message(
                "xctrace saved no device log; see \(session.directory.appending(path: "device-log.txt").path)")
        }
        let started = try startDate(of: trace)
        let rows = try export(trace)
        let executables = try Devicectl.json(
            ["device", "info", "apps", "--device", session.device.identifier, "--include-all-apps"],
            decode: executableNames)
        var written: [URL] = []
        var notInstalled: [String] = []
        for app in apps {
            guard let executable = executables[app] else {
                notInstalled.append(app)
                continue
            }
            let lines = rows.filter { $0.process == executable && !$0.subsystem.hasPrefix("com.apple.") }
                .filter { ["Default", "Error", "Fault"].contains($0.level) }
            let file = AppLog.file(app, session: session)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for line in lines { data += try JSONEncoder().encode(line.event(started: started)) + Data([0x0A]) }
            try data.write(to: file)
            written.append(file)
        }
        return (written, notInstalled)
    }

    /// One row of the trace's os-log table.
    struct Row: Equatable {
        var offset: Double
        var process: String
        var level: String
        var subsystem: String
        var category: String
        var message: String

        /// The row as `log stream --style ndjson` writes an event.
        func event(started: Date) -> [String: String] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
            return [
                "timestamp": formatter.string(from: started.addingTimeInterval(offset)), "messageType": level,
                "subsystem": subsystem, "category": category, "eventMessage": message, "process": process,
            ]
        }
    }

    private static func startDate(of trace: URL) throws -> Date {
        let toc = try ProcessRunner.run(["xcrun", "xctrace", "export", "--input", trace.path, "--toc"], capture: true)
        guard let range = toc.standardOutput.range(of: #"(?<=<start-date>)[^<]+"#, options: .regularExpression),
            let date = ISO8601DateFormatter.withFractionalSeconds.date(from: String(toc.standardOutput[range]))
        else { throw MobileControlError.message("the device log's table of contents has no start date") }
        return date
    }

    private static func export(_ trace: URL) throws -> [Row] {
        let xml = trace.deletingLastPathComponent().appending(path: "device-log.xml")
        defer { try? FileManager.default.removeItem(at: xml) }
        FileManager.default.createFile(atPath: xml.path, contents: nil)
        let handle = try FileHandle(forWritingTo: xml)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "xctrace", "export", "--input", trace.path, "--xpath",
            #"/trace-toc/run[@number="1"]/data/table[@schema="os-log"]"#,
        ]
        process.standardOutput = handle
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        try handle.close()
        guard process.terminationStatus == 0 else {
            throw MobileControlError.message("xctrace export failed (\(process.terminationStatus))")
        }
        guard let parser = XMLParser(contentsOf: xml) else {
            throw MobileControlError.message("cannot read \(xml.path)")
        }
        return try OSLogTable.rows(parsing: parser)
    }

    /// Each installed app's executable by its bundle identifier, from
    /// `devicectl device info apps`. The executable is taken to be named as
    /// its bundle, which the log's process column matches.
    static func executableNames(_ data: Data) throws -> [String: String] {
        struct Apps: Decodable {
            struct Result: Decodable { let apps: [App] }
            struct App: Decodable {
                let bundleIdentifier: String?
                let url: String?
            }
            let result: Result
        }
        var names: [String: String] = [:]
        for app in try JSONDecoder().decode(Apps.self, from: data).result.apps {
            guard let bundleIdentifier = app.bundleIdentifier, let url = app.url.flatMap(URL.init(string:)) else {
                continue
            }
            names[bundleIdentifier] = url.deletingPathExtension().lastPathComponent
        }
        return names
    }
}

/// Reads the os-log table of `xctrace export`. A value appears once with an
/// id and its text in fmt, and later as a ref to that id.
final class OSLogTable: NSObject, XMLParserDelegate {
    private var formats: [String: String] = [:]
    private var rows: [DeviceLog.Row] = []
    private var depth = 0
    private var rowDepth: Int?
    private var cells: [String?] = []
    private var failure: Error?

    static func rows(parsing parser: XMLParser) throws -> [DeviceLog.Row] {
        let table = OSLogTable()
        parser.delegate = table
        guard parser.parse() else {
            throw table.failure ?? parser.parserError ?? MobileControlError.message("cannot parse the device log")
        }
        return table.rows
    }

    func parser(
        _ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        depth += 1
        if let id = attributes["id"], let format = attributes["fmt"] { formats[id] = format }
        if element == "row" {
            rowDepth = depth
            cells = []
        } else if let rowDepth, depth == rowDepth + 1 {
            cells.append(element == "sentinel" ? nil : attributes["ref"].flatMap { formats[$0] } ?? attributes["fmt"])
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if element == "row", depth == rowDepth {
            rowDepth = nil
            // time, thread, process, message-type, format-string, backtrace, subsystem, category, message
            if cells.count >= 9, let time = cells[0], let process = cells[2] {
                rows.append(
                    DeviceLog.Row(
                        offset: Self.seconds(time), process: Self.processName(process), level: cells[3] ?? "Default",
                        subsystem: cells[6] ?? "", category: cells[7] ?? "", message: cells[8] ?? ""))
            }
        }
        depth -= 1
    }

    /// "01:02.345.678" is minutes, seconds, milliseconds and microseconds,
    /// after hours when the trace is longer.
    static func seconds(_ time: String) -> Double {
        let parts = time.split(whereSeparator: { $0 == ":" || $0 == "." }).compactMap { Double($0) }
        guard parts.count >= 4 else { return 0 }
        let clock = parts.dropLast(2).reduce(0) { $0 * 60 + $1 }
        return clock + parts[parts.count - 2] / 1000 + parts[parts.count - 1] / 1_000_000
    }

    /// "FliteDeckPro (2332)" names the process FliteDeckPro.
    static func processName(_ text: String) -> String {
        guard let open = text.range(of: " (", options: .backwards) else { return text }
        return String(text[..<open.lowerBound])
    }
}
