import Darwin
import Foundation

/// A file opened for appending, held under an exclusive advisory lock, so
/// that CLI processes and the MCP server that share a session take turns.
struct LockedFile: ~Copyable {
    let descriptor: Int32
    private let path: String

    /// Opens path, creating it, and waits for its lock.
    init(_ url: URL) throws {
        path = url.path
        descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Self.error("cannot open", path) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else {
                let error = Self.error("cannot lock", path)
                close(descriptor)
                throw error
            }
        }
    }

    deinit { close(descriptor) }

    /// Runs body while the lock is held.
    func holding<T>(_ body: () throws -> T) rethrows -> T { try body() }

    /// Writes all of data at the end of the file.
    func append(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Self.error("cannot write", path)
                }
                offset += count
            }
        }
    }

    private static func error(_ what: String, _ path: String) -> MobileControlError {
        .message("\(what) \(path): \(String(cString: strerror(errno)))")
    }
}
