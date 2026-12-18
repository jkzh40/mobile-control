import Foundation

public struct TreeFilter: Codable, Sendable, Equatable {
    /// Only controls an agent can act on: buttons, fields, switches, cells.
    public var interactiveOnly: Bool
    /// The ref of the element whose subtree to show.
    public var root: String?
    /// The most lines to show.
    public var maxElements: Int?

    public init(interactiveOnly: Bool = false, root: String? = nil, maxElements: Int? = nil) {
        self.interactiveOnly = interactiveOnly
        self.root = root
        self.maxElements = maxElements
    }
}

/// An accessibility tree as text for an agent: one line per element worth
/// reading, indented one space per shown ancestor.
///
///     e12 button "Route Info" #flightNotesButton @77,79,93x28
///
/// The line holds the ref, the type, the label, `#` and the identifier, `=`
/// and the value, the frame in points, `disabled` or `selected`, and
/// `actions=` and the accessibility custom actions when the tree read them.
/// A value that holds a JSON object shows as compact JSON with sorted keys,
/// since apps write such keys in any order. An element shows when it has an
/// identifier, a label, a value or a placeholder, or takes input, and its
/// frame is not empty. Text that repeats its shown parent's label is left
/// out, and so are actions that repeat the shown parent's: a cell's children
/// report its actions as their own. A keyboard shows as one line.
public enum CompactTree {
    public static let interactiveTypes: Set<String> = [
        "button", "link", "textField", "secureTextField", "searchField", "textView", "switch", "toggle", "slider",
        "stepper", "segmentedControl", "picker", "pickerWheel", "datePicker", "cell", "tab", "menuItem", "checkBox",
        "radioButton", "keyboard",
    ]
    static let longestText = 80

    /// Whether entries show an activity indicator, which spins without
    /// changing the tree while the screen loads.
    public static func showsActivity(_ entries: [Entry]) -> Bool {
        entries.contains { $0.type == ElementTypeName.activityIndicator.rawValue }
    }

    /// One shown element: what its line says, kept apart so that two trees
    /// can be compared element by element.
    public struct Entry: Equatable, Sendable {
        public var ref: String?
        /// Shown ancestors.
        public var depth: Int
        public var type: String
        public var label: String
        public var identifier: String
        /// The shown value: compact JSON for a JSON object, else quoted
        /// flat text, whole.
        public var value: String?
        public var placeholder: String?
        public var frame: Box
        public var enabled: Bool
        public var selected: Bool
        /// The accessibility custom actions' names, empty when the line shows none.
        public var actions: [String] = []

        /// A frame in whole points.
        public struct Box: Equatable, Sendable {
            public var x, y, width, height: Int

            /// The part of both frames, or nil when they do not overlap.
            func intersection(_ other: Box) -> Box? {
                let left = max(x, other.x)
                let top = max(y, other.y)
                let right = min(x + width, other.x + other.width)
                let bottom = min(y + height, other.y + other.height)
                guard left < right, top < bottom else { return nil }
                return Box(x: left, y: top, width: right - left, height: bottom - top)
            }

            func holds(_ other: Box) -> Bool {
                x <= other.x && y <= other.y && other.x + other.width <= x + width
                    && other.y + other.height <= y + height
            }
        }

        /// The element's line, without indentation.
        public var line: String {
            var parts = [identity]
            if let value { parts.append("=" + display(value)) }
            if let placeholder { parts.append("placeholder=" + quoted(placeholder)) }
            parts.append("@" + Self.text(frame))
            if !enabled { parts.append("disabled") }
            if selected { parts.append("selected") }
            if !actions.isEmpty { parts.append("actions=" + CompactTree.actionList(actions)) }
            return parts.joined(separator: " ")
        }

        /// The ref, type, label and identifier: what names the element.
        public var identity: String {
            var parts: [String] = []
            if let ref { parts.append(ref) }
            parts.append(type)
            if !label.isEmpty { parts.append(quoted(label)) }
            if !identifier.isEmpty { parts.append("#" + identifier) }
            return parts.joined(separator: " ")
        }

        static func text(_ box: Box) -> String { "\(box.x),\(box.y),\(box.width)x\(box.height)" }
    }

