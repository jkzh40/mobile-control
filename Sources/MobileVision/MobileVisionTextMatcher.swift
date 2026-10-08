import Foundation

public enum MobileVisionTextMatcher {
    public static func score(query: String, candidate: String) -> Double {
        let query = normalize(query)
        let candidate = normalize(candidate)
        guard !query.isEmpty, !candidate.isEmpty else { return 0 }

        if query == candidate { return 1 }
        if candidate.contains(query) { return 0.92 }
        if query.contains(candidate) { return 0.82 }

        let queryTokens = Set(query.split(separator: " ").map(String.init))
        let candidateTokens = Set(candidate.split(separator: " ").map(String.init))
        let union = queryTokens.union(candidateTokens)
        let tokenScore =
            union.isEmpty
            ? 0
            : Double(queryTokens.intersection(candidateTokens).count) / Double(union.count)

        let maximumLength = max(query.count, candidate.count)
        let editScore =
            maximumLength == 0
            ? 0
            : 1 - Double(levenshtein(query, candidate)) / Double(maximumLength)
        return max(tokenScore * 0.9, editScore * 0.8)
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
                        current[rightIndex] + 1,
                        previous[rightIndex + 1] + 1,
                        previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)
                    )
                )
            }
            previous = current
        }
        return previous.last ?? left.count
    }
}
