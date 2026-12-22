import Foundation

/// An element's attributes when a command found it. hittable is nil when
/// the element came from a snapshot, which does not test it.
public struct ElementSnapshot: Codable, Sendable, Equatable {
    public var exists: Bool
    public var hittable: Bool?
    /// The element's ref, when it came from a snapshot.
    public var ref: String?
    public var type: String?
    public var identifier: String?
    public var label: String?
    public var value: String?
    public var enabled: Bool?
    public var selected: Bool?
    public var frame: Frame?

    public init(
        exists: Bool, hittable: Bool?, type: String? = nil, identifier: String? = nil, label: String? = nil,
        value: String? = nil, enabled: Bool? = nil, selected: Bool? = nil, frame: Frame? = nil, ref: String? = nil
    ) {
        self.exists = exists
        self.hittable = hittable
        self.ref = ref
        self.type = type
        self.identifier = identifier
        self.label = label
        self.value = value
        self.enabled = enabled
        self.selected = selected
        self.frame = frame
    }
}

/// One node of an accessibility tree. children is nil below the depth limit.
/// ref names the element for later commands in the session: it stays the
/// same while the element keeps its place, type, identifier and label.
public struct ElementNode: Codable, Sendable, Equatable {
    public var ref: String?
    public var type: String
    public var identifier: String
    public var label: String
    public var title: String
    public var value: String?
    public var placeholder: String?
    public var enabled: Bool
    public var selected: Bool
    public var frame: Frame
    /// The names of the element's accessibility custom actions, which
    /// accessibilityAction performs. Nil when the tree did not read them or
    /// the element has none.
    public var actions: [String]?
    public var children: [ElementNode]?

    public init(
        type: String, identifier: String, label: String, title: String, value: String?, placeholder: String?,
        enabled: Bool, selected: Bool, frame: Frame, actions: [String]? = nil, children: [ElementNode]?,
        ref: String? = nil
    ) {
        self.ref = ref
        self.type = type
        self.identifier = identifier
        self.label = label
        self.title = title
        self.value = value
        self.placeholder = placeholder
        self.enabled = enabled
        self.selected = selected
        self.frame = frame
        self.actions = actions
        self.children = children
    }
}

extension ElementNode {
    /// The path from this element down to the smallest element whose frame
    /// contains point. Of equal sizes the one listed last wins, since it
    /// draws on top. Empty when no frame contains point. Each element comes
    /// without its children.
    ///
    /// The smallest frame, not the last sibling: SwiftUI lists transparent
    /// containers the size of the window, such as a toolbar's, after the
    /// content they cover. An element under an overlay that has no smaller
    /// child of its own can still win.
    public func path(to point: Point) -> [ElementNode] {
        var best: (area: Double, path: [ElementNode])?
        func visit(_ node: ElementNode, _ ancestors: [ElementNode]) {
            guard node.frame.contains(point) else { return }
            var bare = node
            bare.children = nil
            let path = ancestors + [bare]
            let area = node.frame.width * node.frame.height
            if area <= best?.area ?? .infinity { best = (area, path) }
            for child in node.children ?? [] { visit(child, path) }
        }
        visit(self, [])
        return best?.path ?? []
    }
}

extension ElementNode {
    /// This element and each one down the child indices of path. Nil when an
    /// index leaves the tree.
    public func nodes(along path: [Int]) -> [ElementNode]? {
        var current = self
        var nodes = [self]
        for index in path {
            guard let children = current.children, children.indices.contains(index) else { return nil }
            current = children[index]
            nodes.append(current)
        }
        return nodes
    }

    /// The child indices from this element down to the first element equal
    /// to target, in tree order. Nil when the tree does not hold it.
    public func indexPath(to target: ElementNode) -> [Int]? {
        if self == target { return [] }
        for (index, child) in (children ?? []).enumerated() {
            if let path = child.indexPath(to: target) { return [index] + path }
        }
        return nil
    }

    /// The tree with the element at path, child indices from this element,
    /// replaced by node.
    public func replacing(at path: [Int], with node: ElementNode) -> ElementNode {
        guard let index = path.first else { return node }
        var copy = self
        copy.children?[index] = children![index].replacing(at: Array(path.dropFirst()), with: node)
        return copy
    }