    /// The shown elements, and how many more maxElements left out.
    public static func entries(_ tree: ElementNode, filter: TreeFilter = TreeFilter()) -> (
        entries: [Entry], omitted: Int
    ) {
        var entries: [Entry] = []
        let start: ElementNode?
        if let root = filter.root {
            start = find(root, in: tree)
        } else {
            start = tree
        }
        guard let start else { return ([], 0) }
        visit(start, depth: 0, parentLabel: nil, parentActions: nil, filter: filter, into: &entries)
        guard let limit = filter.maxElements, entries.count > limit else { return (entries, 0) }
        return (Array(entries.prefix(limit)), entries.count - limit)
    }

    /// The lines, and how many more lines maxElements left out.
    public static func render(_ tree: ElementNode, filter: TreeFilter = TreeFilter()) -> (
        lines: [String], omitted: Int
    ) {
        let (entries, omitted) = entries(tree, filter: filter)
        return (entries.map { String(repeating: " ", count: $0.depth) + $0.line }, omitted)
    }

    /// The lines joined, with a last line that counts what maxElements left out.
    public static func text(_ tree: ElementNode, filter: TreeFilter = TreeFilter()) -> String {
        let (lines, omitted) = render(tree, filter: filter)
        return (lines + (omitted > 0 ? ["… \(omitted) more elements"] : [])).joined(separator: "\n")
    }

    public static func find(_ ref: String, in tree: ElementNode) -> ElementNode? {
        if tree.ref == ref { return tree }
        for child in tree.children ?? [] {
            if let found = find(ref, in: child) { return found }
        }
        return nil
    }

    /// How after differs from before, element by element, keyed by ref.
    ///
    /// - added: the line of each element new in after.
    /// - removed: the identity of each element gone from after.
    /// - changed: an element in both whose attributes differ, as its identity
    ///   and each change, such as `e24 button "Flight" #flight: selected
    ///   false→true`. Three or more elements that only moved by the same
    ///   offset share one line, such as `moved 0,-200: e5 e6 e7`, as a scroll
    ///   moves them.
    ///
    /// Elements without refs compare by line. Without before, every element
    /// is new. Over limit lines, new elements keep at least half the room,
    /// and changed and removed ones a quarter each when they need it.
    ///
    /// When the action removed more than half of before's elements, or
    /// added more than half of after's, the changes are the new screen
    /// instead: after's lines on the screen, indented as a tree shows them,
    /// and the count of removed elements.
    public static func changes(from before: [Entry]?, to after: [Entry], settled: Bool, limit: Int)
        -> ScreenChanges
    {
        let comparison = compare(before, after)
        if comparison.removed.count * 2 > (before ?? []).count || comparison.added.count * 2 > after.count {
            let lines = onScreen(after).map { String(repeating: " ", count: $0.depth) + $0.line }
            return ScreenChanges(
                screen: Array(lines.prefix(limit)), removedCount: comparison.removed.count, settled: settled,
                omitted: lines.count > limit ? lines.count - limit : nil)
        }
        var moves: [Offset: [String]] = [:]
        var moveOrder: [Offset] = []
        for (previous, entry, _) in comparison.changed {
            if let ref = entry.ref, let offset = Self.offset(from: previous, to: entry) {
                if moves[offset] == nil { moveOrder.append(offset) }
                moves[offset, default: []].append(ref)
            }
        }
        let position = Dictionary(after.enumerated().compactMap { index, entry in entry.ref.map { ($0, index) } }) {
            first, _ in first
        }
        var grouped: Set<String> = []
        var changedLines: [String] = []
        for group in Self.mergingRounding(moveOrder.map { ($0, moves[$0]!) }) where group.refs.count >= 3 {
            let refs = group.refs.sorted { position[$0, default: 0] < position[$1, default: 0] }
            changedLines.append("moved \(group.offset.x),\(group.offset.y): " + refs.joined(separator: " "))
            grouped.formUnion(group.refs)
        }
        for (_, entry, differences) in comparison.changed where !grouped.contains(entry.ref ?? "") {
            changedLines.append(entry.identity + ": " + differences.joined(separator: ", "))
        }
        let removed =
            comparison.removed.filter { $0.ref != nil }.map(\.identity)
            + comparison.removed.filter { $0.ref == nil }.map(\.line)
        return limited(
            added: comparison.added.map(\.line), changed: changedLines, removed: removed, settled: settled,
            limit: limit)
    }

