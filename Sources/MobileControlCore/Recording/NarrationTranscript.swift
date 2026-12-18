import AVFoundation
import Foundation
import MobileControlKit
import Speech

/// A narration's words, with their times in the audio, and the journal
/// entries they make.
enum NarrationTranscript {
    struct Word: Equatable {
        /// As the transcriber wrote it, with its spaces and punctuation.
        var text: String
        /// Seconds from the audio's start.
        var start: Double
    }

    /// The words of the speech in file, in phrases as the transcriber split
    /// them. Apple's SpeechTranscriber runs on the Mac and downloads its
    /// model for the Mac's language the first time.
    static func phrases(of file: URL) throws -> [[Word]] {
        guard #available(macOS 26, *) else {
            throw MobileControlError.message("transcribing a narration needs macOS 26; \(file.path) holds the audio")
        }
        let result = Locked<Result<[[Word]], any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                result.set(.success(try await transcribe(file)))
            } catch {
                result.set(.failure(error))
            }
            done.signal()
        }
        done.wait()
        guard let outcome = result.get() else { throw MobileControlError.message("the transcription ended early") }
        return try outcome.get()
    }

    @available(macOS 26, *)
    private static func transcribe(_ file: URL) async throws -> [[Word]] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw MobileControlError.message("SpeechTranscriber does not transcribe \(Locale.current.identifier)")
        }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio = try AVAudioFile(forReading: file)
        async let phrases = transcriber.results.reduce(into: [[Word]]()) { phrases, result in
            phrases.append(
                result.text.runs.compactMap { run in
                    run.audioTimeRange.map {
                        Word(text: String(result.text[run.range].characters), start: $0.start.seconds)
                    }
                })
        }
        if let last = try await analyzer.analyzeSequence(from: audio) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await phrases
    }

    /// The entries of phrases, for audio that started at startedAt. Each
    /// sentence becomes a note at its first word's time. "mark start NAME"
    /// and "mark stop NAME" in a sentence become a mark at the time of the
    /// word "mark". NAME is the next word, in lower case. The words around
    /// a mark stay notes.
    static func entries(_ phrases: [[Word]], startedAt: Date) -> [JournalEntry] {
        var entries: [JournalEntry] = []
        func addNote(_ words: ArraySlice<Word>) {
            let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces.union([",", ";", ":"]))
            guard let first = words.first, text.contains(where: \.isLetter) else { return }
            entries.append(.note(text, time: startedAt.addingTimeInterval(first.start), source: .voice))
        }
        for sentence in phrases.flatMap(sentences) {
            let tokens = sentence.map { $0.text.lowercased().filter { $0.isLetter || $0.isNumber } }
            var rest = sentence.startIndex
            var index = rest
            while index + 2 < sentence.endIndex {
                guard tokens[index] == "mark", let edge = JournalMark.Edge(rawValue: tokens[index + 1]),
                    !tokens[index + 2].isEmpty
                else {
                    index += 1
                    continue
                }
                addNote(sentence[rest..<index])
                entries.append(
                    .mark(
                        edge, tokens[index + 2], time: startedAt.addingTimeInterval(sentence[index].start),
                        source: .voice))
                index += 3
                rest = index
            }
            addNote(sentence[rest...])
        }
        return entries
    }

    /// A phrase's sentences: each ends with a word that ends in a full
    /// stop, a question mark or an exclamation mark, or with the phrase.
    private static func sentences(_ phrase: [Word]) -> [[Word]] {
        var sentences: [[Word]] = [[]]
        for word in phrase {
            sentences[sentences.count - 1].append(word)
            if let last = word.text.trimmingCharacters(in: .whitespaces).last, ".?!".contains(last) {
                sentences.append([])
            }
        }
        return sentences.filter { !$0.isEmpty }
    }
}
