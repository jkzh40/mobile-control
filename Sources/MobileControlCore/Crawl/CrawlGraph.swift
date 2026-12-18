import Foundation
import MobileControlKit

/// An element a crawl acts on: a tap, or text typed into a field.
public struct CrawlTarget: Sendable, Equatable {
    public var selector: ElementSelector
    /// The text to type. Nil taps.
    public var text: String?

    public var command: Command {
        let query = ElementQuery(selector)
        guard let text else { return .tap(query) }
        return .type(query, text: text, clear: true)
    }

    public var name: String { "\(command.action) \(selector.description)" }
}

/// Which elements of a screen a crawl acts on.
///
/// It taps buttons, links, cells, tabs and menu items, and types into a
/// field a variable names by the field's identifier, label or placeholder.
/// It leaves alone:
/// 1. A control that changes a value, such as a switch or a slider, and a
///    field without a variable.
/// 2. An element whose label or identifier a deny pattern matches.
/// 3. An element that is disabled or whose centre is off the screen: the
///    crawl does not scroll.
/// 4. An element without an identifier or a label, or whose selector
///    matches several elements, since a plan cannot find it again. An
///    element without either that holds an interactive element, such as
///    an iPad sidebar's cell around its button, is not listed as skipped:
///    the element it holds is a target or is listed with its own reason.
/// 5. An element with the identifier, or without one the label, of an
///    earlier target, such as a cell's button.
/// 6. The navigation bar's back button, which the crawl returns by.
public struct CrawlRules: Sendable {
    /// Labels that delete data, end an account or a connection, cost money
    /// or call someone.
    public static let defaultDeny =
        #"\b(Delete|Remove|Erase|Reset|Sign Out|Log Out|Shut Down|Restart|Turn Off|Power Off|Unpair|Forget|Purchase|Buy|Subscribe|Pay|Call|Emergency)\b"#

    static let tapped: Set<String> = ["button", "link", "cell", "tab", "menuItem"]
    static let typed: Set<String> = ["textField", "secureTextField", "searchField", "textView"]
    static let backButton = "BackButton"

    /// The default pattern, then the one given, each matched ignoring case.
    public let deny: [String]
    public let variables: [String: String]

    public init(deny extra: String? = nil, variables: [String: String] = [:]) throws {
        deny = [Self.defaultDeny] + (extra.map { [$0] } ?? [])
        for pattern in deny {
            do {
                _ = try NSRegularExpression(pattern: pattern)
            } catch {
                throw MobileControlError.message("the deny pattern \(pattern) is not a regular expression")
            }
        }
        self.variables = variables
    }

    /// The targets of tree in its order, and why each other interactive
    /// element is left alone.
    public func targets(in tree: ElementNode) -> (targets: [CrawlTarget], skipped: [String]) {
        let screen = tree.frame
        // init compiled each pattern.
        let expressions = deny.map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }
        func denied(_ text: String) -> Bool {
            expressions.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        }
        let entries = CompactTree.entries(tree, filter: TreeFilter(interactiveOnly: true)).entries
        var targets: [CrawlTarget] = []
        var skipped: [(entry: Int, reason: String)] = []
        var unnamed: Set<Int> = []
        for (index, var entry) in entries.enumerated() {
            entry.ref = nil
            func skip(_ reason: String) { skipped.append((index, "\(entry.identity): \(reason)")) }
            guard entry.type != ElementTypeName.keyboard.rawValue, entry.identifier != Self.backButton else { continue }
            let typing = Self.typed.contains(entry.type)
            guard Self.tapped.contains(entry.type) || typing, let type = ElementTypeName(rawValue: entry.type) else {
                skip("changes a value")
                continue
            }
            if denied(entry.label) || denied(entry.identifier) {
                skip("denied")
                continue
            }
            let centre = Point(
                x: Double(entry.frame.x) + Double(entry.frame.width) / 2,
                y: Double(entry.frame.y) + Double(entry.frame.height) / 2)
            guard entry.enabled, screen.contains(centre) else {
                skip(entry.enabled ? "off the screen" : "disabled")
                continue
            }
            var text: String?
            if typing {
                text = [entry.identifier, entry.label, entry.placeholder ?? ""].lazy.compactMap { variables[$0] }.first
                guard text != nil else {
                    skip("no variable names it")
                    continue
                }
            }
            let selector =
                entry.identifier.isEmpty
                ? ElementSelector(type: type, label: entry.label)
                : ElementSelector(type: type, identifier: entry.identifier)
            guard selector.identifier != nil || !entry.label.isEmpty else {
                skip("no identifier or label")
                unnamed.insert(index)
                continue
            }
            if let earlier = targets.last(where: {
                $0.selector.identifier.map { $0 == entry.identifier } ?? ($0.selector.label == entry.label)
            }) {
                skip("repeats \(earlier.selector.description)")
                continue
            }
            let matches = Self.count(selector, in: tree)
            guard matches == 1 else {
                skip("\(matches) elements match \(selector.description)")
                continue
            }
            targets.append(CrawlTarget(selector: selector, text: text))
        }
        func holdsInteractive(_ index: Int) -> Bool {
            index + 1 < entries.count && entries[index + 1].depth > entries[index].depth
        }
        let listed = skipped.filter { !unnamed.contains($0.entry) || !holdsInteractive($0.entry) }
        return (targets, listed.map(\.reason))
    }

    private static func count(_ selector: ElementSelector, in node: ElementNode) -> Int {
        let own =
            node.type == selector.type.rawValue
                && (selector.identifier.map { $0 == node.identifier } ?? (selector.label == node.label)) ? 1 : 0
        return own + (node.children ?? []).reduce(0) { $0 + count(selector, in: $1) }
    }
}

