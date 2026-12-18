import Darwin
import Foundation

struct ProcessResult: Sendable {
    let status: Int32
    let standardOutput: String
    let standardError: String
}

enum ProcessRunner {
    /// Runs command through env and waits for it, with input as its
    /// standard input. With capture, returns its output. Without, its output
    /// goes to standard error, which keeps standard output for results. check
    /// throws on a nonzero status.
    @discardableResult
    static func run(
        _ command: [String], currentDirectory: URL? = nil, input: Data? = nil, capture: Bool = false,
        check: Bool = true
    ) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }

        // Files, not pipes: a pipe's buffer fills on long output and stalls
        // the child until someone reads it.
        let directory = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        let outputFile = directory.appending(path: "stdout")
        let errorFile = directory.appending(path: "stderr")
        if capture || input != nil {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if let input {
            let inputFile = directory.appending(path: "stdin")
            try input.write(to: inputFile)
            process.standardInput = try FileHandle(forReadingFrom: inputFile)
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        if capture {
            FileManager.default.createFile(atPath: outputFile.path, contents: nil)
            FileManager.default.createFile(atPath: errorFile.path, contents: nil)
            process.standardOutput = try FileHandle(forWritingTo: outputFile)
            process.standardError = try FileHandle(forWritingTo: errorFile)
        } else {
            process.standardOutput = FileHandle.standardError
            process.standardError = FileHandle.standardError
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        try process.run()
        process.waitUntilExit()
        let output = capture ? try String(contentsOf: outputFile, encoding: .utf8) : ""
        let error = capture ? try String(contentsOf: errorFile, encoding: .utf8) : ""
        let result = ProcessResult(status: process.terminationStatus, standardOutput: output, standardError: error)
        if check, result.status != 0 {
            throw MobileControlError.commandFailed(
                command: command, status: result.status,
                output: [output, error].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        return result
    }

    /// Starts command in a session of its own, so it outlives this process
    /// and the terminal's hangup. Its pid leads the session's process group.
    /// Its output goes to log, after what log holds when append is set.
    /// SIGINT and SIGTERM reach it with their default actions, though a run
    /// ignores them while it plays.
    static func spawnDetached(
        _ command: [String], currentDirectory: URL, log: URL, append: Bool = false
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(
            &actions, 1, log.path, O_WRONLY | O_CREAT | (append ? O_APPEND : O_TRUNC), 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, currentDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGINT)
        sigaddset(&defaults, SIGTERM)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF))

        let arguments = ["/usr/bin/env"] + command
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { for argument in argv { free(argument) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/usr/bin/env", &actions, &attributes, &argv, environ)
        guard status == 0 else {
            throw MobileControlError.message(
                "cannot start \(command.first ?? "process"): \(String(cString: strerror(status)))")
        }
        return pid
    }

    /// Waits until pid ends, for up to timeout seconds. False when it still runs.
    static func waitForExit(_ pid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while isRunning(pid) {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    /// Whether pid names a running process. A finished child of this process
    /// is reaped here. A finished child of another process, such as the MCP
    /// server that started a session, stays a zombie until that process
    /// reaps it, and counts as ended.
    static func isRunning(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid { return false }
        guard kill(pid, 0) == 0 else { return false }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat != SZOMB
    }
}
