import Foundation
import MobileControlKit

/// The steps a run plays, the steps it ends with whether they succeed or
/// fail, and the values of the variables in them.
public struct PlanRun: Sendable {
    public var steps: [Step]
    public var finally: [Step]
    /// Nil plays the steps as written: a shortcut's strings hold no variables.
    public var variables: [String: String]?

    public init(steps: [Step], finally: [Step] = [], variables: [String: String]? = nil) {
        self.steps = steps
        self.finally = finally
        self.variables = variables
    }

    /// The results of the steps up to and including the first that fails,
    /// then of every finally step. Index is the step's position in steps,
    /// then finally. attempt plays a step once. A step that fails plays again
    /// as its retry says, while its action did not run and its app did not
    /// exit. An optional step that still fails is skipped, unless its app
    /// exited. finish completes the result of the last attempt. When attempt
    /// or finish throws, the finally steps still play before the first error
    /// propagates, so that a broken connection does not leave a location or
    /// an appearance set.
    func play(
        attempt: (_ index: Int, Step) throws -> StepResult,
        finish: (_ index: Int, Step, StepResult) throws -> StepResult = { $2 }
    ) throws -> (results: [StepResult], finally: [StepResult]) {
        func play(_ index: Int, _ step: Step) throws -> StepResult {
            var result = try attempt(index, step)
            var errors: [String] = []
            while result.status == .failed, result.performed != true, result.appExited != true,
                errors.count < step.retry?.times ?? 0
            {
                errors.append(result.error ?? "\(step.command.action) failed")
                Thread.sleep(forTimeInterval: step.retry?.delay ?? 0)
                result = try attempt(index, step)
            }
            if !errors.isEmpty { result.attempts = errors }
            if result.status == .failed, step.optional, result.appExited != true { result.status = .skipped }
            return try finish(index, step, result)
        }
        var results: [StepResult] = []
        var failure: (any Error)?
        do {
            for (index, step) in steps.enumerated() {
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

    /// The step to play: step with its variables filled.
    func playing(_ step: Step) throws -> Step {
        guard let variables else { return step }
        return try PlanVariables.fill(step, from: variables)
    }
}

extension Plan {
    /// The run of the plan's steps with variables. Throws when a step names
    /// a variable that variables does not hold.
    public func run(variables: [String: String]) throws -> PlanRun {
        let steps = self.steps
        let finally = finallySteps
        var names = Set<String>()
        for step in steps + finally { names.formUnion(try PlanVariables.names(in: step)) }
        let missing = names.subtracting(variables.keys)
        guard missing.isEmpty else {
            throw MobileControlError.message(
                "the plan uses variables without a value: \(missing.sorted().joined(separator: ", "))")
        }
        return PlanRun(steps: steps, finally: finally, variables: variables.filter { names.contains($0.key) })
    }

    /// directory is the plan file's, or the current one for standard input.
    public static func decode(_ data: Data, source: String, referencesIn directory: URL) throws -> Plan {
        do {
            return try JSONDecoder().decode(Plan.self, from: data).resolvingReferences(relativeTo: directory)
        } catch {
            throw MobileControlError.message("cannot read the plan from \(source): \(error)")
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
