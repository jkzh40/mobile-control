import Foundation
import MobileControlKit

/// The steps a run plays, the steps it ends with whether they succeed or
/// fail, and the values of the variables in them.
public struct PlanRun: Sendable {
    public var steps: [Step]
    public var finally: [Step]
    /// Nil plays the steps as written: a shortcut's strings hold no variables.
    public var variables: [String: String]?
    /// The variables whose values a result shows as ${NAME}.
    public var secrets: Set<String>
    /// Whether an assertScreen whose screen differs from its baseline
    /// writes the screen as the baseline, and passes.
    public var updatesBaselines = false
    /// Whether every step that touches the screen at a stamped time is
    /// measured, as a step with measure is.
    public var measures = false
    /// Whether each step after the prologue leaves a screenshot and a tree
    /// of the screen after it, for diff.
    public var capturesEachStep = false
    /// The Instruments template to record a trace of the plan's app with
    /// while the run plays. Nil records none.
    public var traceTemplate: String?
    /// The plan's devices, by the name its steps give. Empty when the run
    /// plays on one device.
    public var devices: [String: String]

    public init(
        steps: [Step], finally: [Step] = [], variables: [String: String]? = nil, secrets: Set<String> = [],
        devices: [String: String] = [:]
    ) {
        self.devices = devices
        self.steps = steps
        self.finally = finally
        self.variables = variables
        self.secrets = secrets
    }

    /// The results of the steps up to and including the first that fails,
    /// then of every finally step. Index is the step's position in steps,
    /// then finally. attempt plays a step once. A step plays again as its
    /// retry says, while replay gives a reason. An optional step that still
    /// fails is skipped, unless its app exited. finish completes the result
    /// of the last attempt. When attempt or finish throws, the finally steps
    /// still play before the first error propagates, so that a broken
    /// connection does not leave a location or an appearance set. When stopRequested returns a signal before a step,
    /// or before a retry, no more steps play: the finally steps play, then
    /// play throws RunStopped.
    func play(
        attempt: (_ index: Int, Step) throws -> StepResult,
        finish: (_ index: Int, Step, StepResult) throws -> StepResult = { $2 },
        stopRequested: () -> Int32? = StopRequest.signal.get
    ) throws -> (results: [StepResult], finally: [StepResult]) {
        func play(_ index: Int, _ step: Step) throws -> StepResult {
            var result = try attempt(index, step)
            var errors: [String] = []
            while let retry = step.retry, errors.count < retry.times, let reason = Self.replay(step, after: result),
                stopRequested() == nil
            {
                errors.append(reason)
                Thread.sleep(forTimeInterval: retry.delay)
                result = try attempt(index, step)
            }
            if !errors.isEmpty { result.attempts = errors }
            if result.status == .failed, step.optional, result.appExited != true { result.status = .skipped }
            var finished = try finish(index, step, result)
            if step.isPrologue { finished.prologue = true }
            return finished
        }
        var results: [StepResult] = []
        var failure: (any Error)?
        do {
            for (index, step) in steps.enumerated() {
                if let signal = stopRequested() {
                    throw RunStopped(signal: signal, before: step.id ?? step.command.action)
                }
                let result = try play(index, step)
                results.append(result)
                if result.status == .failed { break }
            }
        } catch {
            failure = error
        }
        var cleanup: [StepResult] = []
        for (offset, step) in finally.enumerated() {
            do {
                cleanup.append(try play(steps.count + offset, step))
            } catch {
                if failure == nil {
                    failure = error
                } else {
                    note("cannot play \(step.id ?? step.command.action): \(error.localizedDescription)")
                }
            }
        }
        if let failure { throw failure }
        return (results, cleanup)
    }

    /// Why a step with a retry plays again after result, or nil when it does
    /// not: its action did not run, or with whenUnchanged, it ran and changed
    /// nothing. A step whose app exited does not play again, and neither does
    /// one whose hint names controls inside its element: the same tap would
    /// miss them again.
    static func replay(_ step: Step, after result: StepResult) -> String? {
        guard let retry = step.retry, result.appExited != true else { return nil }
        if result.status == .failed, result.performed != true {
            return result.error ?? "\(step.command.action) failed"
        }
        if retry.whenUnchanged, result.status == .ok, result.hint == nil, let changes = result.changes,
            changes.settled, changes.isEmpty
        {
            return "the \(step.command.action) ran and changed nothing"
        }
        return nil
    }

    func playing(_ step: Step) throws -> Step {
        guard let variables else { return step }
        return try PlanVariables.fill(step, from: variables)
    }

    var secretValues: [(name: String, value: String)] {
        secrets.sorted().compactMap { name in variables?[name].flatMap { $0.isEmpty ? nil : (name, $0) } }
    }

