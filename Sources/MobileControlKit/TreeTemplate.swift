import Foundation

/// A constraint on a screen's structure, written as compact tree lines
/// without refs and frames:
///
///     application "Settings"
///      button "General"
///      cell /Wi-?Fi/ ="On"
///
/// A line holds the type, the label, `#` and the identifier, `=` and the
/// value, `disabled` and `selected`, each optional. A label or a value
/// between slashes is a regular expression that the text holds. A line more
/// indented than the line before it is that line's child. A line matches an
/// element after its previous sibling's element and outside that element's
/// subtree, among the descendants of its parent's element. Elements the
/// template leaves out are allowed.
public struct TreeTemplate: Sendable, Equatable {
    public enum Text: Sendable, Equatable {
        case exact(String)
        /// A regular expression the text holds somewhere.
        case pattern(String)
    }

    public struct Line: Sendable, Equatable {
        /// The line's number in the template's text, from 1.
        public var number: Int
        /// The line as written, without its indentation.
        public var text: String
        /// The index in lines of the line's parent.
        public var parent: Int?
        public var type: String?
        public var label: Text?
        public var identifier: String?
        public var value: Text?
        public var disabled = false
        public var selected = false

        /// A selector by the line's exact identifier and label, whose
        /// nearby elements a failure reports.
        public var nearbySelector: ElementSelector? {
            var selector = ElementSelector(identifier: identifier)
            if case .exact(let label) = label { selector.label = label }
            return selector.identifier == nil && selector.label == nil ? nil : selector
        }
    }

    /// The template's text as written.
    public let text: String
    /// The lines with fields, in the text's order: a parent before its children.
    public let lines: [Line]

    public init(_ text: String) throws {
        self.text = text
        var lines: [Line] = []
        var indents: [Int] = []
        for (offset, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let number = offset + 1
            let indent = raw.prefix { $0 == " " }.count
            let content = raw.dropFirst(indent).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { continue }
            if raw.dropFirst(indent).first == "\t" {
                throw CommandError("template line \(number) is indented with a tab: indent with spaces")
            }
            let parent = indents.indices.last { indents[$0] < indent }
            var line = try Self.parse(content, number: number)
            line.parent = parent
            lines.append(line)
            indents.append(indent)
        }
        guard !lines.isEmpty else { throw CommandError("the template has no line") }
        self.lines = lines
    }

    /// The first line, in the text's order, that no element of tree matches
    /// once the lines before it match. Nil when the whole template matches.
    public func firstUnmatchedLine(in tree: ElementNode) -> Line? {
        firstUnmatchedLine(in: CompactTree.entries(tree).entries)
    }

