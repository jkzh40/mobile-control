import Foundation

struct ProcessResult: Sendable {
    let status: Int32
    let standardOutput: String
    let standardError: String
}

enum ProcessRunner {
    @discardableResult
    static func run(
        _ command: [String],
        currentDirectory: URL,
        capture: Bool = false,
        check: Bool = true
    ) throws -> ProcessResult {
        guard !command.isEmpty else {
            throw MobileControlError.message("cannot run an empty command")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = currentDirectory

        var captureDirectory: URL?
        var outputHandle: FileHandle?
        var errorHandle: FileHandle?
        var outputURL: URL?
        var errorURL: URL?

        if capture {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "mobile-control-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let stdout = directory.appending(path: "stdout")
            let stderr = directory.appending(path: "stderr")
            FileManager.default.createFile(atPath: stdout.path, contents: nil)
            FileManager.default.createFile(atPath: stderr.path, contents: nil)
            let stdoutHandle = try FileHandle(forWritingTo: stdout)
            let stderrHandle = try FileHandle(forWritingTo: stderr)
            process.standardOutput = stdoutHandle
            process.standardError = stderrHandle
            captureDirectory = directory
            outputHandle = stdoutHandle
            errorHandle = stderrHandle
            outputURL = stdout
            errorURL = stderr
        } else {
            process.standardOutput = FileHandle.standardOutput
            process.standardError = FileHandle.standardError
        }

        defer {
            try? outputHandle?.close()
            try? errorHandle?.close()
            if let captureDirectory {
                try? FileManager.default.removeItem(at: captureDirectory)
            }
        }

        try process.run()
        process.waitUntilExit()
        try outputHandle?.synchronize()
        try errorHandle?.synchronize()
        try outputHandle?.close()
        try errorHandle?.close()
        outputHandle = nil
        errorHandle = nil

        let output = try outputURL.map { try String(contentsOf: $0, encoding: .utf8) } ?? ""
        let error = try errorURL.map { try String(contentsOf: $0, encoding: .utf8) } ?? ""
        let result = ProcessResult(
            status: process.terminationStatus,
            standardOutput: output,
            standardError: error
        )

        if check && result.status != 0 {
            throw MobileControlError.commandFailed(
                command: command,
                status: result.status,
                output: [output, error]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            )
        }
        return result
    }
}
