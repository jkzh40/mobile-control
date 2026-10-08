import Foundation
import MobileControlKit

/// Plays steps on a session's runner in order, and writes the files they
/// return into one directory, named in step order.
public struct StepRunner: Sendable {
    public let client: RunnerClient
    public let artifacts: URL

    public init(client: RunnerClient, artifacts: URL) {
        self.client = client
        self.artifacts = artifacts
    }

    /// The results up to and including the first failed step. A step's file
    /// is written as `NN-<id>.<extension>`, and its result carries the path.
    public func run(_ steps: [Step]) throws -> [StepResult] {
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        var results: [StepResult] = []
        for (index, step) in steps.enumerated() {
            let response = try client.send(.step(step), timeout: Self.timeout(for: step.command))
            guard case .result(var result) = response else {
                throw MobileControlError.message("the runner answered \(response) to a step")
            }
            if case .artifact(let artifact) = result.output, let data = artifact.data {
                let name = String(format: "%02d-%@.%@", index + 1, Self.fileName(result.id), artifact.fileExtension)
                let file = artifacts.appending(path: name)
                try data.write(to: file)
                result.output = .artifact(Artifact(fileExtension: artifact.fileExtension, path: file.path))
            }
            results.append(result)
            if result.status == .failed { break }
        }
        return results
    }

    /// How long a step may take before its connection gives up: what the
    /// command waits for, plus a minute for XCTest.
    static func timeout(for command: Command) -> TimeInterval {
        let waits: TimeInterval =
            switch command {
            case .wait(let query), .waitGone(let query), .tap(let query), .doubleTap(let query):
                query.timeout
            case .type(let query, _): query?.timeout ?? 0
            case .press(let query, let seconds): query.timeout + seconds
            case .pause(let seconds): seconds
            case .gesture(let gesture): gesture.seconds
            case .drag(let drag): drag.pressSeconds + drag.holdSeconds
            default: 0
            }
        return waits + 60
    }

    private static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
    }
}

/// What a run reports: one result per step played, and where its files are.
public struct Report: Codable, Sendable {
    public var device: String
    public var succeeded: Bool
    public var artifacts: String
    public var results: [StepResult]
    public var videos: [String]

    public init(device: String, artifacts: URL, results: [StepResult], videos: [URL]) {
        self.device = device
        self.artifacts = artifacts.path
        self.results = results
        self.videos = videos.map(\.path)
        succeeded = results.allSatisfy { $0.status == .ok }
    }

    /// The file of the last step, when it succeeded and wrote one.
    public var lastFile: URL? {
        guard succeeded, case .artifact(let artifact)? = results.last?.output, let path = artifact.path else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }
}