    /// Matching is monotone in the lines kept: when the first count lines
    /// match, so do fewer. So a binary search finds the first that fails.
    public func firstUnmatchedLine(in entries: [CompactTree.Entry]) -> Line? {
        let matcher = Matcher(template: self, entries: entries)
        guard !matcher.matches(lineCount: lines.count) else { return nil }
        var low = 1
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if matcher.matches(lineCount: middle) { low = middle + 1 } else { high = middle }
        }
        return lines[low - 1]
    }

    /// The tree's lines in template form: the compact tree's lines without
    /// refs, frames, placeholders and actions, and with whole texts.
    public static func text(_ tree: ElementNode, filter: TreeFilter = TreeFilter()) -> String {
        CompactTree.entries(tree, filter: filter).entries.map { String(repeating: " ", count: $0.depth) + line($0) }
            .joined(separator: "\n")
    }

    static func line(_ entry: CompactTree.Entry) -> String {
        var parts = [entry.type]
        let label = flat(entry.label)
        if !label.isEmpty { parts.append(quoted(label)) }
        if !entry.identifier.isEmpty {
            let bare = !entry.identifier.contains { $0.isWhitespace || $0 == "\"" || $0 == "\\" }
            parts.append("#" + (bare ? entry.identifier : quoted(entry.identifier)))
        }
        if let value = entry.value { parts.append("=" + (value.first == "{" ? value : quoted(text(ofValue: value)))) }
        if !entry.enabled { parts.append("disabled") }
        if entry.selected { parts.append("selected") }
        return parts.joined(separator: " ")
    }

    /// An entry's value as a template compares it: the text of a quoted
    /// value, or compact JSON.
    static func text(ofValue value: String) -> String {
        guard value.first == "\"", value.count >= 2 else { return value }
        // CompactTree.quoted escapes each quote and nothing else.
        return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
    }

    static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func parse(_ content: String, number: Int) throws -> Line {
        var line = Line(number: number, text: content)
        var scanner = Scanner(Array(content), number: number)
        func once<T>(_ field: inout T?, _ value: T, _ name: String) throws {
            guard field == nil else { throw CommandError("template line \(number) has two \(name)s") }
            field = value
        }
        while let first = scanner.skippingSpaces() {
            switch first {
            case "\"": try once(&line.label, .exact(try scanner.quoted()), "label")
            case "/": try once(&line.label, .pattern(try scanner.pattern()), "label")
            case "#":
                scanner.advance()
                let identifier = scanner.peek == "\"" ? try scanner.quoted() : scanner.word()
                guard !identifier.isEmpty else { throw CommandError("template line \(number) has an empty #") }
                try once(&line.identifier, identifier, "identifier")
            case "=":
                scanner.advance()
                let value: Text
                switch scanner.peek {
                case "\"": value = .exact(try scanner.quoted())
                case "/": value = .pattern(try scanner.pattern())
                case "{": value = .exact(try scanner.object())
                default:
                    let word = scanner.word()
                    guard !word.isEmpty else { throw CommandError("template line \(number) has an empty =") }
                    value = .exact(word)
                }
                try once(&line.value, value, "value")
            case "@": throw CommandError("template line \(number) has a frame, which a template leaves out")
            default:
                let word = scanner.word()
                switch word {
                case "disabled": line.disabled = true
                case "selected": line.selected = true
                case _ where word.wholeMatch(of: #/e[0-9]+/#) != nil:
                    throw CommandError("template line \(number) has the ref \(word), which a template leaves out")
                case _ where word.allSatisfy({ $0.isLetter || $0.isNumber }):
                    try once(&line.type, word, "type")
                default:
                    throw CommandError(
                        """
                        template line \(number) has \(word): a line holds a type, "label" or /label/, #identifier, \
                        ="value" or =/value/, disabled and selected
                        """)
                }
            }
        }
        return line
    }

    private struct Scanner {
        let characters: [Character]
        let number: Int
        var position = 0

        init(_ characters: [Character], number: Int) {
            self.characters = characters
            self.number = number
        }

        var peek: Character? { position < characters.count ? characters[position] : nil }

        mutating func advance() { position += 1 }

        mutating func skippingSpaces() -> Character? {
            while let character = peek, character.isWhitespace { advance() }
            return peek
        }

        mutating func word() -> String {
            let start = position
            while let character = peek, !character.isWhitespace { advance() }
            return String(characters[start..<position])
        }

        /// A quoted text, in which a backslash keeps the next character.
        mutating func quoted() throws -> String {
            advance()
            var text = ""
            while let character = peek {
                advance()
                switch character {
                case "\"": return text
                case "\\":
                    guard let escaped = peek else { break }
                    text.append(escaped)
                    advance()
                default: text.append(character)
                }
            }
            throw CommandError("template line \(number) has a quote without its end")
        }

        /// A regular expression between slashes, in which \/ is a slash.
        mutating func pattern() throws -> String {
            advance()
            var pattern = ""
            while let character = peek {
                advance()
                if character == "/" {
                    do {
                        _ = try NSRegularExpression(pattern: pattern)
                    } catch {
                        throw CommandError("template line \(number): /\(pattern)/ is not a regular expression")
                    }
                    return pattern
                }
                if character == "\\", peek == "/" {
                    pattern.append("/")
                    advance()
                } else {
                    pattern.append(character)
                    if character == "\\", let escaped = peek {
                        pattern.append(escaped)
                        advance()
                    }
                }
            }
            throw CommandError("template line \(number) has a / without its end")
        }

        /// A JSON object, as compact JSON with sorted keys, as the tree shows it.
        mutating func object() throws -> String {
            let start = position
            var depth = 0
            var inString = false
            while let character = peek {
                advance()
                if inString {
                    if character == "\\" {
                        advance()
                    } else if character == "\"" {
                        inString = false
                    }
                    continue
                }
                switch character {
                case "\"": inString = true
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 {
                        let text = String(characters[start..<position])
                        guard let json = CompactTree.json(text) else {
                            throw CommandError("template line \(number): \(text) is not a JSON object")
                        }
                        return json
                    }
                default: break
                }
            }
            throw CommandError("template line \(number) has a { without its end")
        }
    }
}

