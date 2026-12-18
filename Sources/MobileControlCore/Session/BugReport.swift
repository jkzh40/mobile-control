import Foundation
import MobileControlKit

/// Which failure a bug report covers: a step that failed, or one during
/// which the app exited.
public enum ReportedFailure: Equatable, Sendable {
    /// The journal's last.
    case last
    /// The first of a run.
    case run(String)
    /// The first of the last run.
    case lastRun
    /// The step at a sequence number.
    case seq(Int)

    /// The failure at most one of run, lastRun and seq names, or the last.
    public init(run: String?, lastRun: Bool, seq: Int?) throws {
        switch (run, lastRun, seq) {
        case (nil, false, nil): self = .last
        case (let run?, false, nil): self = .run(run)
        case (nil, true, nil): self = .lastRun
        case (nil, false, let seq?): self = .seq(seq)
        default: throw MobileControlError.message("give one of a run, the last run and a sequence number")
        }
    }

    /// The failure's position in entries. Throws when entries have none.
    func position(in entries: [JournalEntry]) throws -> Int {
        switch self {
        case .last:
            guard let position = entries.lastIndex(where: \.isFailure) else {
                throw MobileControlError.message("the journal has no failed step or crash")
            }
            return position
        case .run(let run):
            guard entries.contains(where: { $0.run == run }) else {
                throw MobileControlError.message("the journal has no run \(run)")
            }
            guard let position = entries.firstIndex(where: { $0.run == run && $0.isFailure }) else {
                throw MobileControlError.message("the run \(run) has no failed step or crash")
            }
            return position
        case .lastRun:
            guard let run = entries.last(where: { $0.run != nil })?.run else {
                throw MobileControlError.message("the journal has no run")
            }
            return try ReportedFailure.run(run).position(in: entries)
        case .seq(let seq):
            guard entries.indices.contains(seq - 1) else {
                throw MobileControlError.message("the journal has no #\(seq)")
            }
            guard entries[seq - 1].isFailure else {
                throw MobileControlError.message("#\(seq) is not a failed step or a step during which the app exited")
            }
            return seq - 1
        }
    }
}

extension JournalEntry {
    var isFailure: Bool { event == .step && (result?.status == .failed || result?.appExited == true) }
}

/// A failure's evidence in one directory, with report.md to paste into an
/// issue: repro.json, the plan that replays the steps to the failure, a
/// clip of the recording before it, the screen after it, the crash report,
/// and the log errors and notes of the seconds before it.
public enum BugReport {
    public static let defaultSeconds = 10.0
    /// The most distinct log errors report.md lists. log-errors.txt holds
    /// all.
    static let listedLogErrors = 20

    public struct Written: Sendable {
        public var directory: URL
        public var files: [String]
        /// What the report has no file for, and why.
        public var missing: [String]

        public var lines: [String] {
            ["wrote \(directory.path)"] + files.map { "  \($0)" } + missing.map { "no \($0)" }
        }
    }

    /// The part of a recording the report cuts, or why it has none.
    enum Clip: Equatable {
        case cut(recording: URL, from: Double, to: Double)
        case missing(String)
    }

    /// The seconds before the failure at position, up to its entry, of the
    /// recording that ran then. None when the recording runs on, since its
    /// file is written at its stop, or when a step of the recording's held
    /// a secret, which a recording cannot hide.
    static func clip(_ entries: [JournalEntry], failure: Int, seconds: Double) -> Clip {
        guard let moment = JournalExport.recordingMoment(at: failure, in: entries),
            let file = entries[moment.seq - 1].file
        else {
            if let secret = reproSecrets(entries, failure: failure).first {
                return .missing("no recording ran at the failure, and run --video refuses the secret \(secret)")
            }
            return .missing("no recording ran at the failure: replay repro.json with run --video to record it")
        }
        if let secret = entries[(moment.seq - 1)...failure].lazy.compactMap({ $0.secrets?.first }).first {
            return .missing("a recording cannot hide the value of the secret \(secret)")
        }
        guard entries[failure...].contains(where: { $0.event == .recordingStopped && $0.file == file }) else {
            return .missing("the recording \(file) still runs: stop it, then write the report again")
        }
        guard moment.seconds > 0 else { return .missing("the failure came before the recording's first frame") }
        return .cut(recording: URL(fileURLWithPath: file), from: max(0, moment.seconds - seconds), to: moment.seconds)
    }