    /// What kept snapshots from settling: each element that changed from one
    /// snapshot to the next, as its identity and the attributes that
    /// changed, `added` or `removed`, most often changed first, and whether
    /// the last snapshot shows an activity indicator. Elements without refs
    /// pair by line, so a change to one shows as removed and added.
    public static func unsettled(_ snapshots: [[Entry]], limit: Int) -> ScreenChanges.Unsettled {
        var changes: [String: (identity: String, kinds: [String], count: Int, first: Int)] = [:]
        func note(_ entry: Entry, _ kinds: [String]) {
            let key = entry.ref ?? entry.line
            var change = changes[key] ?? (entry.identity, [], 0, changes.count)
            change.identity = entry.identity
            change.kinds += kinds.filter { !change.kinds.contains($0) }
            change.count += 1
            changes[key] = change
        }
        for (before, after) in zip(snapshots, snapshots.dropFirst()) {
            let comparison = compare(before, after)
            for entry in comparison.added { note(entry, ["added"]) }
            for entry in comparison.removed { note(entry, ["removed"]) }
            let old = Dictionary(before.compactMap { entry in entry.ref.map { ($0, entry) } }) { first, _ in first }
            for entry in after {
                guard let ref = entry.ref, let previous = old[ref], previous != entry else { continue }
                note(entry, attributes(from: previous, to: entry))
            }
        }
        let lines = changes.values.sorted { ($1.count, $0.first) < ($0.count, $1.first) }
            .map { $0.identity + ": " + $0.kinds.joined(separator: ", ") }
        return ScreenChanges.Unsettled(
            changing: Array(lines.prefix(limit)), omitted: lines.count > limit ? lines.count - limit : nil,
            activityIndicator: showsActivity(snapshots.last ?? []))
    }

    /// The names of the attributes that differ from before to after.
    private static func attributes(from before: Entry, to after: Entry) -> [String] {
        let checks: [(String, Bool)] = [
            ("type", before.type != after.type), ("label", before.label != after.label),
            ("identifier", before.identifier != after.identifier), ("value", before.value != after.value),
            ("placeholder", before.placeholder != after.placeholder), ("frame", before.frame != after.frame),
            ("enabled", before.enabled != after.enabled), ("selected", before.selected != after.selected),
            ("actions", before.actions != after.actions), ("depth", before.depth != after.depth),
        ]
        return checks.filter(\.1).map(\.0)
    }

    /// The entries that show on the screen: each meets the part of the
    /// first entry's frame, the tree's root, that its shown ancestors' frames
    /// leave visible. A list's rows scrolled out of the list are left out,
    /// and so are their texts, which XCTest can place inside the list.
    static func onScreen(_ entries: [Entry]) -> [Entry] {
        guard let screen = entries.first?.frame else { return [] }
        var shown: [Entry] = []
        var visible: [(depth: Int, area: Entry.Box?)] = []
        for entry in entries {
            while let last = visible.last, last.depth >= entry.depth { visible.removeLast() }
            let area = visible.isEmpty ? screen : visible[visible.count - 1].area
            let seen = area.flatMap { $0.intersection(entry.frame) }
            visible.append((entry.depth, seen))
            if seen != nil { shown.append(entry) }
        }
        return shown
    }

    /// The frames of the elements whose changes changes reports: new and
    /// removed elements, and changed ones where they were and where they are.
    /// keyboard holds the frames of a keyboard that showed or hid and of the
    /// new or removed elements that hold it, such as its input view.
    public static func changedFrames(from before: [Entry]?, to after: [Entry]) -> (
        frames: [Entry.Box], keyboard: [Entry.Box]
    ) {
        let comparison = compare(before, after)
        let comings = comparison.added + comparison.removed
        let keyboards = comings.filter { $0.type == ElementTypeName.keyboard.rawValue }.map(\.frame)
        let keyboard = comings.map(\.frame).filter { frame in keyboards.contains { frame.holds($0) } }
        return (
            comings.map(\.frame) + comparison.changed.flatMap { [$0.before.frame, $0.after.frame] }, keyboard
        )
    }

    /// after's elements against before's, keyed by ref. Elements without
    /// refs pair by line. removed lists the elements with refs first.
    private static func compare(_ before: [Entry]?, _ after: [Entry]) -> (
        added: [Entry], changed: [(before: Entry, after: Entry, differences: [String])], removed: [Entry]
    ) {
        let old = before ?? []
        let oldByRef = Dictionary(old.compactMap { entry in entry.ref.map { ($0, entry) } }) { first, _ in first }
        let newRefs = Set(after.compactMap(\.ref))
        var unpaired = old.filter { $0.ref == nil }
        var added: [Entry] = []
        var changed: [(before: Entry, after: Entry, differences: [String])] = []
        for entry in after {
            guard let ref = entry.ref else {
                if let at = unpaired.firstIndex(where: { $0.line == entry.line }) {
                    unpaired.remove(at: at)
                } else {
                    added.append(entry)
                }
                continue
            }
            guard let previous = oldByRef[ref] else {
                added.append(entry)
                continue
            }
            let differences = Self.differences(from: previous, to: entry)
            if !differences.isEmpty { changed.append((previous, entry, differences)) }
        }
        let removed = old.filter { entry in entry.ref.map { !newRefs.contains($0) } ?? false } + unpaired
        return (added, changed, removed)
    }