    /// This element with the attributes fresh reads now, keeping its ref and
    /// children. Nil when fresh has another type, identifier or label: the
    /// accessibility element now stands for something else, as a reused
    /// table cell does.
    public func reread(as fresh: ElementNode) -> ElementNode? {
        guard fresh.type == type, fresh.identifier == identifier, fresh.label == label else { return nil }
        var node = fresh
        node.ref = ref
        node.children = children
        return node
    }
}

extension ElementNode {
    /// The keyboard whose frame holds point, when target is not one of its
    /// own elements. A tap there lands on a key instead of target.
    public func keyboard(covering point: Point, apartFrom target: ElementNode) -> ElementNode? {
        if type == ElementTypeName.keyboard.rawValue {
            return frame.contains(point) && !holds(target) ? self : nil
        }
        return children?.lazy.compactMap { $0.keyboard(covering: point, apartFrom: target) }.first
    }

    /// The label of the iPad keyboard's key that hides it. XCTest's private
    /// dismissKeyboard finds the key by the same label.
    public static let hideKeyboardLabel = "Hide keyboard"

    /// The first keyboard in the tree.
    public var keyboard: ElementNode? {
        type == ElementTypeName.keyboard.rawValue ? self : children?.lazy.compactMap(\.keyboard).first
    }

    /// This keyboard's key that hides it. An iPhone keyboard has none.
    public var hideKey: ElementNode? { keys.first { $0.label == Self.hideKeyboardLabel } }

    /// This keyboard's keys named by a word, such as return or shift, which
    /// a step could press instead of its hide key. Letters are left out, and
    /// so are keys without a size, such as the iPhone's padding keys.
    public var namedKeys: [ElementNode] {
        keys.filter { $0.label.count > 1 && $0.frame.width > 0 && $0.frame.height > 0 }
    }

    private var keys: [ElementNode] {
        let types: Set<String> = [ElementTypeName.key.rawValue, ElementTypeName.button.rawValue]
        let own = types.contains(type) ? [self] : []
        return own + (children ?? []).flatMap(\.keys)
    }

    private func holds(_ node: ElementNode) -> Bool {
        self == node || (children ?? []).contains { $0.holds(node) }
    }

    /// What keeps a tap at this element's centre from reaching it. hit holds
    /// the nodes from the tree's root down to the nearest one the hit test
    /// found at the centre. A container below the window, such as a search
    /// field over its magnifier, answers the hit test for its children, so a
    /// hit on such an ancestor reaches the element.
    public func tapObstacle(hit: [ElementNode]) -> TapObstacle? {
        guard enabled else { return .disabled }
        guard let nearest = hit.last, !isReached(by: hit) else { return nil }
        return .covered(nearest)
    }

    /// Whether a tap whose hit test found hit, as in tapObstacle, lands on
    /// this element, enabled or not.
    public func isReached(by hit: [ElementNode]) -> Bool {
        guard let nearest = hit.last else { return true }
        if hit.contains(self) { return true }
        return hit.count > 1 && nearest.type != ElementTypeName.window.rawValue && nearest.holds(self)
    }
}

public enum TapObstacle: Equatable, Sendable {
    case disabled
    /// The element nearest the hit that the tree holds.
    case covered(ElementNode)
}

extension ElementNode {
    /// The most controls an unchanged tap's hint lists.
    public static let hintControls = 5

    /// The element a tap, doubleTap or press on this element acts on: the
    /// one switch among a switch's descendants, or else this element. A
    /// Settings switch row is a switch that holds its toggle, and a tap at
    /// the row's centre leaves the toggle as it was.
    public var tapTarget: ElementNode {
        guard type == ElementTypeName.switch.rawValue else { return self }
        let switches = descendants.filter { $0.type == ElementTypeName.switch.rawValue }
        return switches.count == 1 ? switches[0] : self
    }

