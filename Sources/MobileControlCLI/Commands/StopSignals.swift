import Foundation
import MobileControlCore

/// SIGINT and SIGTERM while a run plays. The first sets StopRequest, so the
/// run stops at its next step boundary, plays its finally steps and stops a
/// session it started. A second ends the process at once.
enum StopSignals {
    /// Runs body with the handlers. When a signal arrived, it then notes
    /// body's error, calls beforeEnding and ends the process with the signal.
    static func during<T>(beforeEnding: () -> Void = {}, _ body: () throws -> T) throws -> T {
        let signals = [SIGINT, SIGTERM]
        let sources = signals.map { signal in
            Darwin.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .global())
            source.setEventHandler {
                let first = StopRequest.signal.modify { received in
                    defer { received = received ?? signal }
                    return received == nil
                }
                guard first else { end(signal) }
                note("stopping at the next step, then playing the finally steps. A second signal stops at once.")
            }
            source.resume()
            return source
        }
        let result = Result { try body() }
        for source in sources { source.cancel() }
        for signal in signals { Darwin.signal(signal, SIG_DFL) }
        if let signal = StopRequest.signal.get() {
            if case .failure(let error) = result { note(error.localizedDescription) }
            beforeEnding()
            end(signal)
        }
        return try result.get()
    }

    private static func end(_ signal: Int32) -> Never {
        fflush(stdout)
        Darwin.signal(signal, SIG_DFL)
        kill(getpid(), signal)
        exit(128 + signal)
    }
}
