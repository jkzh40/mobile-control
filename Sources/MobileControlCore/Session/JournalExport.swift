import Foundation
import MobileControlKit

/// Which entries of a journal an export covers.
public enum JournalRange: Equatable, Sendable {
    case all
    case run(String)
    /// The steps of the run of the last step.
    case lastRun
    /// The entries inside the last mark of a name.
    case mark(String)
    /// The entries at these positions.
    case positions(ClosedRange<Int>)

    /// The range at most one of run, lastRun and mark names, or all.
    public init(run: String?, lastRun: Bool, mark: String?) throws {
        switch (run, lastRun, mark) {
        case (nil, false, nil): self = .all
        case (let run?, false, nil): self = .run(run)
        case (nil, true, nil): self = .lastRun
        case (nil, false, let mark?): self = .mark(mark)
        default: throw MobileControlError.message("give one of a run, the last run and a mark")
        }
    }

    /// The positions of entries in the range. Throws when the run or the
    /// mark is not in entries.
    func positions(in entries: [JournalEntry]) throws -> [Int] {
        switch self {
        case .all:
            return Array(entries.indices)
        case .run(let run):
            let positions = entries.indices.filter { entries[$0].run == run }
            if positions.isEmpty { throw MobileControlError.message("the journal has no run \(run)") }
            return positions
        case .lastRun:
            guard let run = entries.last(where: { $0.run != nil })?.run else {
                throw MobileControlError.message("the journal has no run")
            }
            return try JournalRange.run(run).positions(in: entries)
        case .mark(let name):
            guard let mark = JournalMark.marks(entries).last(where: { $0.name == name }) else {
                throw MobileControlError.message("the journal has no mark \(name)")
            }
            return Array(mark.start..<((mark.stop ?? entries.count + 1) - 1))
        case .positions(let positions):
            return positions.filter(entries.indices.contains)
        }
    }
}

/// A journal as a plan to replay, and as a summary to read.
public enum JournalExport {
    public static let defaultLastSteps = 30

    public struct Export: Sendable {
        public var plan: Plan?
        /// The steps that cannot replay, and the kept steps a person should
        /// check, each with its reason.
        public var skipped: [String]
        /// Read-only steps and prologue steps that repeat the app's state.
        public var readsLeftOut = 0
        public var prologueLeftOut = 0
    }