/// Where an assertTree step's template comes from.
public enum TreeTemplateSource: Sendable, Equatable {
    case template(TreeTemplate)
    /// A file that the Mac reads when the run starts, so that the journal
    /// keeps the step as written.
    case path(String)
}

/// Matches a template's first lines against a tree's entries, remembering
/// the attempts that failed so that each is tried once.
private final class Matcher {
    let template: TreeTemplate
    let entries: [CompactTree.Entry]
    /// The index after each entry's subtree.
    let ends: [Int]
    var expressions: [String: NSRegularExpression] = [:]

    struct Attempt: Hashable {
        var line, start, end: Int
    }

    var lineCount = 0
    var children: [[Int]] = []
    var roots: [Int] = []
    var failed: Set<Attempt> = []

    init(template: TreeTemplate, entries: [CompactTree.Entry]) {
        self.template = template
        self.entries = entries
        var ends = Array(repeating: entries.count, count: entries.count)
        var open: [Int] = []
        for (index, entry) in entries.enumerated() {
            while let last = open.last, entries[last].depth >= entry.depth {
                ends[last] = index
                open.removeLast()
            }
            open.append(index)
        }
        self.ends = ends
    }

    func matches(lineCount: Int) -> Bool {
        self.lineCount = lineCount
        children = Array(repeating: [], count: lineCount)
        roots = []
        failed = []
        for (index, line) in template.lines.prefix(lineCount).enumerated() {
            if let parent = line.parent { children[parent].append(index) } else { roots.append(index) }
        }
        return matches(roots, from: 0, start: 0, end: entries.count)
    }

    /// Whether siblings[from...] match elements in order within start..<end.
    private func matches(_ siblings: [Int], from position: Int, start: Int, end: Int) -> Bool {
        guard position < siblings.count else { return true }
        let line = siblings[position]
        let attempt = Attempt(line: line, start: start, end: end)
        guard !failed.contains(attempt) else { return false }
        var index = start
        while index < end {
            if accepts(template.lines[line], entries[index]),
                matches(children[line], from: 0, start: index + 1, end: ends[index]),
                matches(siblings, from: position + 1, start: ends[index], end: end)
            {
                return true
            }
            index += 1
        }
        failed.insert(attempt)
        return false
    }

    private func accepts(_ line: TreeTemplate.Line, _ entry: CompactTree.Entry) -> Bool {
        if let type = line.type, type != entry.type { return false }
        if let identifier = line.identifier, identifier != entry.identifier { return false }
        if line.disabled, entry.enabled { return false }
        if line.selected, !entry.selected { return false }
        if let label = line.label, !holds(TreeTemplate.flat(entry.label), label) { return false }
        if let value = line.value {
            guard let shown = entry.value, holds(TreeTemplate.text(ofValue: shown), value) else { return false }
        }
        return true
    }

    private func holds(_ text: String, _ expected: TreeTemplate.Text) -> Bool {
        switch expected {
        case .exact(let exact): return text == exact
        case .pattern(let pattern):
            // The template's parse compiled each pattern.
            let expression = expressions[pattern] ?? (try! NSRegularExpression(pattern: pattern))
            expressions[pattern] = expression
            return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}
