import Foundation
import MobileControlKit

/// The steps a run plays, and the values of the variables in them.
public struct PlanRun: Sendable {
    public var steps: [Step]
    /// Nil plays the steps as written: a shortcut's strings hold no variables.
    public var variables: [String: String]?

    public init(steps: [Step], variables: [String: String]? = nil) {
        self.steps = steps
        self.variables = variables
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
        var names = Set<String>()
        for step in steps { names.formUnion(try PlanVariables.names(in: step)) }
        let missing = names.subtracting(variables.keys)
        guard missing.isEmpty else {
            throw MobileControlError.message(
                "the plan uses variables without a value: \(missing.sorted().joined(separator: ", "))")
        }
        return PlanRun(steps: steps, variables: variables.filter { names.contains($0.key) })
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
