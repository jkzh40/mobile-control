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

    public init(
        steps: [Step], finally: [Step] = [], variables: [String: String]? = nil, secrets: Set<String> = []
    ) {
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
    /// nothing. A step whose app exited does not play again.
    static func replay(_ step: Step, after result: StepResult) -> String? {
        guard let retry = step.retry, result.appExited != true else { return nil }
        if result.status == .failed, result.performed != true {
            return result.error ?? "\(step.command.action) failed"
        }
        if retry.whenUnchanged, result.status == .ok, let changes = result.changes, changes.settled, changes.isEmpty {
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
    /// first, so that one holding another goes whole.
    func redacting(_ text: String) -> String {
        secretValues.sorted { $0.value.count > $1.value.count }.reduce(text) {
            $0.replacingOccurrences(of: $1.value, with: "${\($1.name)}")
        }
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
    /// step retries whenUnchanged without its changes, or when a step names
    /// a variable that variables does not hold.
    public func run(variables: [String: String], secrets: Set<String> = [], file: URL? = nil) throws -> PlanRun {
        let steps = try Self.expanding(self.steps, calledFrom: file.map { [$0.standardizedFileURL.path] } ?? [])
        let finally = finallySteps
        do {
            try Self.checkIds(steps + finally)
            try Self.checkRetries(steps + finally)
        } catch let error as CommandError {
            throw MobileControlError.message(error.message)
        }
        var names = Set<String>()
        for step in steps + finally { names.formUnion(try PlanVariables.names(in: step)) }
        let missing = names.subtracting(variables.keys)
        guard missing.isEmpty else {
            throw MobileControlError.message(
                "the plan uses variables without a value: \(missing.sorted().joined(separator: ", "))")
        }
        return PlanRun(
            steps: steps, finally: finally, variables: variables.filter { names.contains($0.key) },
            secrets: secrets.intersection(names))
    }

    /// Steps with each runPlan replaced by the called plan's start step and
    /// commands, its idle waits left to the caller. Each called step's id
    /// gets the call's id and a slash before it, and its variables take the
    /// call's values, which may name the caller's variables. A call that
    /// leaves another app current ends with a target of the caller's app,
    /// id `<call id>/return`. chain lists the plan files that led here.
    private static func expanding(_ steps: [Step], calledFrom chain: [String]) throws -> [Step] {
        var app: String?
        var expanded: [Step] = []
        for step in steps {
            guard case .runPlan(let call) = step.command else {
                app = step.command.bundleIdentifier ?? app
                expanded.append(step)
                continue
            }
            let file = URL(fileURLWithPath: call.path).standardizedFileURL
            if chain.contains(file.path) {
                throw MobileControlError.message(
                    "a plan runs itself: \((chain + [file.path]).joined(separator: " runs "))")
            }
            let plan = try read(file)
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
                return filled
            }
            expanded += called
            if let app, called.last(where: { $0.command.bundleIdentifier != nil })?.command.bundleIdentifier != app {
                expanded.append(Step(id: "\(prefix)/return", .target(bundleIdentifier: app)))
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