    /// The steps of range whose action ran, as a plan on the first app a
    /// step acted on.
    ///
    /// - A launch or an activate of that app as the first step becomes the
    ///   plan's initialState, so that the replay starts the app as the
    ///   session did. Otherwise the plan leaves the app as it is.
    /// - A waitStable goes before a step that acts at once, such as a tap or
    ///   a drag, when the step before it changed the screen and the tree
    ///   then settled. A session's pauses between calls let the screen
    ///   settle, and a replay has none.
    /// - A ref becomes the selector the runner found its element by. A tap
    ///   on an element with neither an identifier nor a label becomes a tap
    ///   at its centre.
    /// - A prologue step stays when it changes what the replay has: an
    ///   activate of an app that is not in front, a target of another app,
    ///   idle waits set the other way, and every launch.
    /// - Read-only steps stay only with keepsReads.
    /// - A step keeps optional and retry, and an optional step that was
    ///   skipped stays, since the replay may meet what it handles.
    /// - skipped lists the steps that failed before they acted, that cannot
    ///   replay, or whose selector needs an index, which elements added
    ///   before it shift.
    /// - The step at the position kept stays even when it failed before it
    ///   acted or only reads.
    /// - With acrossDevices, entries are one run with devices from every
    ///   device's journal. Steps keep their devices, and the plan gets the
    ///   run's devices. Each device's app state is its own, and the plan
    ///   leaves the app on each device as it is. Without it, entries come
    ///   from one device, and the plan has no devices.
    public static func plan(
        _ entries: [JournalEntry], range: JournalRange = .all, keepsReads: Bool = false, keeping kept: Int? = nil,
        acrossDevices: Bool = false
    ) throws -> Export {
        /// What the replay has on one device.
        struct DeviceState {
            var named: String?
            var inFront: String?
            var idleWaits = true
            var settledChange = false
        }
        var export = Export(skipped: [])
        var commands: [Step] = []
        var bundleIdentifier: String?
        var devices: [String: String] = [:]
        var states: [String: DeviceState] = [:]
        for position in try range.positions(in: entries) {
            let entry = entries[position]
            guard entry.event == .step, var step = entry.step, let result = entry.result else { continue }
            bundleIdentifier = bundleIdentifier ?? entry.bundleIdentifier
            if acrossDevices {
                for (name, device) in entry.planDevices ?? [:] { devices[name] = device.device }
            }
            step.device = acrossDevices ? entry.planDevice : nil
            var state = states[step.device ?? "", default: DeviceState()]
            state.named = state.named ?? bundleIdentifier
            defer {
                switch step.command {
                case .launch, .activate:
                    state.named = step.command.bundleIdentifier
                    state.inFront = step.command.bundleIdentifier
                case .target(let app): state.named = app
                case .idleWaits(let enabled): state.idleWaits = enabled
                default: break
                }
                if result.appState != .runningForeground || result.appExited == true { state.inFront = nil }
                states[step.device ?? ""] = state
            }
            guard result.status != .failed || result.performed == true || position == kept else {
                export.skipped.append("\(result.id): \(step.command.action) failed before it acted")
                continue
            }
            if entry.prologue == true,
                repeats(step.command, named: state.named, inFront: state.inFront, idleWaits: state.idleWaits)
            {
                export.prologueLeftOut += 1
                continue
            }
            if !keepsReads, onlyReads(step.command), position != kept {
                export.readsLeftOut += 1
                continue
            }
            guard let command = replayable(step.command, result: result) else {
                export.skipped.append(
                    "\(result.id): \(step.command.action) on a ref whose element has no identifier or label")
                continue
            }
            if state.settledChange, command.actsAtOnce {
                commands.append(
                    Step(
                        .waitStable(quietSeconds: ScreenChanges.quietSeconds, timeout: Self.settleTimeout),
                        device: step.device))
            }
            let retry = Retry.actions.contains(command.action) ? step.retry : nil
            let measured = Step.measureActions.contains(command.action)
            commands.append(
                Step(
                    command, reportsChanges: retry?.whenUnchanged == true ? true : nil, optional: step.optional,
                    retry: retry, measure: measured && step.measure,
                    maximumResponse: measured ? step.maximumResponse : nil, device: step.device))
            state.settledChange = command.changesScreen && result.changes?.settled == true
            if step.command.selector?.ref != nil, let index = result.resolvedSelector?.index {
                export.skipped.append(
                    "\(result.id): kept, but found by index \(index) among equal elements; check that it replays on the same one"
                )
            }
        }
        if let bundleIdentifier {
            var plan = Plan(
                bundleIdentifier: bundleIdentifier, initialState: .none, commands: commands, devices: devices)
            switch devices.isEmpty ? commands.first?.command : nil {
            case .launch(let launch) where launch.bundleIdentifier == bundleIdentifier:
                plan.initialState = .launch
                plan.launchArguments = launch.arguments
                plan.launchEnvironment = launch.environment
                plan.standIns = launch.standIns
                plan.launchConsole = launch.console
                plan.commands.removeFirst()
            case .activate(bundleIdentifier):
                plan.initialState = .activate
                plan.commands.removeFirst()
            default: break
            }
            export.plan = plan
        }
        return export
    }

    /// The plan that reproduces the step at failure: the steps from the
    /// last launch of its app before it, or else from the journal's start,
    /// through the step itself, which stays whether or not it acted.
    public static func repro(_ entries: [JournalEntry], failure: Int) throws -> Export {
        try plan(entries, range: .positions(reproStart(entries, failure: failure)...failure), keeping: failure)
    }

    /// The position repro starts at: the last successful launch of the
    /// failed step's app before it, or else 0.
    static func reproStart(_ entries: [JournalEntry], failure: Int) -> Int {
        let app = entries[failure].bundleIdentifier
        return entries[..<failure].lastIndex { entry in
            guard case .launch(let launch)? = entry.step?.command else { return false }
            return launch.bundleIdentifier == app && entry.result?.status == .ok
        } ?? 0
    }

    /// The longest an exported waitStable waits. The session's step settled
    /// within ScreenChanges.settleTimeout; a replay on a busier device gets
    /// more.
    static let settleTimeout = 5.0