    /// For a tap on this element that changed nothing: the enabled controls
    /// inside it as tree lines, at most hintControls, which may be what the
    /// tap meant to reach. Nil when it holds none. A control another one's
    /// tap acts on, such as a Settings row's toggle, is left out.
    public var unchangedTapHint: String? {
        let enabled = descendants.filter {
            CompactTree.interactiveTypes.contains($0.type) && $0.type != ElementTypeName.keyboard.rawValue
                && $0.enabled && !$0.frame.isEmpty
        }
        let redirected = enabled.compactMap { $0.tapTarget == $0 ? nil : $0.tapTarget }
        let controls = enabled.filter { !redirected.contains($0) }
        guard !controls.isEmpty else { return nil }
        let name = [ref, type].compactMap { $0 }.joined(separator: " ")
        return "nothing changed. \(name) holds enabled controls that may take the tap: "
            + Self.lines(controls, atMost: Self.hintControls)
    }

    /// The most elements a covered tap's error lists.
    public static let coverContents = 8

    /// The texts and buttons this element holds, in tree order: what a
    /// dialog that covers a tap says and offers.
    public var heldTextsAndButtons: [ElementNode] { (children ?? []).flatMap(\.textsAndButtons) }

    /// The texts and buttons of this tree whose centres lie inside frame, in
    /// tree order: what may show in front of a cover that holds none, such
    /// as a transparent backdrop the app lists beside its dialog.
    public func textsAndButtons(inside frame: Frame) -> [ElementNode] {
        textsAndButtons.filter { frame.contains($0.frame.center) }
    }

    /// For a tap's error: the elements that show on its cover, as tree lines,
    /// at most coverContents, and how many more. Nil when there are none.
    /// held tells whether the cover holds them or they lie in front of it.
    public static func coverHint(_ elements: [ElementNode], held: Bool) -> String? {
        guard !elements.isEmpty else { return nil }
        return (held ? "It holds: " : "In front of it: ") + lines(elements, atMost: coverContents)
    }

    /// This element and its descendants that are texts or buttons, without
    /// the texts inside a button, which repeat its label.
    private var textsAndButtons: [ElementNode] {
        guard type != ElementTypeName.button.rawValue else { return isTextOrButton ? [self] : [] }
        return (isTextOrButton ? [self] : []) + (children ?? []).flatMap(\.textsAndButtons)
    }

    /// Tree lines joined by semicolons, at most limit, and how many more.
    private static func lines(_ elements: [ElementNode], atMost limit: Int) -> String {
        let more = elements.count - limit
        return elements.prefix(limit).map(CompactTree.line).joined(separator: "; ")
            + (more > 0 ? "; and \(more) more" : "")
    }

    private var isTextOrButton: Bool {
        guard !frame.isEmpty else { return false }
        switch type {
        case ElementTypeName.staticText.rawValue: return !label.isEmpty
        case ElementTypeName.button.rawValue: return !label.isEmpty || !identifier.isEmpty
        default: return false
        }
    }

    private var descendants: [ElementNode] {
        (children ?? []).flatMap { [$0] + $0.descendants }
    }
}

extension Frame {
    public var center: Point { Point(x: x + width / 2, y: y + height / 2) }

    /// Whether point lies inside. An empty frame contains nothing.
    public func contains(_ point: Point) -> Bool {
        width > 0 && height > 0 && point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
    }
}

/// A file a command produced. The runner sends its bytes. The CLI writes them
/// to path and drops the bytes from what it reports. A screenshot's scale is
/// its pixels per point.
public struct Artifact: Codable, Sendable, Equatable {
    public var fileExtension: String
    public var data: Data?
    public var path: String?
    public var scale: Double?

    public init(fileExtension: String, data: Data? = nil, path: String? = nil, scale: Double? = nil) {
        self.fileExtension = fileExtension
        self.data = data
        self.path = path
        self.scale = scale
    }
}

