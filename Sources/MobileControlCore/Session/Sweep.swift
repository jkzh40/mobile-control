import Foundation
import MobileControlKit
import MobileVision

extension PlanRun {
    /// The run in one combination of a matrix:
    /// 1. The launch step takes the combination's launch arguments after the plan's.
    /// 2. A simulator's content size is set before the launch, and the
    ///    appearance and the orientation after the prologue.
    /// 3. Each assertLayout without languages reads the locale's language.
    /// 4. Each assertScreen's baseline moves into a directory named by the
    ///    combination, beside the plan's baseline.
    /// Throws when the combination has launch arguments and the run does not
    /// start with a launch.
    public func sweeping(_ combination: MatrixCombination, simulator: Bool) throws -> PlanRun {
        var run = self
        let arguments = combination.launchArguments
        if !arguments.isEmpty {
            guard let start = run.steps.first, case .launch(var launch) = start.command else {
                throw MobileControlError.message(
                    "the matrix's locale, pseudo and contentSize take effect at launch: give the plan initialState launch"
                )
            }
            launch.arguments += arguments
            run.steps[0].command = .launch(launch)
        }
        let languages = try combination.locale.map(MobileVisionAnalyzer.recognitionLanguages(forLocale:)) ?? []
        func sweeping(_ step: Step) -> Step {
            var step = step
            switch step.command {
            case .assertLayout(var assertion) where assertion.reading.languages.isEmpty:
                assertion.reading.languages = languages
                step.command = .assertLayout(assertion)
            case .assertScreen(var assertion):
                let baseline = URL(fileURLWithPath: assertion.path)
                assertion.path =
                    baseline.deletingLastPathComponent().appending(path: combination.name)
                    .appending(path: baseline.lastPathComponent).path
                step.command = .assertScreen(assertion)
            default: break
            }
            return step
        }
        run.steps = run.steps.map(sweeping)
        run.finally = run.finally.map(sweeping)
        run.steps.insert(contentsOf: combination.stepsAfterStart, at: run.steps.prefix(while: \.isPrologue).count)
        run.steps.insert(contentsOf: combination.stepsBeforeStart(simulator: simulator), at: 0)
        do {
            try Plan.checkIds(run.steps + run.finally)
        } catch let error as CommandError {
            throw MobileControlError.message(error.message)
        }
        return run
    }
}

extension Matrix {
    public static func read(_ file: URL) throws -> Matrix {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw MobileControlError.message("cannot read the matrix from \(file.path): \(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(Matrix.self, from: data)
        } catch let error as DecodingError {
            throw MobileControlError.message("cannot read the matrix from \(file.path): \(error.explanation)")
        }
    }
}