    /// The attribute changes from before to after, in line order. A frame
    /// changes when an edge or a side moves by more than frameTolerance points.
    public static func differences(from before: Entry, to after: Entry, frameTolerance: Int = 0) -> [String] {
        var differences: [String] = []
        if before.type != after.type { differences.append("type \(before.type)→\(after.type)") }
        if before.label != after.label { differences.append("label \(quoted(before.label))→\(quoted(after.label))") }
        if before.identifier != after.identifier {
            differences.append("#\(before.identifier)→#\(after.identifier)")
        }
        if before.value != after.value { differences += valueChanges(from: before.value, to: after.value) }
        if before.placeholder != after.placeholder {
            let quote = { (text: String?) in text.map { quoted($0) } ?? "none" }
            differences.append("placeholder \(quote(before.placeholder))→\(quote(after.placeholder))")
        }
        let frameMoved = [
            (before.frame.x, after.frame.x), (before.frame.y, after.frame.y),
            (before.frame.width, after.frame.width), (before.frame.height, after.frame.height),
        ].contains { abs($0 - $1) > frameTolerance }
        if frameMoved {
            differences.append("@\(Entry.text(before.frame))→\(Entry.text(after.frame))")
        }
        if before.enabled != after.enabled { differences.append(after.enabled ? "enabled" : "disabled") }
        if before.selected != after.selected { differences.append("selected \(before.selected)→\(after.selected)") }
        return differences
    }