public enum Output: Codable, Sendable, Equatable {
    case element(ElementSnapshot)
    case tree(ElementNode)
    /// A tree as compact text, one line per element, which the Mac renders
    /// from a tree for an agent.
    case compactTree(String)
    /// What see, find or waitScreen read, as compact text, which the Mac
    /// renders from the full output for an agent. See CompactVision.
    case compactReading(String)
    case artifact(Artifact)
    case gesture(fingers: Int, seconds: Double)
    /// The elements at a point, outermost first. hittable is the deepest
    /// one's, when the runner could find it again by identifier or label.
    case elementsAt([ElementNode], hittable: Bool?)
    /// How long the screen took to hold still.
    case stable(seconds: Double)
    /// What see read. overlay is the path of the screenshot with boxes.
    case seen(MobileVisionResult, overlay: String?)
    case found(MobileVisionFindResult, overlay: String?)
    case compared(RegionComparison, overlay: String?)
    case screenCompared(BaselineComparison)
    case layout(LayoutReport)
    case scene(ScreenScene)
    /// How many elements an assert's selector matched, and the one it names.
    case asserted(count: Int, element: ElementSnapshot?)
    /// Text a step read, such as the clipboard's. After openURL, the names
    /// of the apps in front, one per line, with SpringBoard only when no
    /// other app is in front.
    case text(String)

    /// SpringBoard's name among the apps in front after openURL.
    public static let springBoardName = "SpringBoard"

    enum Key: String, CodingKey {
        case kind, element, tree, text, artifact, fingers, seconds, elements, hittable
        case seen, found, compared, screenCompared, layout, scene, overlay, count
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "element": self = .element(try c.decode(ElementSnapshot.self, forKey: .element))
        case "tree": self = .tree(try c.decode(ElementNode.self, forKey: .tree))
        case "compactTree": self = .compactTree(try c.decode(String.self, forKey: .text))
        case "compactReading": self = .compactReading(try c.decode(String.self, forKey: .text))
        case "artifact": self = .artifact(try c.decode(Artifact.self, forKey: .artifact))
        case "gesture":
            self = .gesture(
                fingers: try c.decode(Int.self, forKey: .fingers), seconds: try c.decode(Double.self, forKey: .seconds))
        case "elementsAt":
            self = .elementsAt(
                try c.decode([ElementNode].self, forKey: .elements),
                hittable: try c.decodeIfPresent(Bool.self, forKey: .hittable))
        case "stable": self = .stable(seconds: try c.decode(Double.self, forKey: .seconds))
        case "seen":
            self = .seen(
                try c.decode(MobileVisionResult.self, forKey: .seen),
                overlay: try c.decodeIfPresent(String.self, forKey: .overlay))
        case "found":
            self = .found(
                try c.decode(MobileVisionFindResult.self, forKey: .found),
                overlay: try c.decodeIfPresent(String.self, forKey: .overlay))
        case "compared":
            self = .compared(
                try c.decode(RegionComparison.self, forKey: .compared),
                overlay: try c.decodeIfPresent(String.self, forKey: .overlay))
        case "screenCompared":
            self = .screenCompared(try c.decode(BaselineComparison.self, forKey: .screenCompared))
        case "layout": self = .layout(try c.decode(LayoutReport.self, forKey: .layout))
        case "scene": self = .scene(try c.decode(ScreenScene.self, forKey: .scene))
        case "text": self = .text(try c.decode(String.self, forKey: .text))
        case "asserted":
            self = .asserted(
                count: try c.decode(Int.self, forKey: .count),
                element: try c.decodeIfPresent(ElementSnapshot.self, forKey: .element))
        case let kind:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown output \(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .element(let element):
            try c.encode("element", forKey: .kind)
            try c.encode(element, forKey: .element)
        case .tree(let tree):
            try c.encode("tree", forKey: .kind)
            try c.encode(tree, forKey: .tree)
        case .compactTree(let text):
            try c.encode("compactTree", forKey: .kind)
            try c.encode(text, forKey: .text)
        case .compactReading(let text):
            try c.encode("compactReading", forKey: .kind)
            try c.encode(text, forKey: .text)
        case .artifact(let artifact):
            try c.encode("artifact", forKey: .kind)
            try c.encode(artifact, forKey: .artifact)
        case .gesture(let fingers, let seconds):
            try c.encode("gesture", forKey: .kind)
            try c.encode(fingers, forKey: .fingers)
            try c.encode(seconds, forKey: .seconds)
        case .elementsAt(let elements, let hittable):
            try c.encode("elementsAt", forKey: .kind)
            try c.encode(elements, forKey: .elements)
            try c.encodeIfPresent(hittable, forKey: .hittable)
        case .stable(let seconds):
            try c.encode("stable", forKey: .kind)
            try c.encode(seconds, forKey: .seconds)
        case .seen(let result, let overlay):
            try c.encode("seen", forKey: .kind)
            try c.encode(result, forKey: .seen)
            try c.encodeIfPresent(overlay, forKey: .overlay)
        case .found(let result, let overlay):
            try c.encode("found", forKey: .kind)
            try c.encode(result, forKey: .found)
            try c.encodeIfPresent(overlay, forKey: .overlay)
        case .compared(let comparison, let overlay):
            try c.encode("compared", forKey: .kind)
            try c.encode(comparison, forKey: .compared)
            try c.encodeIfPresent(overlay, forKey: .overlay)
        case .screenCompared(let comparison):
            try c.encode("screenCompared", forKey: .kind)
            try c.encode(comparison, forKey: .screenCompared)
        case .layout(let report):
            try c.encode("layout", forKey: .kind)
            try c.encode(report, forKey: .layout)
        case .scene(let scene):
            try c.encode("scene", forKey: .kind)
            try c.encode(scene, forKey: .scene)
        case .text(let text):
            try c.encode("text", forKey: .kind)
            try c.encode(text, forKey: .text)
        case .asserted(let count, let element):
            try c.encode("asserted", forKey: .kind)
            try c.encode(count, forKey: .count)
            try c.encodeIfPresent(element, forKey: .element)
        }
    }
}