    /// The entries of the run that range names, a run or the last run,
    /// with the run's entries in the journals of its other devices when it
    /// had devices, in the order of their times: the steps played one after
    /// another. Nil for another range, or a run without devices. Throws when
    /// another device's journal has none of the run's steps.
    static func entriesAcrossDevices(_ entries: [JournalEntry], range: JournalRange) throws -> [JournalEntry]? {
        switch range {
        case .run, .lastRun: break
        default: return nil
        }
        let own = try range.positions(in: entries).map { entries[$0] }
        guard let first = own.first(where: { $0.planDevices != nil }), let run = first.run,
            let devices = first.planDevices
        else { return nil }
        var merged = own
        for (name, device) in devices.sorted(by: { $0.key < $1.key }) where name != first.planDevice {
            let steps = try SessionJournal(file: URL(fileURLWithPath: device.journal)).entries().filter {
                $0.run == run
            }
            if steps.isEmpty {
                throw MobileControlError.message(
                    "\(device.journal), the journal of the device \(name), has no step of the run \(run)")
            }
            merged += steps
        }
        return merged.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(
            \.element)
    }

    /// Writes the plan of range to file. A run with devices takes the
    /// steps of every device, as entriesAcrossDevices says. Returns the
    /// lines that report it: the file, its step count and the steps left
    /// out, then each step skipped.
    public static func writePlan(
        _ entries: [JournalEntry], range: JournalRange = .all, keepsReads: Bool = false, to file: URL
    ) throws -> [String] {
        let export =
            try entriesAcrossDevices(entries, range: range).map {
                try plan($0, keepsReads: keepsReads, acrossDevices: true)
            }
            ?? plan(entries, range: range, keepsReads: keepsReads)
        guard let plan = export.plan else { throw MobileControlError.message("the journal has no step in the range") }
        try JSONEncoder.prettyPrinted.encode(plan).write(to: file)
        return [
            "wrote \(file.path): \(plan.commands.count) steps; left out \(export.readsLeftOut) read-only steps and "
                + "\(export.prologueLeftOut) prologue steps that repeat the app's state"
        ] + export.skipped.map { "skipped \($0)" }
    }

    /// Whether a prologue step sets what the replay already has.
    private static func repeats(_ command: Command, named: String?, inFront: String?, idleWaits: Bool) -> Bool {
        switch command {
        case .activate(let app): inFront == app
        case .target(let app): named == app
        case .idleWaits(let enabled): enabled == idleWaits
        default: false
        }
    }

    /// Whether a step only reads the app or the screen, so that a replay
    /// needs it for nothing.
    private static func onlyReads(_ command: Command) -> Bool {
        switch command {
        case .tree, .screenshot, .describe, .exists, .elementAt, .see: true
        default: false
        }
    }

    private static func replayable(_ command: Command, result: StepResult) -> Command? {
        guard command.selector?.ref != nil else { return command }
        if let selector = result.resolvedSelector { return command.replacingSelector(with: selector) }
        if case .tap = command, case .element(let element)? = result.output, let frame = element.frame {
            return .tapAt(frame.center, space: .points)
        }
        return nil
    }

