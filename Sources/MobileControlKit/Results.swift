import Foundation

/// An element's attributes when a command found it.
public struct ElementSnapshot: Codable, Sendable, Equatable {
    public var exists: Bool
    public var hittable: Bool
    public var type: String?
    public var identifier: String?
    public var label: String?
    public var value: String?
    public var enabled: Bool?
    public var selected: Bool?
    public var frame: Frame?

    public init(
        exists: Bool, hittable: Bool, type: String? = nil, identifier: String? = nil, label: String? = nil,
        value: String? = nil, enabled: Bool? = nil, selected: Bool? = nil, frame: Frame? = nil
    ) {
        self.exists = exists
        self.hittable = hittable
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
public struct ElementNode: Codable, Sendable, Equatable {
    public var type: String
    public var identifier: String
    public var label: String
    public var title: String
    public var value: String?
    public var placeholder: String?
    public var enabled: Bool
    public var selected: Bool
    public var frame: Frame
    public var children: [ElementNode]?

    public init(
        type: String, identifier: String, label: String, title: String, value: String?, placeholder: String?,
        enabled: Bool, selected: Bool, frame: Frame, children: [ElementNode]?
    ) {
        self.type = type
        self.identifier = identifier
        self.label = label
        self.title = title
        self.value = value
        self.placeholder = placeholder
        self.enabled = enabled
        self.selected = selected
        self.frame = frame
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

extension Frame {
    /// Whether point lies inside. An empty frame contains nothing.
    public func contains(_ point: Point) -> Bool {
        width > 0 && height > 0 && point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
    }
}

/// A file a command produced. The runner sends its bytes. The CLI writes them
/// to path and drops the bytes from what it reports.
public struct Artifact: Codable, Sendable, Equatable {
    public var fileExtension: String
    public var data: Data?
    public var path: String?

    public init(fileExtension: String, data: Data? = nil, path: String? = nil) {
        self.fileExtension = fileExtension
        self.data = data
        self.path = path
    }
}

/// What a command returns, by kind.
public enum Output: Codable, Sendable, Equatable {
    case element(ElementSnapshot)
    case tree(ElementNode)
    case artifact(Artifact)
    /// The app's XCUIApplication.State raw value.
    case appState(Int)
    case gesture(fingers: Int, seconds: Double)
    /// The elements at a point, outermost first. hittable is the deepest
    /// one's, when the runner could find it again by identifier or label.
    case elementsAt([ElementNode], hittable: Bool?)

    enum Key: String, CodingKey { case kind, element, tree, artifact, appState, fingers, seconds, elements, hittable }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "element": self = .element(try c.decode(ElementSnapshot.self, forKey: .element))
        case "tree": self = .tree(try c.decode(ElementNode.self, forKey: .tree))
        case "artifact": self = .artifact(try c.decode(Artifact.self, forKey: .artifact))
        case "appState": self = .appState(try c.decode(Int.self, forKey: .appState))
        case "gesture":
            self = .gesture(
                fingers: try c.decode(Int.self, forKey: .fingers), seconds: try c.decode(Double.self, forKey: .seconds))
        case "elementsAt":
            self = .elementsAt(
                try c.decode([ElementNode].self, forKey: .elements),
                hittable: try c.decodeIfPresent(Bool.self, forKey: .hittable))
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
        case .artifact(let artifact):
            try c.encode("artifact", forKey: .kind)
            try c.encode(artifact, forKey: .artifact)
        case .appState(let state):
            try c.encode("appState", forKey: .kind)
            try c.encode(state, forKey: .appState)
        case .gesture(let fingers, let seconds):
            try c.encode("gesture", forKey: .kind)
            try c.encode(fingers, forKey: .fingers)
            try c.encode(seconds, forKey: .seconds)
        case .elementsAt(let elements, let hittable):
            try c.encode("elementsAt", forKey: .kind)
            try c.encode(elements, forKey: .elements)
            try c.encodeIfPresent(hittable, forKey: .hittable)
        }
    }
}

/// The outcome of one step. A failed step has an error and no output.
public struct StepResult: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case ok, failed }

    public var id: String
    public var action: String
    public var status: Status
    /// Wall time of the step on the runner.
    public var seconds: Double
    public var error: String?
    public var output: Output?

    public init(id: String, action: String, status: Status, seconds: Double, error: String? = nil, output: Output?) {
        self.id = id
        self.action = action
        self.status = status
        self.seconds = seconds
        self.error = error
        self.output = output
    }
}