extension Output {
    /// The screenshot with boxes that a see, find or compare wrote.
    public var overlay: String? {
        switch self {
        case .seen(_, let overlay), .found(_, let overlay), .compared(_, let overlay): overlay
        case .layout(let report): report.overlay
        default: nil
        }
    }
}

/// What a step changed on the screen, element by element of the compact
/// tree: the lines of new elements, each changed element with its changes,
/// and the identities of elements that are gone. When the step replaced most
/// of the tree, screen holds the new screen's lines in their place, and
/// removedCount counts the elements that are gone. See CompactTree.changes.
/// settled is false when the screen still changed when the runner stopped
/// waiting for it, and unsettled then says what kept it changing.
public struct ScreenChanges: Codable, Sendable, Equatable {
    /// How long the tree must hold still after an action before its changes
    /// are read, and the longest wait for that. settled says whether it held.
    public static let quietSeconds = 0.2
    public static let settleTimeout = 2.0
    /// The end of an unsettled wait whose changes unsettled lists, and the
    /// most elements it lists.
    public static let unsettledSeconds = 0.5
    public static let unsettledLimit = 10

    /// What kept the screen from settling: the elements that changed in the
    /// last unsettledSeconds of the wait, each as its identity and what
    /// changed, such as `e134 image #compassDark: frame`, and whether an
    /// activity indicator showed at the end. See CompactTree.unsettled.
    public struct Unsettled: Codable, Sendable, Equatable {
        public var changing: [String]
        /// Changing elements left out over the limit.
        public var omitted: Int?
        public var activityIndicator: Bool

        public init(changing: [String], omitted: Int? = nil, activityIndicator: Bool) {
            self.changing = changing
            self.omitted = omitted
            self.activityIndicator = activityIndicator
        }
    }

    public var added: [String]
    public var changed: [String]
    public var removed: [String]
    /// The new screen's tree lines, when the step replaced most of the tree.
    public var screen: [String]?
    public var removedCount: Int?
    public var settled: Bool
    /// Nil when settled, and in journals written before the runner read it.
    public var unsettled: Unsettled?
    /// Lines left out over the limit.
    public var omitted: Int?

    public init(added: [String], changed: [String] = [], removed: [String], settled: Bool, omitted: Int? = nil) {
        self.added = added
        self.changed = changed
        self.removed = removed
        self.settled = settled
        self.omitted = omitted
    }