    /// A value change as what differs: each changed key of two JSON objects,
    /// as `value.selected "false"→"true"`, or else the texts from shortly
    /// before where they part.
    private static func valueChanges(from before: String?, to after: String?) -> [String] {
        func object(_ value: String?) -> [String: Any]? {
            value.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        }
        func text(_ value: Any?) -> String {
            guard let value,
                let data = try? JSONSerialization.data(
                    withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
            else { return "none" }
            return shortened(String(decoding: data, as: UTF8.self), to: 40)
        }
        if let old = object(before), let new = object(after) {
            return Set(old.keys).union(new.keys).sorted().compactMap { key in
                text(old[key]) == text(new[key]) ? nil : "value.\(key) \(text(old[key]))→\(text(new[key]))"
            }
        }
        guard let before, let after else {
            let show = { (value: String?) in value.map { display($0, length: 40) } ?? "none" }
            return ["value \(show(before))→\(show(after))"]
        }
        let skip = max(0, zip(before, after).prefix { $0 == $1 }.count - 10)
        func tail(_ value: String) -> String {
            (skip > 0 ? "…" : "") + shortened(String(value.dropFirst(skip)), to: 40)
        }
        return ["value \(tail(before))→\(tail(after))"]
    }

    struct Offset: Hashable {
        var x, y: Int
    }

    /// The offset an element moved by, when moving is all it did.
    private static func offset(from before: Entry, to after: Entry) -> Offset? {
        var moved = after
        moved.frame = before.frame
        guard moved == before, before.frame.width == after.frame.width, before.frame.height == after.frame.height
        else { return nil }
        return Offset(x: after.frame.x - before.frame.x, y: after.frame.y - before.frame.y)
    }

    /// The groups of elements that moved together, largest first claiming
    /// groups within a point of their offset: frames round to whole points,
    /// so one scroll moves elements by offsets a point apart.
    private static func mergingRounding(_ groups: [(offset: Offset, refs: [String])]) -> [(
        offset: Offset, refs: [String]
    )] {
        var merged: [(offset: Offset, refs: [String])] = []
        for group in groups.sorted(by: { $0.refs.count > $1.refs.count }) {
            if let at = merged.firstIndex(where: {
                abs($0.offset.x - group.offset.x) <= 1 && abs($0.offset.y - group.offset.y) <= 1
            }) {
                merged[at].refs += group.refs
            } else {
                merged.append(group)
            }
        }
        return merged
    }

    private static func limited(added: [String], changed: [String], removed: [String], settled: Bool, limit: Int)
        -> ScreenChanges
    {
        let total = added.count + changed.count + removed.count
        guard total > limit else {
            return ScreenChanges(added: added, changed: changed, removed: removed, settled: settled)
        }
        let changedRoom = min(changed.count, limit / 4)
        let removedRoom = min(removed.count, limit / 4)
        let keptAdded = Array(added.prefix(limit - changedRoom - removedRoom))
        let keptChanged = Array(changed.prefix(limit - keptAdded.count - removedRoom))
        let keptRemoved = Array(removed.prefix(limit - keptAdded.count - keptChanged.count))
        return ScreenChanges(
            added: keptAdded, changed: keptChanged, removed: keptRemoved, settled: settled,
            omitted: total - keptAdded.count - keptChanged.count - keptRemoved.count)
    }

    private static func visit(
        _ node: ElementNode, depth: Int, parentLabel: String?, parentActions: [String]?, filter: TreeFilter,
        into entries: inout [Entry]
    ) {
        let shows = shows(node, parentLabel: parentLabel, filter: filter)
        if shows {
            var entry = entry(node, depth: depth)
            if node.actions == parentActions { entry.actions = [] }
            entries.append(entry)
        }
        guard node.type != "keyboard" else { return }
        for child in node.children ?? [] {
            visit(
                child, depth: shows ? depth + 1 : depth, parentLabel: shows ? node.label : parentLabel,
                parentActions: shows ? node.actions : parentActions, filter: filter, into: &entries)
        }
    }

    private static func shows(_ node: ElementNode, parentLabel: String?, filter: TreeFilter) -> Bool {
        guard node.frame.width > 0, node.frame.height > 0 else { return false }
        let interactive = interactiveTypes.contains(node.type)
        if filter.interactiveOnly { return interactive }
        let repeatsParent =
            node.identifier.isEmpty && !node.label.isEmpty && node.label == parentLabel
            && (node.type == "staticText" || node.type == "image")
        if repeatsParent { return false }
        return interactive || node.type == "application" || !node.identifier.isEmpty || !label(node).isEmpty
            || !(node.value ?? "").isEmpty || !(node.placeholder ?? "").isEmpty
    }

    /// The element's line, whether or not a tree would show it.
    public static func line(_ node: ElementNode) -> String { entry(node, depth: 0).line }

    static func entry(_ node: ElementNode, depth: Int) -> Entry {
        let label = label(node)
        var value: String?
        if let raw = node.value, !raw.isEmpty, raw != label { value = json(raw) ?? quoted(raw, shortening: false) }
        var placeholder: String?
        if (node.value ?? "").isEmpty, let text = node.placeholder, !text.isEmpty { placeholder = text }
        let frame = node.frame
        return Entry(
            ref: node.ref, depth: depth, type: node.type, label: label, identifier: node.identifier, value: value,
            placeholder: placeholder,
            frame: Entry.Box(
                x: number(frame.x), y: number(frame.y), width: number(frame.width), height: number(frame.height)),
            enabled: node.enabled, selected: node.selected, actions: node.actions ?? [])
    }

    /// Action names joined by commas, each quoted when it holds a space, a
    /// comma or a quote, as `Delete,Flag,"Show Details"`.
    public static func actionList(_ names: [String]) -> String {
        names.map { name in
            name.isEmpty || name.contains(where: { $0.isWhitespace || $0 == "," || $0 == "\"" })
                ? quoted(name, shortening: false) : name
        }.joined(separator: ",")
    }

    private static func label(_ node: ElementNode) -> String { node.label.isEmpty ? node.title : node.label }

    public static func quoted(_ text: String, shortening: Bool = true) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + (shortening ? shortened(flat) : flat) + "\""
    }

    /// text as compact JSON with sorted keys, when it holds a JSON object.
    static func json(_ text: String) -> String? {
        guard text.first == "{", let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
            object is [String: Any],
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// A value shortened to length, keeping the quotes of a text value.
    private static func display(_ value: String, length: Int = longestText) -> String {
        guard value.count > length, value.first == "\"", value.last == "\"" else { return shortened(value, to: length) }
        return "\"" + shortened(String(value.dropFirst().dropLast()), to: length - 2) + "\""
    }

    private static func shortened(_ text: String, to length: Int = longestText) -> String {
        text.count > length ? text.prefix(length - 1) + "…" : text
    }

    private static func number(_ value: Double) -> Int { Int(value.rounded()) }
}