/// The map a crawl writes: the screens it found, each once, and the edges
/// from a screen to what an action on it led to.
public struct CrawlGraph: Encodable, Sendable {
    public struct Screen: Encodable, Sendable {
        public var id: String
        /// The edges from the first screen to this one.
        public var depth: Int
        public var titles: [String]
        /// The edge that first led here. Nil for the first screen.
        public var via: Int?
        public var screenshot: String?
        /// The plan that launches the app and reaches the screen.
        public var plan: String?
        /// Whether a replay of the plan ended on this screen. Nil when
        /// the crawl did not replay it.
        public var planReaches: Bool?
        /// Apple's accessibility audit's issues, or its error.
        public var audit: [String]?
        /// The app's new log errors on the way here and while the crawl read the screen.
        public var logErrors: [LogLine]?
        public var targets: Int = 0
        /// The interactive elements the crawl left alone, with the reason.
        public var skipped: [String]?
        /// Targets the crawl did not act on, since it could not return to this screen.
        public var unreached: [String]?
    }

    public struct Edge: Encodable, Sendable {
        public enum Outcome: String, Encodable, Sendable {
            /// The app showed a screen, maybe the same one.
            case screen
            case crashed
            /// Another app or a system alert came to the front.
            case leftApp
            /// The action failed. to names the screen the app showed after it.
            case failed
        }

        public var from: String
        public var action: String
        public var target: String
        public var outcome: Outcome
        public var to: String?
        public var error: String?
        public var crash: CrashSummary?
        /// The app's new log errors after the action, folded, when it did
        /// not reach a new screen. A new screen holds them instead.
        public var logErrors: [LogLine]?
        /// The plan that replays the path to the crash.
        public var plan: String?

        public init(from: String, target: CrawlTarget, outcome: Outcome) {
            self.from = from
            action = target.command.action
            self.target = target.selector.description
            self.outcome = outcome
        }
    }

    public private(set) var screens: [Screen] = []
    public private(set) var edges: [Edge] = []
    private var fingerprints: [ScreenFingerprint] = []

    private enum CodingKeys: String, CodingKey { case screens, edges }

    public init() {}

    /// The index of the screen whose fingerprint matches, the earliest when
    /// several do.
    public func index(of fingerprint: ScreenFingerprint) -> Int? {
        fingerprints.firstIndex { $0.matches(fingerprint) }
    }

    /// Adds the first screen.
    public mutating func start(_ fingerprint: ScreenFingerprint) -> Int {
        precondition(screens.isEmpty, "a crawl starts once")
        return add(fingerprint, depth: 0, via: nil)
    }

    /// Adds edge, and the screen it reached when no known screen matches
    /// that one. Returns the edge's index, the screen's and whether the
    /// screen is new.
    @discardableResult
    public mutating func record(_ edge: Edge, reaching fingerprint: ScreenFingerprint?) -> (
        edge: Int, screen: Int?, added: Bool
    ) {
        let index = edges.count
        edges.append(edge)
        guard let fingerprint else { return (index, nil, false) }
        if let known = self.index(of: fingerprint) {
            edges[index].to = screens[known].id
            return (index, known, false)
        }
        guard let from = screens.firstIndex(where: { $0.id == edge.from }) else {
            preconditionFailure("an edge starts at a known screen")
        }
        let screen = add(fingerprint, depth: screens[from].depth + 1, via: index)
        edges[index].to = screens[screen].id
        return (index, screen, true)
    }

    /// The edges from the first screen to screen, in order.
    public func path(to screen: Int) -> [Int] {
        var path: [Int] = []
        var next = screens[screen].via
        while let edge = next {
            path.insert(edge, at: 0)
            next = screens.first { $0.id == edges[edge].from }?.via
        }
        return path
    }

    public mutating func update(screen index: Int, _ change: (inout Screen) -> Void) { change(&screens[index]) }

    public mutating func update(edge index: Int, _ change: (inout Edge) -> Void) { change(&edges[index]) }

    private mutating func add(_ fingerprint: ScreenFingerprint, depth: Int, via: Int?) -> Int {
        screens.append(Screen(id: "s\(screens.count + 1)", depth: depth, titles: fingerprint.titles, via: via))
        fingerprints.append(fingerprint)
        return screens.count - 1
    }
}