    public init(screen: [String], removedCount: Int, settled: Bool, omitted: Int? = nil) {
        self.init(added: [], removed: [], settled: settled, omitted: omitted)
        self.screen = screen
        self.removedCount = removedCount
    }

    public var isEmpty: Bool { screen == nil && added.isEmpty && changed.isEmpty && removed.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case added, changed, removed, screen, removedCount, settled, unsettled, omitted
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        added = try container.decodeIfPresent([String].self, forKey: .added) ?? []
        changed = try container.decodeIfPresent([String].self, forKey: .changed) ?? []
        removed = try container.decodeIfPresent([String].self, forKey: .removed) ?? []
        screen = try container.decodeIfPresent([String].self, forKey: .screen)
        removedCount = try container.decodeIfPresent(Int.self, forKey: .removedCount)
        settled = try container.decode(Bool.self, forKey: .settled)
        unsettled = try container.decodeIfPresent(Unsettled.self, forKey: .unsettled)
        omitted = try container.decodeIfPresent(Int.self, forKey: .omitted)
    }

    /// A screen replaces added, changed and removed, so they are left out.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let screen {
            try container.encode(screen, forKey: .screen)
            try container.encodeIfPresent(removedCount, forKey: .removedCount)
        } else {
            try container.encode(added, forKey: .added)
            try container.encode(changed, forKey: .changed)
            try container.encode(removed, forKey: .removed)
        }
        try container.encode(settled, forKey: .settled)
        try container.encodeIfPresent(unsettled, forKey: .unsettled)
        try container.encodeIfPresent(omitted, forKey: .omitted)
    }
}

/// What a crash report says, in short. file is the full report.
public struct CrashSummary: Codable, Sendable, Equatable {
    public var file: String
    public var process: String
    public var time: String?
    public var exception: String?
    public var signal: String?
    public var reason: String?
    /// The crashed thread's top frames, innermost first: `image  symbol`.
    public var frames: [String]

    public init(
        file: String, process: String, time: String?, exception: String?, signal: String?, reason: String?,
        frames: [String]
    ) {
        self.file = file
        self.process = process
        self.time = time
        self.exception = exception
        self.signal = signal
        self.reason = reason
        self.frames = frames
    }
}

/// One line of the app's log. count is how many lines repeated it, when
/// more than one did; time is the first's.
public struct LogLine: Codable, Sendable, Equatable {
    public var time: String
    /// Default, Info, Debug, Error or Fault.
    public var level: String
    public var subsystem: String?
    public var category: String?
    public var message: String
    public var count: Int?

    public init(
        time: String, level: String, subsystem: String?, category: String?, message: String, count: Int? = nil
    ) {
        self.time = time
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
        self.count = count
    }

    /// Lines with the same key repeat each other.
    public var key: String {
        // Addresses differ between repeats of one error, such as an NSError's underlying error.
        let message = message.replacingOccurrences(of: "0x[0-9a-fA-F]+", with: "0x…", options: .regularExpression)
        return [level, subsystem ?? "", category ?? "", message].joined(separator: "\u{1F}")
    }

    /// The lines with repeats folded into the first of each, in order.
    public static func folded(_ lines: [LogLine]) -> [LogLine] {
        var order: [LogLine] = []
        var index: [String: Int] = [:]
        for line in lines {
            let key = line.key
            if let at = index[key] {
                order[at].count = (order[at].count ?? 1) + (line.count ?? 1)
            } else {
                index[key] = order.count
                order.append(line)
            }
        }
        return order
    }
}