    /// text with each secret's value replaced by ${NAME}, the longest value
    /// first, so that one holding another goes whole. The value goes also
    /// where a URL, a form or a JSON string encodes it, as a HAR file holds it.
    func redacting(_ text: String) -> String {
        secretValues.flatMap { secret in Self.encodings(of: secret.value).map { ($0, secret.name) } }
            .sorted { $0.0.count > $1.0.count }
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: "${\($1.1)}") }
    }

    private static func encodings(of value: String) -> Set<String> {
        let form = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        let json = [JSONSerialization.WritingOptions.fragmentsAllowed, [.fragmentsAllowed, .withoutEscapingSlashes]]
            .compactMap { try? JSONSerialization.data(withJSONObject: value, options: $0) }
            .map { String(decoding: $0.dropFirst().dropLast(), as: UTF8.self) }
        return Set(
            [
                value, value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), form,
                form?.replacingOccurrences(of: "%20", with: "+"),
            ].compactMap { $0 } + json)
    }

    /// A tree read per frame cannot keep up with the frames, so a recording
    /// cannot mask a secret.
    public func checkRecordable() throws {
        guard let secret = secretValues.first?.name else { return }
        throw MobileControlError.message(
            "a recording cannot hide the value of the secret \(secret): record the run without the secret")
    }

    func typesSecret(_ step: Step) -> Bool {
        guard case .type(_, let text, _) = step.command else { return false }
        return redacting(text) != text
    }

    func redacting<Value: Codable>(_ result: Value) throws -> Value {
        guard !secretValues.isEmpty else { return result }
        func redact(_ value: Any) -> Any {
            switch value {
            case let string as String: redacting(string)
            case let array as [Any]: array.map(redact)
            case let object as [String: Any]: object.mapValues(redact)
            default: value
            }
        }
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result))
        return try JSONDecoder().decode(
            Value.self, from: JSONSerialization.data(withJSONObject: redact(json), options: .fragmentsAllowed))
    }
}

extension Plan {
    /// The run of the plan's steps, with each runPlan step replaced by the
    /// steps of the plan it calls, filled from variables. file is the plan's
    /// own, nil for standard input or steps given inline. Throws before any
    /// step runs when a plan runs itself, when two steps share an id, when a
    /// step retries whenUnchanged without its changes, when a step names a
    /// variable that variables does not hold, or when a step's device is
    /// not one of devices. The devices' values take variables too.
    public func run(variables: [String: String], secrets: Set<String> = [], file: URL? = nil) throws -> PlanRun {
        let steps = try Self.expanding(self.steps, calledFrom: file.map { [$0.standardizedFileURL.path] } ?? [])
        let finally = finallySteps
        do {
            try Self.checkIds(steps + finally)
            try Self.checkRetries(steps + finally)
            try Self.checkDevices(steps + finally, devices: devices)
        } catch let error as CommandError {
            throw MobileControlError.message(error.message)
        }
        var names = Set<String>()
        for step in steps + finally { names.formUnion(try PlanVariables.names(in: step)) }
        let deviceNames = devices.values.reduce(into: Set<String>()) { $0.formUnion(PlanVariables.names(in: $1)) }
        let missing = names.union(deviceNames).subtracting(variables.keys)
        guard missing.isEmpty else {
            throw MobileControlError.message(
                "the plan uses variables without a value: \(missing.sorted().joined(separator: ", "))")
        }
        return PlanRun(
            steps: steps, finally: finally, variables: variables.filter { names.contains($0.key) },
            secrets: secrets.intersection(names),
            devices: devices.mapValues { PlanVariables.fill($0, from: variables) })
    }

    /// Steps with each runPlan replaced by the called plan's start step and
    /// commands, its idle waits left to the caller. Each called step's id
    /// gets the call's id and a slash before it, and its variables take the
    /// call's values, which may name the caller's variables, and the call's
    /// device. A call that leaves another app current on its device ends
    /// with a target of the caller's app there, id `<call id>/return`. chain
    /// lists the plan files that led here.
    private static func expanding(_ steps: [Step], calledFrom chain: [String]) throws -> [Step] {
        var apps: [String: String] = [:]
        var expanded: [Step] = []
        for step in steps {
            let device = step.device ?? ""
            guard case .runPlan(let call) = step.command else {
                apps[device] = step.command.bundleIdentifier ?? apps[device]
                expanded.append(step)
                continue
            }
            let file = URL(fileURLWithPath: call.path).standardizedFileURL
            if chain.contains(file.path) {
                throw MobileControlError.message(
                    "a plan runs itself: \((chain + [file.path]).joined(separator: " runs "))")
            }
            let plan = try read(file)
            guard plan.devices.isEmpty else {
                throw MobileControlError.message(
                    "\(file.path) has devices, which a called plan cannot have: its steps play on the call's device")
            }
            guard plan.finally.isEmpty else {
                throw MobileControlError.message(
                    "\(file.path) has finally steps, which a called plan cannot have: give them to the plan that calls it"
                )
            }
            var start = plan.startStep
            start.isPrologue = false
            let prefix = step.id ?? step.command.action
            let called = try expanding([start] + plan.commandSteps, calledFrom: chain + [file.path]).map { called in
                var filled = try PlanVariables.fill(called, from: call.variables)
                filled.id = "\(prefix)/\(called.id ?? called.command.action)"
                filled.device = step.device
                return filled
            }
            expanded += called
            if let app = apps[device],
                called.last(where: { $0.command.bundleIdentifier != nil })?.command.bundleIdentifier != app
            {
                expanded.append(Step(id: "\(prefix)/return", .target(bundleIdentifier: app), device: step.device))
            }
        }
        return expanded
    }

    /// directory is the plan file's, or the current one for standard input.
    public static func decode(_ data: Data, source: String, referencesIn directory: URL) throws -> Plan {
        do {
            return try JSONDecoder().decode(Plan.self, from: data).resolvingReferences(relativeTo: directory)
        } catch let error as DecodingError {
            throw MobileControlError.message("cannot read the plan from \(source): \(error.explanation)")
        } catch {
            throw MobileControlError.message("cannot read the plan from \(source): \(error.localizedDescription)")
        }
    }

    public static func read(_ file: URL) throws -> Plan {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw MobileControlError.message("cannot read the plan from \(file.path): \(error.localizedDescription)")
        }
        return try decode(data, source: file.path, referencesIn: file.deletingLastPathComponent())
    }
}
