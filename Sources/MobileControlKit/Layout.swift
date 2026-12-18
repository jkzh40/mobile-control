import Foundation

/// A check of the current screen for layout bugs: truncated text,
/// overlapping controls and controls that run off the screen. The elements
/// that ignore selects, and their descendants, are left out of every check.
public struct LayoutAssertion: Sendable, Equatable {
    public var ignore: [ElementSelector] = []
    /// How OCR reads the text that the truncation check compares with the
    /// labels. Only fast, languages and minimumTextHeight apply.
    public var reading = ScreenReading()
    /// Writes the screenshot with a box over each finding's elements.
    public var overlay = false

    public init() {}

    public func validate() throws {
        if ignore.contains(where: { $0.screen != nil }) {
            throw CommandError("an ignore selector finds elements, not text or an image")
        }
        try reading.validate()
    }
}

/// A layout bug that assertLayout found.
public struct LayoutFinding: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// OCR shows the element's text cut short by an ellipsis, or a
        /// text element's label clipped.
        case truncated
        /// Two interactive elements that scroll together intersect, and
        /// neither holds the other.
        case overlap
        /// An interactive element outside any scrolling element crosses an
        /// edge of the screen.
        case offScreen
    }

    public var kind: Kind
    /// The element, then for an overlap the element it overlaps.
    public var elements: [LayoutElement]
    /// What OCR read in a truncated element's frame.
    public var shown: String?
    /// The screen edges an element off the screen crosses.
    public var edges: [String]?

    public init(kind: Kind, elements: [LayoutElement], shown: String? = nil, edges: [String]? = nil) {
        self.kind = kind
        self.elements = elements
        self.shown = shown
        self.edges = edges
    }

    public var description: String {
        let names = elements.map(\.description)
        switch kind {
        case .truncated: return "\(names[0]) shows \"\(shown ?? "")\""
        case .overlap: return "\(names[0]) overlaps \(names[1])"
        case .offScreen: return "\(names[0]) crosses the screen's \(ListFormatter.and(edges ?? [])) edge"
        }
    }
}

/// An element a finding names.
public struct LayoutElement: Codable, Equatable, Sendable {
    public var ref: String?
    public var type: String
    public var label: String
    public var identifier: String?
    public var value: String?
    public var placeholder: String?
    /// In points.
    public var frame: Frame

    public init(_ node: ElementNode) {
        ref = node.ref
        type = node.type
        label = node.label
        identifier = node.identifier.isEmpty ? nil : node.identifier
        value = node.value?.isEmpty == false ? node.value : nil
        placeholder = node.placeholder?.isEmpty == false ? node.placeholder : nil
        frame = node.frame
    }

    /// As the element's line in a compact tree reads.
    public var description: String {
        var parts = [ref, type].compactMap { $0 }
        if !label.isEmpty { parts.append("\"\(label)\"") }
        if let identifier { parts.append("#\(identifier)") }
        if let value { parts.append("=\"\(value)\"") }
        if let placeholder { parts.append("placeholder=\"\(placeholder)\"") }
        parts.append(String(format: "@%g,%g,%gx%g", frame.x, frame.y, frame.width, frame.height))
        return parts.joined(separator: " ")
    }
}

/// What an assertLayout found, and how much it checked.
public struct LayoutReport: Codable, Equatable, Sendable {
    public var findings: [LayoutFinding]
    /// The text elements whose labels were compared with OCR.
    public var textsChecked: Int
    /// The interactive elements checked for overlaps and the screen's edges.
    public var elementsChecked: Int
    /// The screenshot with the findings' elements boxed, when asked for.
    public var overlay: String?

    public init(findings: [LayoutFinding], textsChecked: Int, elementsChecked: Int, overlay: String? = nil) {
        self.findings = findings
        self.textsChecked = textsChecked
        self.elementsChecked = elementsChecked
        self.overlay = overlay
    }

    /// Why the step fails, or nil without findings.
    public var failure: String? {
        guard !findings.isEmpty else { return nil }
        let shown = findings.prefix(Self.listedFindings).map { "- \($0.description)" }
        let more = findings.count > shown.count ? ["- and \(findings.count - shown.count) more in the output"] : []
        return (["\(findings.count) layout finding\(findings.count == 1 ? "" : "s"):"] + shown + more)
            .joined(separator: "\n")
    }