/// The outcome of one step. A failed step has an error, and an output only
/// when the output shows why: a find's matches, a compare's score or an
/// assertScreen's files.
///
/// The runner reports the app's state after the step, and appExited when the
/// app stopped without a terminate or forceClose step since the previous step
/// ended. The Mac adds the crash report, the log's new errors and faults, and
/// the console's new lines.
public struct StepResult: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case ok, failed
        /// An optional step failed, and the run went on.
        case skipped
    }

    public var id: String
    public var action: String
    public var status: Status
    /// Wall time of the step on the runner.
    public var seconds: Double
    public var error: String?
    /// The errors of the attempts before the last, of a step that retries.
    public var attempts: [String]?
    /// True on a failed step whose action ran: a tap whose changes cannot
    /// be read, an action during which XCTest reported an issue, or an
    /// adjust that moved its element and missed the target.
    public var performed: Bool?
    public var output: Output?
    /// For a step on a ref, the selector the runner found its element by.
    public var resolvedSelector: ElementSelector?
    public var appState: AppState?
    public var appExited: Bool?
    public var changes: ScreenChanges?
    /// For an action whose changes the runner read: how the screen changed
    /// where the changes do not explain it.
    public var pixels: PixelChange?
    /// For a tap, doubleTap or press whose changes settled empty: the
    /// enabled controls inside its element, which may take the tap instead.
    public var hint: String?
    public var crash: CrashSummary?
    /// The log errors no earlier result in the session listed.
    public var logErrors: [LogLine]?
    /// Distinct log errors left out over the limit.
    public var logErrorsOmitted: Int?
    /// The log lines that repeat errors an earlier result listed.
    public var logErrorsRepeated: Int?
    /// The lines the app wrote to its console file since the previous
    /// step, each after its time, when a launch with console started it.
    public var console: [String]?
    /// Earlier lines left out over the limit.
    public var consoleOmitted: Int?
    /// What the screen showed after a failed step, as its failureContext says.
    public var context: FailureDetails?
    /// True on a step of the prologue that sets up the app for a run.
    public var prologue: Bool?
    public var timing: StepTiming?
    /// The device's uptime when the runner synthesized the step's first
    /// touch, the clock of a frame's time. The Mac reads it to measure, and
    /// leaves it out of the report.
    public var touchedAt: Double?
    public var measurement: ResponseMeasurement?
    /// The name, from the plan's devices, of the device the step played on.
    public var device: String?

    public init(
        id: String, action: String, status: Status, seconds: Double, error: String? = nil, output: Output?,
        appState: AppState? = nil, appExited: Bool? = nil, changes: ScreenChanges? = nil
    ) {
        self.id = id
        self.action = action
        self.status = status
        self.seconds = seconds
        self.error = error
        self.output = output
        self.appState = appState
        self.appExited = appExited
        self.changes = changes
    }
}

/// Where a step's time went, in seconds. A stage the step did not go
/// through is nil.
public struct StepTiming: Codable, Sendable, Equatable {
    /// The runner reading the app before the action: the check that it is in
    /// front, the read of an action's element and the hit test at its
    /// centre, the snapshot an element is found in or changes count from,
    /// and XCUITest's query when the snapshot does not show the element.
    public var lookup: Double?
    /// The runner performing the command.
    public var action: Double?
    /// The runner waiting for the tree to hold still, and reading the changes.
    public var settle: Double?
    /// The runner waiting for the capture of the screen before the action,
    /// which runs while it reads the app, and comparing it with the capture
    /// after, which is part of settle.
    public var pixels: Double?
    /// The request's round trip outside the runner's step: the connection,
    /// coding, and waiting behind another request.
    public var transport: Double?
    /// The Mac capturing the screen and comparing it with the step's screenshot.
    public var check: Double?
    /// The Mac reading the screen after a failed step, for its context.
    public var context: Double?
    /// The Mac reading the app's log and crash reports.
    public var diagnostics: Double?

    public init(
        lookup: Double? = nil, action: Double? = nil, settle: Double? = nil, pixels: Double? = nil,
        transport: Double? = nil, check: Double? = nil, context: Double? = nil, diagnostics: Double? = nil
    ) {
        self.lookup = lookup
        self.action = action
        self.settle = settle
        self.pixels = pixels
        self.transport = transport
        self.check = check
        self.context = context
        self.diagnostics = diagnostics
    }
}

