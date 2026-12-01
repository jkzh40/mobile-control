import Foundation

enum Devicectl {
    /// Runs `xcrun devicectl` with arguments, which name no output flags, and
    /// decodes the JSON it writes. devicectl's output is captured, so it shows
    /// only in the error of a failed run.
    static func json<T>(_ arguments: [String], decode: (Data) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "mobile-control-devicectl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appending(path: "output.json")
        try ProcessRunner.run(
            ["xcrun", "devicectl"] + arguments + ["--json-output", output.path, "--quiet"], capture: true)
        return try read(output, from: arguments, decode: decode)
    }

    static func read<T>(_ output: URL, from arguments: [String], decode: (Data) throws -> T) throws -> T {
        do {
            return try decode(Data(contentsOf: output))
        } catch {
            let command = arguments.prefix { !$0.hasPrefix("-") }.joined(separator: " ")
            throw MobileControlError.message("devicectl \(command) returned invalid JSON: \(error)")
        }
    }
}