    /// The most findings an error lists. The output holds all.
    static let listedFindings = 10
}

/// The layout checks of one screen, from its tree in points and the text OCR
/// read on its upright screenshot, in pixels.
public enum LayoutChecks {
    /// The types whose elements scroll their contents: elements inside one
    /// pass under the elements outside it, and past the screen's edges.
    static let scrollingTypes: Set<String> = ["table", "collectionView", "scrollView", "webView", "textView"]
    /// A real truncation cuts at least a word. OCR can drop or merge a
    /// character, such as rn read as m, and still show the whole label.
    static let shownShareOfTruncated = 0.9
    /// The lowest similarity at which OCR's text is the start of the label.
    static let prefixSimilarity = 0.85

    /// The findings, truncations first, then overlaps, then elements off
    /// the screen, each in the tree's order. The screen is the root's frame.
    public static func check(
        _ tree: ElementNode, text: [MobileVisionElement], scale: Double, ignoring ignore: [ElementSelector] = []
    ) -> LayoutReport {
        let ignored = Set(ignore.flatMap { $0.matches(in: tree) }.compactMap(\.ref))
        let elements = checkedElements(tree, ignored: ignored)
        let screen = tree.frame
        let lines = text.filter { $0.kind == .text && $0.label?.isEmpty == false }.map { line in
            (
                text: line.label ?? "",
                frame: Frame(
                    x: line.frame.x / scale, y: line.frame.y / scale, width: line.frame.width / scale,
                    height: line.frame.height / scale)
            )
        }
        let texts = elements.filter {
            $0.node.type == ElementTypeName.staticText.rawValue && !$0.node.label.isEmpty
                && !$0.node.frame.isEmpty && screen.holds($0.node.frame)
        }
        var findings: [LayoutFinding] = []
        var truncated = Set<[Int]>()
        for line in lines {
            guard let element = ellipsized(line, among: elements), truncated.insert(element.path).inserted else {
                continue
            }
            findings.append(LayoutFinding(kind: .truncated, elements: [LayoutElement(element.node)], shown: line.text))
        }
        for element in texts where !truncated.contains(element.path) {
            let shown = lines.filter { element.node.frame.contains($0.frame.center) }
                .sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }.map(\.text)
                .joined(separator: " ")
            guard clips(label: element.node.label, shown: shown) else { continue }
            findings.append(LayoutFinding(kind: .truncated, elements: [LayoutElement(element.node)], shown: shown))
        }
        let controls = elements.filter {
            CompactTree.interactiveTypes.contains($0.node.type) && !$0.node.frame.isEmpty
        }
        for (index, control) in controls.enumerated() {
            for other in controls[(index + 1)...] where overlap(control, other) {
                findings.append(
                    LayoutFinding(kind: .overlap, elements: [LayoutElement(control.node), LayoutElement(other.node)]))
            }
        }
        for control in controls where control.scroller == nil {
            let edges = crossedEdges(of: control.node.frame, screen: screen)
            if !edges.isEmpty {
                findings.append(LayoutFinding(kind: .offScreen, elements: [LayoutElement(control.node)], edges: edges))
            }
        }
        return LayoutReport(findings: findings, textsChecked: texts.count, elementsChecked: controls.count)
    }

    /// An element the checks look at: its path of child indices from the
    /// root, and its nearest scrolling ancestor's.
    struct Checked {
        let node: ElementNode
        let path: [Int]
        let scroller: [Int]?
    }

    /// The elements below the root, in tree order, without the ignored ones,
    /// a keyboard and their descendants.
    static func checkedElements(_ tree: ElementNode, ignored: Set<String>) -> [Checked] {
        var checked: [Checked] = []
        func visit(_ node: ElementNode, path: [Int], scroller: [Int]?) {
            if let ref = node.ref, ignored.contains(ref) { return }
            if node.type == ElementTypeName.keyboard.rawValue { return }
            checked.append(Checked(node: node, path: path, scroller: scroller))
            let inner = scrollingTypes.contains(node.type) ? path : scroller
            for (index, child) in (node.children ?? []).enumerated() {
                visit(child, path: path + [index], scroller: inner)
            }
        }
        for (index, child) in (tree.children ?? []).enumerated() { visit(child, path: [index], scroller: nil) }
        return checked
    }

    /// The element whose text an OCR line that ends in an ellipsis cuts
    /// short: of the elements whose frames meet the line, the smallest with
    /// a label, value or placeholder that has a word starting with the
    /// line's last word, and that does not end in an ellipsis itself. OCR
    /// can read two elements' texts as one line, and a field can draw its
    /// placeholder past its frame, so the line's position alone does not
    /// name the element. Nil when no element's text continues the line.
    static func ellipsized(_ line: (text: String, frame: Frame), among elements: [Checked]) -> Checked? {
        guard let stem = beforeEllipsis(line.text),
            let last = stem.split(whereSeparator: \.isWhitespace).last.map({ comparable(String($0)) }), !last.isEmpty
        else { return nil }
        let candidates = elements.filter { element in
            guard element.node.frame.intersects(line.frame) else { return false }
            return texts(of: element.node).contains { text in
                text.split(whereSeparator: \.isWhitespace).contains { comparable(String($0)).hasPrefix(last) }
            }
        }
        guard let element = candidates.min(by: { $0.node.frame.area < $1.node.frame.area }) else { return nil }
        return texts(of: element.node).contains { beforeEllipsis($0) != nil } ? nil : element
    }

    static func texts(of node: ElementNode) -> [String] {
        [node.label, node.value ?? "", node.placeholder ?? ""].map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Whether OCR's text in a label's frame shows only the start of the
    /// label, as a clipped label does without an ellipsis. Text that is not
    /// the label's start is something else over the element, and an element
    /// that OCR reads nothing in cannot be judged.
    static func clips(label: String, shown: String) -> Bool {
        let (whole, seen) = (comparable(label), comparable(shown))
        guard !seen.isEmpty, Double(seen.count) <= Double(whole.count) * shownShareOfTruncated else { return false }
        return ElementSelector.similarity(seen, String(whole.prefix(seen.count))) >= prefixSimilarity
    }

    /// The text before an ellipsis that ends text, or nil without one. Signs
    /// after the ellipsis, such as a row's chevron that OCR reads as ›, still
    /// leave it at the end.
    static func beforeEllipsis(_ text: String) -> String? {
        guard
            let ellipsis = [text.range(of: "…", options: .backwards), text.range(of: "...", options: .backwards)]
                .compactMap({ $0 }).max(by: { $0.lowerBound < $1.lowerBound }),
            comparable(String(text[ellipsis.upperBound...])).isEmpty
        else { return nil }
        return String(text[..<ellipsis.lowerBound])
    }

    /// The letters and digits of text, lowercased and without diacritics, so
    /// that line breaks, hyphenation and OCR's punctuation do not count.
    static func comparable(_ text: String) -> String {
        String(
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars
                .filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }

    /// Whether two controls that scroll together intersect, neither holding
    /// the other. Controls in different scrolling elements, or one inside
    /// and one outside, pass under each other as the screen scrolls.
    static func overlap(_ a: Checked, _ b: Checked) -> Bool {
        guard a.scroller == b.scroller, !a.path.starts(with: b.path), !b.path.starts(with: a.path) else {
            return false
        }
        let (f, g) = (a.node.frame, b.node.frame)
        guard f.intersects(g) else { return false }
        return !f.holds(g) && !g.holds(f)
    }

    /// The edges of the screen that frame crosses. A frame wholly outside
    /// the screen crosses none: it belongs to a view off the screen, such as
    /// a hidden sidebar.
    static func crossedEdges(of frame: Frame, screen: Frame) -> [String] {
        guard frame.intersects(screen) else { return [] }
        var edges: [String] = []
        if frame.x < screen.x { edges.append("left") }
        if frame.maxX > screen.maxX { edges.append("right") }
        if frame.y < screen.y { edges.append("top") }
        if frame.maxY > screen.maxY { edges.append("bottom") }
        return edges
    }
}

extension Frame {
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }
    var area: Double { width * height }

    /// Whether other lies wholly inside this frame.
    func holds(_ other: Frame) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }

    /// Whether the frames share an area.
    func intersects(_ other: Frame) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

enum ListFormatter {
    /// The items as `a, b and c`.
    static func and(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}
