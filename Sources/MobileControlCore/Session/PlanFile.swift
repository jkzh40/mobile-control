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

    /// The results of perform on each step up to and including the first
    /// that fails, then on every finally step. When perform throws, the
    /// finally steps still play before the first error propagates, so that a
    /// broken connection does not leave a location or an appearance set.
    func play(_ perform: (Step) throws -> StepResult) throws -> (results: [StepResult], finally: [StepResult]) {
        var results: [StepResult] = []
        var failure: (any Error)?
        do {
            for step in steps {
                let result = try perform(step)
                results.append(result)
                if result.status == .failed { break }
            }
        } catch {
            failure = error
        }
        var cleanup: [StepResult] = []
        for step in finally {
            do {
                cleanup.append(try perform(step))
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
