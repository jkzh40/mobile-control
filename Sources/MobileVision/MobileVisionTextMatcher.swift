import Foundation

public enum MobileVisionTextMatcher {
    public static func score(query: String, candidate: String) -> Double {
        let query = normalize(query)
        let candidate = normalize(candidate)
        guard !query.isEmpty, !candidate.isEmpty else { return 0 }

        if query == candidate { return 1 }
        let queryWords = query.split(separator: " ")
        let candidateWords = candidate.split(separator: " ")
        // Containment counts whole words, so that OCR noise such as "E•:", read
        // as "e", does not match every query with an e in it.
        if contains(candidateWords, queryWords) { return 0.92 }
        let part = contains(queryWords, candidateWords) ? 0.82 * Double(candidate.count) / Double(query.count) : 0

        let queryTokens = Set(queryWords.map(String.init))
        let candidateTokens = Set(candidateWords.map(String.init))
        let union = queryTokens.union(candidateTokens)
        let tokenScore =
            union.isEmpty ? 0 : Double(queryTokens.intersection(candidateTokens).count) / Double(union.count)

        let maximumLength = max(query.count, candidate.count)
        let editScore = maximumLength == 0 ? 0 : 1 - Double(levenshtein(query, candidate)) / Double(maximumLength)
        return max(part, tokenScore * 0.9, editScore * 0.8)
    }

    /// Whether words holds part as consecutive words.
    private static func contains(_ words: [Substring], _ part: [Substring]) -> Bool {
        guard part.count <= words.count else { return false }
        return (0...(words.count - part.count)).contains { start in
            words[start..<(start + part.count)].elementsEqual(part)
        }
    }

    static func normalize(_ input: String) -> String {
        input
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .reduce(into: "") { $0.append($1) }
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
    }

    private static func levenshtein(_ left: String, _ right: String) -> Int {
        let left = Array(left)
        let right = Array(right)
        var previous = Array(0...right.count)

        for (leftIndex, leftCharacter) in left.enumerated() {
            var current = [leftIndex + 1]
            current.reserveCapacity(right.count + 1)
            for (rightIndex, rightCharacter) in right.enumerated() {
                current.append(
                    min(
                        current[rightIndex] + 1, previous[rightIndex + 1] + 1,
                        previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)))
            }
            previous = current
        }
        return previous.last ?? left.count
    }
}