    /// The names of the secrets that the runs of repro's steps held. Each
    /// CLI call is its own run, so a secret an earlier run typed can still
    /// show at the failure.
    static func reproSecrets(_ entries: [JournalEntry], failure: Int) -> [String] {
        var names: [String] = []
        for entry in entries[JournalExport.reproStart(entries, failure: failure)...failure] {
            for name in entry.secrets ?? [] where !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// The log errors of the steps that ended in the seconds before the
    /// failure, the failure's own included, folded.
    static func logErrors(_ entries: [JournalEntry], failure: Int, seconds: Double) -> [LogLine] {
        let since = entries[failure].time.addingTimeInterval(-seconds)
        return LogLine.folded(
            entries[...failure].filter { $0.event == .step && $0.time >= since }.flatMap {
                $0.logErrors ?? $0.result?.logErrors ?? []
            })
    }

    /// The notes and marks from the seconds before the failure to the next
    /// step, which a narration can speak after the failure.
    static func notes(_ entries: [JournalEntry], failure: Int, seconds: Double) -> [JournalEntry] {
        let since = entries[failure].time.addingTimeInterval(-seconds)
        let until = entries[(failure + 1)...].first { $0.event == .step }?.time ?? .distantFuture
        return entries.filter {
            [.note, .markStarted, .markStopped].contains($0.event) && $0.time >= since && $0.time < until
        }
    }

    /// Writes the report of failure in journal into directory, by default
    /// report-<seq> in the journal's directory, which it replaces. A
    /// directory given must be empty or new. session,
    /// the journal's running session, reads the screen when the failure's
    /// context has no screenshot and the screen still shows the failure.
    public static func write(
        _ journal: SessionJournal, failure: ReportedFailure, seconds: Double = defaultSeconds,
        into given: URL? = nil, session: SessionRecord?
    ) throws -> Written {
        guard seconds > 0 else { throw MobileControlError.message("a report's seconds are above 0") }
        let entries = try journal.entries()
        let position = try failure.position(in: entries)
        let entry = entries[position]
        guard let step = entry.step, let result = entry.result else {
            throw MobileControlError.message("#\(position + 1) has no step")
        }
        let files = FileManager.default
        let directory: URL
        if let given {
            if files.fileExists(atPath: given.path), !(try files.contentsOfDirectory(atPath: given.path)).isEmpty {
                throw MobileControlError.message("\(given.path) is not empty: give an empty or new directory")
            }
            directory = given
        } else {
            directory = journal.file.deletingLastPathComponent().appending(path: "report-\(position + 1)")
            if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written = Written(directory: directory, files: [], missing: [])
        func write(_ data: Data, _ name: String) throws {
            try data.write(to: directory.appending(path: name))
            written.files.append(name)
        }
        func copy(_ path: String, _ name: String) throws {
            try FileManager.default.copyItem(atPath: path, toPath: directory.appending(path: name).path)
            written.files.append(name)
        }
        var markdown = Markdown(entry: entry, step: step, result: result, seq: position + 1)
        markdown.device = entries.first { $0.event == .sessionStarted }?.device

        // The device may be gone by the time a report of an ended session is
        // written, and the report still holds the rest.
        if let app = entry.bundleIdentifier, let device = markdown.device {
            do {
                markdown.appVersion = try InstalledApps.version(app, on: device) ?? "not installed now"
            } catch {
                markdown.appVersion = "not read: \(error.localizedDescription)"
            }
        }

        let export = try JournalExport.repro(entries, failure: position)
        if let plan = export.plan {
            try write(try JSONEncoder.prettyPrinted.encode(plan), "repro.json")
            markdown.repro = plan
        } else {
            written.missing.append("repro.json: no step to replay")
        }
        markdown.skipped = export.skipped
        let secrets = reproSecrets(entries, failure: position)
        markdown.secrets = secrets

        // The context was masked with the secrets of the failed step's run only.
        let unmasked = secrets.first { !(entry.secrets ?? []).contains($0) }
        if let context = result.context, unmasked == nil {
            if let screenshot = context.screenshot {
                let name = "screen." + URL(fileURLWithPath: screenshot).pathExtension
                try copy(screenshot, name)
                markdown.screen = name
            }
            if let tree = context.tree {
                let nearby = context.nearby.map { ["", "nearby:"] + $0 } ?? []
                try write(Data(([tree] + nearby).joined(separator: "\n").utf8), "tree.txt")
                markdown.tree = "tree.txt"
            }
        }
        let running = session.flatMap {
            $0.journal.file.standardizedFileURL.path == journal.file.standardizedFileURL.path ? $0 : nil
        }
        if markdown.screen == nil {
            if let reason = unmasked.map(screenHides)
                ?? screenNowProblem(entries, failure: position, secrets: secrets, sessionRuns: running != nil)
            {
                written.missing.append("screen: \(reason)")
                markdown.noScreen = reason
            } else if let session = running {
                switch Result(catching: { try screenNow(session) }) {
                case .success(let now):
                    try write(now.png, "screen.png")
                    markdown.screen = "screen.png"
                    markdown.screenIsNow = true
                    if markdown.tree == nil {
                        try write(Data(now.tree.utf8), "tree.txt")
                        markdown.tree = "tree.txt"
                    }
                // A runner that ended when idle, or does not answer, leaves the rest of the report to write.
                case .failure(let error as MobileControlError):
                    written.missing.append("screen: \(error.localizedDescription)")
                    markdown.noScreen = error.localizedDescription
                case .failure(let error as RunnerConnection.Refused):
                    written.missing.append("screen: the runner refused a connection: \(error.localizedDescription)")
                    markdown.noScreen = "the runner refused a connection"
                case .failure(let error):
                    throw error
                }
            }
        }

        switch clip(entries, failure: position, seconds: seconds) {
        case .cut(let recording, let from, let to):
            try VideoClip.cut(recording, from: from, to: to, into: directory.appending(path: "clip.mp4"))
            written.files.append("clip.mp4")
            markdown.clip = (recording, from, to)
        case .missing(let reason):
            written.missing.append("clip.mp4: \(reason)")
            markdown.noClip = reason
        }

        if let crash = result.crash {
            let name = URL(fileURLWithPath: crash.file).lastPathComponent
            try copy(crash.file, name)
            markdown.crashFile = name
        }
        markdown.logErrors = logErrors(entries, failure: position, seconds: seconds)
        if !markdown.logErrors.isEmpty {
            try write(Data(markdown.logErrors.map(Markdown.line).joined(separator: "\n").utf8), "log-errors.txt")
        }
        markdown.notes = notes(entries, failure: position, seconds: seconds)
        markdown.seconds = seconds
        markdown.files = written.files
        try write(Data(try markdown.text().utf8), "report.md")
        return written
    }

    private static func screenHides(_ secret: String) -> String {
        "a screenshot cannot hide the value of the secret \(secret), which a run before the failure held"
    }

    /// Why the screen now may not show the failure, or may show a secret.
    /// Nil when the session runs on the journal, no step ran after the
    /// failure, the app was in front at it, and no run of secrets' steps
    /// held a secret.
    static func screenNowProblem(
        _ entries: [JournalEntry], failure: Int, secrets: [String], sessionRuns: Bool
    ) -> String? {
        let entry = entries[failure]
        guard sessionRuns else {
            return "the failure has no context screenshot, and no running session writes this journal"
        }
        if entries[(failure + 1)...].contains(where: { $0.event == .step }) {
            return "the failure has no context screenshot, and steps ran after it"
        }
        if entry.result?.appExited == true || entry.result?.appState?.isForeground != true {
            return "the app was not in front after the failure"
        }
        if let secret = secrets.first {
            return "a screenshot read now cannot hide the value of the secret \(secret)"
        }
        return nil
    }

    private static func screenNow(_ session: SessionRecord) throws -> (png: Data, tree: String) {
        func read(_ command: Command) throws -> Output? {
            guard
                case .result(let result) = try session.client.send(
                    .step(Step(command)), timeout: StepRunner.timeout(for: command))
            else { throw MobileControlError.message("the runner did not answer \(command.action)") }
            guard result.status == .ok else {
                throw MobileControlError.message("cannot read the screen: \(result.error ?? result.action)")
            }
            return result.output
        }
        guard case .artifact(let artifact)? = try read(.screenshot), let png = artifact.data else {
            throw MobileControlError.message("the runner returned no screenshot")
        }
        guard case .tree(let tree)? = try read(.tree(maxDepth: nil)) else {
            throw MobileControlError.message("the runner returned no tree")
        }
        return (png, CompactTree.text(tree, filter: TreeFilter(interactiveOnly: true)))
    }
}

/// report.md: the failure, the steps to reproduce it, the device and the
/// app, and links to the other files, to paste into a GitHub issue.
struct Markdown {
    var entry: JournalEntry
    var step: Step
    var result: StepResult
    var seq: Int
    var device: DiscoveredDevice?
    var appVersion: String?
    var repro: Plan?
    var skipped: [String] = []
    var secrets: [String] = []
    var screen: String?
    var screenIsNow = false
    var noScreen: String?
    var tree: String?
    var clip: (recording: URL, from: Double, to: Double)?
    var noClip: String?
    var crashFile: String?
    var logErrors: [LogLine] = []
    var notes: [JournalEntry] = []
    var seconds = BugReport.defaultSeconds
    var files: [String] = []

    static func line(_ log: LogLine) -> String {
        "\(log.count ?? 1)× \(log.time) \(log.level.lowercased()) \(log.subsystem ?? "-") \(log.message)"
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private var headline: String {
        let what = step.id ?? step.command.action
        if result.appExited == true { return "\(entry.bundleIdentifier ?? "The app") exited during \(what)" }
        let error = (result.error ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return "\(what) failed: " + (error.count > 120 ? error.prefix(119) + "…" : error)
    }

    func text() throws -> String {
        var lines = ["# \(headline)", ""]
        if let device {
            lines.append("- Device: \(device.name), iOS \(device.operatingSystemVersion), \(device.kind.rawValue)")
        }
        if let app = entry.bundleIdentifier { lines.append("- App: \(app)" + (appVersion.map { " \($0)" } ?? "")) }
        lines.append(
            "- Step: #\(seq) in run \(entry.run ?? "-"), at "
                + ISO8601DateFormatter.withFractionalSeconds.string(from: entry.time))
        lines += ["", "## Failure", ""]
        lines.append(
            "`\(try json(step))` " + (result.status == .failed ? "failed" : "ended")
                + String(format: " after %.2f s.", result.seconds))
        if let error = result.error { lines += ["", "```", error, "```"] }
        if let crash = result.crash {
            lines += [
                "",
                "The app crashed: "
                    + [crash.exception, crash.signal, crash.reason].compactMap { $0 }.joined(
                        separator: ", ")
                    + (crashFile.map { ". Report: [\($0)](\($0))" } ?? ""),
            ]
            if !crash.frames.isEmpty { lines += ["", "```"] + crash.frames + ["```"] }
        } else if result.appExited == true {
            lines += ["", "The app exited, and no crash report was found."]
        }
        lines += ["", "## Steps to reproduce", ""]
        if let repro {
            switch repro.initialState {
            case .launch: lines.append("Launch \(repro.bundleIdentifier), then:")
            case .activate: lines.append("Bring \(repro.bundleIdentifier) to the front, then:")
            case .none: lines.append("With \(repro.bundleIdentifier) as the steps before them left it:")
            }
            lines.append("")
            for (index, command) in repro.commands.enumerated() {
                let last = index == repro.commands.count - 1 && command.command == step.command
                lines.append("\(index + 1). `\(try json(command))`" + (last ? " ← fails here" : ""))
            }
            lines += ["", try replay(repro)]
        }
        if !skipped.isEmpty { lines += ["", "Left out of repro.json:", ""] + skipped.map { "- \($0)" } }
        lines += ["", "## Screen", ""]
        if let screen {
            let when = screenIsNow ? "when the report was written; no step ran after the failure" : "after the failure"
            lines += ["![The screen \(when)](\(screen))", "", "The screen \(when)."]
        } else if let noScreen {
            lines.append("No screenshot: \(noScreen).")
        }
        if let tree { lines += ["", "Interactive elements: [\(tree)](\(tree))."] }
        lines += ["", "## Clip", ""]
        if let clip {
            lines.append(
                "[clip.mp4](clip.mp4): "
                    + String(format: "%.1f–%.1f s", clip.from, clip.to)
                    + " of \(clip.recording.path), up to the failure.")
        } else if let noClip {
            lines.append("No clip: \(noClip).")
        }
        if !logErrors.isEmpty {
            let total = logErrors.reduce(0) { $0 + ($1.count ?? 1) }
            lines += [
                "", "## Log errors", "",
                "\(total) lines, \(logErrors.count) distinct, from the steps in the "
                    + String(format: "%g", seconds)
                    + " s up to the failure. All are in [log-errors.txt](log-errors.txt).",
                "", "```",
            ]
            lines += logErrors.prefix(BugReport.listedLogErrors).map(Self.line) + ["```"]
        }
        if !notes.isEmpty {
            lines += ["", "## Notes", ""]
            let time = ISO8601DateFormatter.withFractionalSeconds
            for note in notes {
                let text = note.note ?? "mark \(note.event == .markStarted ? "start" : "stop") \(note.mark ?? "")"
                lines.append(
                    "- \(time.string(from: note.time))" + (note.source == .voice ? " (voice)" : "") + ": \(text)")
            }
        }
        lines += ["", "## Files", ""] + (files + ["report.md"]).map { "- [\($0)](\($0))" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The command that replays repro, with the variables it needs.
    /// --video refuses a secret, so a replay with one is not recorded.
    private func replay(_ repro: Plan) throws -> String {
        let names = try repro.commands.reduce(into: Set<String>()) { $0.formUnion(try PlanVariables.names(in: $1)) }
        let options = names.sorted().map { "--var \($0)=…" + (secrets.contains($0) ? " --secret \($0)" : "") }
        let command = "`" + (["mobile-control run repro.json"] + options).joined(separator: " ") + "`"
        if names.contains(where: secrets.contains) {
            return "Replay them with \(command). `--video` refuses a secret, so the replay cannot be recorded."
        }
        return "Replay them with \(command), and record the replay with `--video`."
    }

    private func json(_ step: Step) throws -> String {
        String(decoding: try Self.encoder.encode(step), as: UTF8.self)
    }
}
