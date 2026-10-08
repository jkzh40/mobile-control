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

    enum Key: String, CodingKey { case kind, element, tree, artifact, appState, fingers, seconds }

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