/// How quickly the screen answered a step's touch, from the frames the
/// runner captured. Times count from the touch to a frame's capture, so they
/// do not depend on idle waits, which only lengthen the step's seconds. A
/// frame's time is when its capture finished, and its pixels come from some
/// time during the capture. One capture interval plus captureSeconds bounds
/// their precision.
public struct ResponseMeasurement: Codable, Sendable, Equatable {
    /// Seconds to the first frame that differs from the screen before the
    /// touch. Nil when no frame differed within timeout.
    public var response: Double?
    /// Seconds to the frame after which the screen held still for quiet
    /// seconds. Nil without a response, or when the screen still changed
    /// at timeout.
    public var settled: Double?
    public var quiet: Double
    public var timeout: Double
    /// Frames from the response to the settled frame, both included, or to
    /// the timeout.
    public var frames: Int
    /// The capture rate the stream reached from the frame before the touch
    /// to the last of those frames. Nil without a response.
    public var framesPerSecond: Double?
    /// The longest capture of those frames. Nil without a response.
    public var captureSeconds: Double?

    public init(
        response: Double?, settled: Double?, quiet: Double, timeout: Double, frames: Int, framesPerSecond: Double?,
        captureSeconds: Double?
    ) {
        self.response = response
        self.settled = settled
        self.quiet = quiet
        self.timeout = timeout
        self.frames = frames
        self.framesPerSecond = framesPerSecond
        self.captureSeconds = captureSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case response, settled, quiet, timeout, frames, framesPerSecond, captureSeconds
    }

    /// Writes response and settled as null when nil, so a reader finds them
    /// in every measurement.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(response, forKey: .response)
        try container.encode(settled, forKey: .settled)
        try container.encode(quiet, forKey: .quiet)
        try container.encode(timeout, forKey: .timeout)
        try container.encode(frames, forKey: .frames)
        try container.encodeIfPresent(framesPerSecond, forKey: .framesPerSecond)
        try container.encodeIfPresent(captureSeconds, forKey: .captureSeconds)
    }

    /// Why a step with maximumResponse fails, or nil when it passes.
    public func failure(maximumResponse: Double) -> String? {
        guard let response else {
            return "the screen did not change within \(timeout) s of the touch, so the response is above "
                + "maximumResponse \(maximumResponse) s"
        }
        guard response > maximumResponse else { return nil }
        return String(format: "the screen responded in %.3f s, above maximumResponse %g s", response, maximumResponse)
    }

    /// One line for a report that is not JSON, such as JUnit's system-out.
    public var summary: String {
        func seconds(_ value: Double?) -> String { value.map { String(format: "%.3f s", $0) } ?? "none" }
        let rate = framesPerSecond.map { String(format: " captured at %.0f fps", $0) } ?? ""
        let capture = captureSeconds.map { String(format: ", in up to %.0f ms each", $0 * 1000) } ?? ""
        return "response \(seconds(response)), settled \(seconds(settled)) (quiet \(quiet) s), "
            + "\(frames) \(frames == 1 ? "frame" : "frames")\(rate)\(capture)"
    }
}

/// The screen after a failed step: the interactive tree as compact text,
/// the lines of the elements closest to the step's selector, or the path of
/// a screenshot.
public struct FailureDetails: Codable, Sendable, Equatable {
    /// The most tree lines a failure reports. An agent that needs more
    /// calls tree.
    public static let treeLines = 60
    public static let nearbyLimit = 5

    public var tree: String?
    public var nearby: [String]?
    public var screenshot: String?

    public init(tree: String? = nil, nearby: [String]? = nil, screenshot: String? = nil) {
        self.tree = tree
        self.nearby = nearby
        self.screenshot = screenshot
    }

    /// The interactive tree and the elements near selector, or nil when the
    /// tree shows no interactive element.
    public init?(tree: ElementNode, selector: ElementSelector?) {
        let filter = TreeFilter(interactiveOnly: true, maxElements: Self.treeLines)
        guard !CompactTree.entries(tree, filter: filter).entries.isEmpty else { return nil }
        self.tree = CompactTree.text(tree, filter: filter)
        var lines: [String: String] = [:]
        for entry in CompactTree.entries(tree).entries { if let ref = entry.ref { lines[ref] = entry.line } }
        let near = (selector?.nearby(in: tree) ?? []).compactMap { $0.ref.flatMap { lines[$0] } }
        nearby = near.isEmpty ? nil : Array(near.prefix(Self.nearbyLimit))
    }
}
