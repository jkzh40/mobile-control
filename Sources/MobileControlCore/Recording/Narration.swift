import AVFoundation
import Darwin
import Foundation
import MobileControlKit

/// A narration in progress: the worker process that records the Mac's
/// microphone into file.
public struct Narration: Codable, Sendable, Equatable {
    public let pid: Int32
    public let file: URL
}

/// Records what a person says during a session or a recording, and turns it
/// into the session journal's notes and marks. A worker process, the
/// mobile-control executable's narrate-worker, owns each narration. It
/// records until it gets SIGINT or its session ends. Then it transcribes the
/// audio in one batch and inserts the entries into the journal at their
/// times.
public enum Narrator {
    /// How long a worker may take to start recording. It covers the
    /// microphone's permission prompt, which a person answers.
    static let startTimeout: TimeInterval = 60
    /// How long a stop waits for the worker's transcription. A worker that
    /// takes longer goes on, and inserts its entries when it ends.
    static let stopTimeout: TimeInterval = 300
    static let startedPrefix = "Narration started at "
    /// The worker prints it once its entries are in the journal.
    static let finishedPrefix = "Narration inserted "

    /// Runs worker with file as its last argument, and returns once it
    /// records. The worker's log goes next to file.
    public static func start(_ worker: [String], into file: URL) throws -> Narration {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let log = Self.log(of: file)
        let pid = try ProcessRunner.spawnDetached(
            worker + [file.path], currentDirectory: file.deletingLastPathComponent(), log: log)
        _ = try WorkerStart.wait(for: startedPrefix, in: log, of: pid, timeout: startTimeout, what: "the narration")
        return Narration(pid: pid, file: file)
    }

    /// Asks the worker to stop. wait then waits for its entries.
    public static func requestStop(_ narration: Narration) { kill(narration.pid, SIGINT) }

    /// Waits for the worker to insert its entries into the journal. Notes
    /// a worker that takes longer than stopTimeout, which goes on.
    public static func wait(for narration: Narration) {
        guard ProcessRunner.waitForExit(narration.pid, timeout: stopTimeout) else {
            return note(
                "the narration worker \(narration.pid) still transcribes \(narration.file.path); "
                    + "its notes go into the journal when it ends")
        }
        let log = (try? String(contentsOf: Self.log(of: narration.file), encoding: .utf8)) ?? ""
        if !log.contains(finishedPrefix) {
            note("the narration put nothing in the journal; \(narration.file.path) holds the audio:\n\(log)")
        }
    }

    private static func log(of file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("log") }

    /// How often a worker checks that its session still runs.
    static let sessionCheckInterval: TimeInterval = 1

    /// The worker's body: records into file until stopped is signalled or
    /// the session ends, as when idle, then inserts what it heard into the
    /// session's journal. Prints the started line once it records, and the
    /// finished line once the entries are in.
    public static func record(into file: URL, session: SessionRecord, stopped: DispatchSemaphore) throws {
        let microphone = try MicrophoneRecorder(file: file)
        print(WorkerStart.line(startedPrefix, at: microphone.started))
        fflush(stdout)
        while stopped.wait(timeout: .now() + sessionCheckInterval) == .timedOut, ProcessRunner.isRunning(session.pid) {}
        microphone.stop()
        let entries = NarrationTranscript.entries(
            try NarrationTranscript.phrases(of: file), startedAt: microphone.started)
        try session.journal.insert(entries)
        let notes = entries.filter { $0.event == .note }.count
        print("\(finishedPrefix)\(notes) notes and \(entries.count - notes) marks into \(session.journal.file.path)")
    }
}

/// The Mac's default microphone, recorded into an AAC file.
final class MicrophoneRecorder {
    /// The Mac's time at the audio's start.
    let started: Date
    private let recorder: AVAudioRecorder

    /// How far ahead the recording is scheduled, so that its start has a
    /// known time on the audio device's clock.
    private static let lead: TimeInterval = 0.1

    init(file: URL) throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted:
            throw MobileControlError.message(
                "the Mac's microphone is not allowed for this terminal: allow it in System Settings → "
                    + "Privacy & Security → Microphone")
        case .notDetermined:
            let answer = Locked(false)
            let answered = DispatchSemaphore(value: 0)
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                answer.set(granted)
                answered.signal()
            }
            answered.wait()
            guard answer.get() else { throw MobileControlError.message("the Mac's microphone was not allowed") }
        default: break
        }
        try? FileManager.default.removeItem(at: file)
        recorder = try AVAudioRecorder(
            url: file,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1])
        guard recorder.prepareToRecord() else {
            throw MobileControlError.message("cannot record the Mac's microphone into \(file.path)")
        }
        let now = recorder.deviceCurrentTime
        let date = Date()
        guard recorder.record(atTime: now + Self.lead) else {
            throw MobileControlError.message("cannot record the Mac's microphone into \(file.path)")
        }
        started = date.addingTimeInterval(Self.lead)
    }

    func stop() { recorder.stop() }
}