    /// The entries after the first since, in short: the session's device
    /// and start when since is 0, the step count, every failure, crash,
    /// recording, mark and note, with a note's second in its recording, the
    /// runs, the most frequent log errors, and the last steps other than the
    /// prologues that succeeded. Each event shows its sequence number. The
    /// last line is the cursor of the next call.
    public static func summary(
        _ entries: [JournalEntry], since: Int = 0, lastSteps: Int = defaultLastSteps, logErrors: Int = 10
    ) -> String {
        var lines: [String] = []
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm:ss.SSS"
        if since == 0, let start = entries.first(where: { $0.event == .sessionStarted }), let device = start.device {
            lines.append(
                "session on \(device.name) (\(device.identifier)) from \(ISO8601DateFormatter().string(from: start.time))"
            )
            if let directory = start.directory { lines.append("files: \(directory)") }
        }
        let numbered = entries.enumerated().dropFirst(since).map { (seq: $0.offset + 1, entry: $0.element) }
        func at(_ item: (seq: Int, entry: JournalEntry)) -> String {
            "#\(item.seq) \(time.string(from: item.entry.time))"
        }
        let steps = numbered.filter { $0.entry.event == .step }
        let failed = steps.filter { $0.entry.result?.status == .failed }
        lines.append("\(steps.count) steps, \(failed.count) failed" + (since > 0 ? " after #\(since)" : ""))
        var notable: [String] = []
        for item in numbered {
            let entry = item.entry
            switch entry.event {
            case .step:
                guard let result = entry.result else { continue }
                if result.status == .failed {
                    notable.append("\(at(item)) failed \(describe(entry)): \(result.error ?? "")")
                }
                if let crash = result.crash {
                    notable.append(
                        "\(at(item)) crash \(crash.process) \([crash.exception, crash.signal].compactMap { $0 }.joined(separator: " ")) \(crash.file)"
                    )
                } else if result.appExited == true {
                    notable.append("\(at(item)) the app exited")
                }
            case .recordingStarted, .recordingStopped:
                notable.append("\(at(item)) \(entry.event.rawValue) \(entry.file ?? "")")
            case .markStarted, .markStopped:
                notable.append("\(at(item)) \(entry.event.rawValue) \(entry.mark ?? "")" + voiced(entry))
            case .note:
                var line = "\(at(item)) note\(voiced(entry)) \(entry.note ?? "")"
                if let moment = recordingMoment(at: item.seq - 1, in: entries) {
                    line += " [recording #\(moment.seq) at " + String(format: "%.1f s]", moment.seconds)
                }
                notable.append(line)
            case .inserted:
                let seqs = (entry.inserted ?? []).map { "#\($0)" }.joined(separator: ", ")
                notable.append("\(at(item)) inserted \(seqs)")
            case .sessionStarted, .sessionStopped:
                break
            }
        }
        if !notable.isEmpty { lines += ["", "notable:"] + notable }
        var runs: [(run: String, steps: Int, failed: Int)] = []
        for item in steps {
            guard let run = item.entry.run else { continue }
            if runs.last?.run != run { runs.append((run, 0, 0)) }
            runs[runs.count - 1].steps += 1
            if item.entry.result?.status == .failed { runs[runs.count - 1].failed += 1 }
        }
        if !runs.isEmpty {
            lines += ["", "runs: \(runs.count); the last:"]
            lines += runs.suffix(5).map { "\($0.run): \($0.steps) steps, \($0.failed) failed" }
        }
        // A step entry written before entries held their own logErrors has them only in its result.
        let errors = LogLine.folded(numbered.flatMap { $0.entry.logErrors ?? $0.entry.result?.logErrors ?? [] })
        if !errors.isEmpty {
            let total = errors.reduce(0) { $0 + ($1.count ?? 1) }
            lines += ["", "log errors: \(total) lines, \(errors.count) distinct; the most frequent:"]
            for line in errors.sorted(by: { ($0.count ?? 1) > ($1.count ?? 1) }).prefix(logErrors) {
                let message = line.message.count > 200 ? line.message.prefix(199) + "…" : line.message
                lines.append("\(line.count ?? 1)× \(line.level.lowercased()) \(message)")
            }
        }
        lines += ["", "last steps:"]
        let shown = steps.filter { $0.entry.prologue != true || $0.entry.result?.status != .ok }
        for item in shown.suffix(lastSteps) {
            guard let result = item.entry.result else { continue }
            lines.append(
                "\(at(item)) \(result.status.rawValue) \(describe(item.entry)) "
                    + String(format: "%.2f s", result.seconds))
        }
        lines += ["", "next: \(max(since, entries.count))"]
        return lines.joined(separator: "\n")
    }

    private static func voiced(_ entry: JournalEntry) -> String {
        entry.source == .voice ? " (voice)" : ""
    }

    /// The sequence number of the recordingStarted entry of the recording
    /// that runs at the entry at position, and the entry's seconds from the
    /// recording's start, which clip takes.
    static func recordingMoment(at position: Int, in entries: [JournalEntry]) -> (seq: Int, seconds: Double)? {
        guard
            let start = entries[..<position].lastIndex(where: {
                $0.event == .recordingStarted || $0.event == .recordingStopped
            }), entries[start].event == .recordingStarted
        else { return nil }
        return (start + 1, entries[position].time.timeIntervalSince(entries[start].time))
    }

    private static func describe(_ entry: JournalEntry) -> String {
        guard let step = entry.step else { return "" }
        var text = step.command.action
        if let selector = step.command.selector { text += " " + selector.description }
        if step.command.selector?.ref != nil, let resolved = entry.result?.resolvedSelector {
            text += " (\(resolved.description))"
        }
        return text
    }
}

extension Command {
    /// Whether the command acts on the app without waiting for the screen:
    /// at a point, or on an element a snapshot shows.
    fileprivate var actsAtOnce: Bool {
        switch self {
        case .tap, .doubleTap, .press, .type, .key, .hideKeyboard, .accessibilityAction, .adjust, .swipe, .scrollTo,
            .tapAt, .drag, .gesture:
            true
        default: false
        }
    }
}
