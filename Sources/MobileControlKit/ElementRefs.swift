import Foundation

/// Gives every element of a tree a short ref, such as `e12`, that later
/// commands name it by.
///
/// An element keeps its ref across snapshots while it keeps its key. An
/// element whose identifier no other element of its type has shared in the
/// session is keyed by
/// its type and identifier, so it keeps its ref when the app moves it to
/// another container. Any other element is keyed by its type and its label,
/// or its shared identifier, under two landmarks: its nearest ancestor with a
/// unique identifier, and the last element with a unique identifier before
/// it under that ancestor. Its place among the elements with that key there
/// tells equal ones apart. In a list, a row's text and icons keep their refs
/// while rows above them scroll away. Containers without identifiers come
/// and go as a screen changes, so they take no part. An element's frame and
/// value can change, and so can an identified element's label. A ref never
/// names a different key later in the session.
public struct ElementRefs: Sendable {
    private var refs: [String: String] = [:]
    /// Identifiers two elements of a type have shared in a snapshot. One
    /// stays shared after, so that the last row left of a list does not
    /// change the key of its icon.
    private var shared: Set<String> = []
    private var lastSeen: [String: ElementNode] = [:]
    private var next = 1

    public init() {}

    /// The tree with each element's ref, assigning new refs to new keys.
    public mutating func assign(_ tree: ElementNode) -> ElementNode {
        var identifiers: [String: Int] = [:]
        func count(_ node: ElementNode) {
            if !node.identifier.isEmpty { identifiers[Self.identified(node), default: 0] += 1 }
            node.children?.forEach(count)
        }
        count(tree)
        shared.formUnion(identifiers.filter { $0.value > 1 }.keys)
        var root = tree
        var anchors = [Anchor(key: "")]
        visit(&root, anchors: &anchors, identifiers: identifiers)
        return root
    }

    /// The element the ref named when a tree last held it, without children.
    public func lastSeen(_ ref: String) -> ElementNode? { lastSeen[ref] }

    /// An ancestor with a unique identifier, the last element with a unique
    /// identifier seen under it, and how many elements under it so far had
    /// each key.
    private final class Anchor {
        let key: String
        var landmark = ""
        var counts: [String: Int] = [:]
        init(key: String) { self.key = key }
    }

    private static func identified(_ node: ElementNode) -> String { "\(node.type)#\(node.identifier)" }

    private mutating func visit(_ node: inout ElementNode, anchors: inout [Anchor], identifiers: [String: Int]) {
        let anchor = anchors[anchors.count - 1]
        let unique =
            !node.identifier.isEmpty && identifiers[Self.identified(node)] == 1
            && !shared.contains(Self.identified(node))
        let key: String
        if unique {
            key = Self.identified(node)
        } else {
            let own = node.identifier.isEmpty ? "\(node.type)'\(node.label)" : Self.identified(node)
            let scoped = anchor.landmark + "\u{1F}" + own
            let occurrence = anchor.counts[scoped, default: 0]
            anchor.counts[scoped] = occurrence + 1
            key = anchor.key + "\u{1E}" + scoped + "[\(occurrence)]"
        }
        let ref = refs[key] ?? newRef(for: key)
        node.ref = ref
        var bare = node
        bare.children = nil
        lastSeen[ref] = bare
        if unique { anchor.landmark = key }
        guard var children = node.children else { return }
        if unique { anchors.append(Anchor(key: key)) }
        for index in children.indices { visit(&children[index], anchors: &anchors, identifiers: identifiers) }
        if unique { anchors.removeLast() }
        node.children = children
    }

    private mutating func newRef(for key: String) -> String {
        let ref = "e\(next)"
        next += 1
        refs[key] = ref
        return ref
    }
}
