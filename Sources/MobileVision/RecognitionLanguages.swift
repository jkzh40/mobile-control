import Foundation
@preconcurrency import Vision

extension MobileVisionAnalyzer {
    /// The OCR languages for an app in locale: Vision's accurate language for
    /// the locale's language, then English, which an app keeps in strings
    /// it does not translate. Empty for English, and for a language Vision
    /// does not read, which leaves Vision's default.
    public static func recognitionLanguages(forLocale locale: String) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return recognitionLanguages(forLocale: locale, supported: try request.supportedRecognitionLanguages())
    }

    /// supported lists Vision's languages as language-region or
    /// language-script. The locale's own region or script picks among
    /// several of its language, else the first listed.
    static func recognitionLanguages(forLocale locale: String, supported: [String]) -> [String] {
        let language = Locale(identifier: locale).language
        guard let code = language.languageCode?.identifier, code != "en" else { return [] }
        let candidates = supported.filter { $0.split(separator: "-").first.map(String.init) == code }
        let preferred = [language.region?.identifier, language.script?.identifier].compactMap { $0 }
            .map { "\(code)-\($0)" }
        guard let chosen = candidates.first(where: preferred.contains) ?? candidates.first else { return [] }
        return [chosen, "en-US"]
    }
}
