import Foundation

/// What an assert step expects of the element its selector names, or of how
/// many elements it matches. A nil field expects nothing.
public struct ElementExpectation: Sendable, Equatable {
    public var exists: Bool?
    /// How many elements the selector matches. It excludes the other fields.
    public var count: Int?
    public var value: String?
    public var label: String?
    /// Text the value or label holds, ignoring case, as a selector's
    /// valueContains and labelContains match.
    public var valueContains: String?
    public var labelContains: String?
    public var enabled: Bool?
    public var selected: Bool?
    public var hittable: Bool?

    public init(
        exists: Bool? = nil, count: Int? = nil, value: String? = nil, label: String? = nil,
        valueContains: String? = nil, labelContains: String? = nil, enabled: Bool? = nil, selected: Bool? = nil,
        hittable: Bool? = nil
    ) {
        self.exists = exists
        self.count = count
        self.value = value
        self.label = label
        self.valueContains = valueContains
        self.labelContains = labelContains
        self.enabled = enabled
        self.selected = selected
        self.hittable = hittable
    }

    private var expectsAttributes: Bool {
        value != nil || label != nil || valueContains != nil || labelContains != nil || enabled != nil
            || selected != nil || hittable != nil
    }

    public func validate(for selector: ElementSelector) throws {
        if let count {
            guard count >= 0 else { throw CommandError("count must be 0 or more") }
            guard exists == nil, !expectsAttributes else { throw CommandError("count excludes the other expectations") }
            guard selector.ref == nil, selector.index == nil else {
                throw CommandError("count counts a selector's matches, which a ref or an index narrows to one")
            }
        }
        if exists == false, expectsAttributes {
            throw CommandError("exists false excludes the expectations of the element's attributes")
        }
    }

    /// Each expectation tree does not meet, with what tree shows instead.
    /// hittable reads whether an element takes a tap, which a snapshot does
    /// not hold. It is called only when hittable is expected, and nil means
    /// that it cannot tell.
    public func failures(of selector: ElementSelector, in tree: ElementNode, hittable: (ElementNode) -> Bool?)
        -> [String]
    {
        if let count {
            let found = selector.matches(in: tree).count
            return found == count ? [] : ["\(found) elements match, not \(count)"]
        }
        let node = selector.match(in: tree)
        guard let node else { return exists == false ? [] : ["no element matches"] }
        if exists == false { return ["the element exists"] }
        var failures: [String] = []
        func check<T: Equatable>(_ name: String, _ actual: T?, _ expected: T?) {
            guard let expected, actual != expected else { return }
            failures.append("\(name) is \(Self.describe(actual)), not \(Self.describe(expected))")
        }
        check("value", node.value, value)
        check("label", node.label, label)
        for (name, actual, part) in [("value", node.value, valueContains), ("label", node.label, labelContains)] {
            if let part, !ElementSelector.contains(actual, part) {
                failures.append("\(name) is \(Self.describe(actual)), which does not contain \(Self.describe(part))")
            }
        }
        check("enabled", node.enabled, enabled)
        check("selected", node.selected, selected)
        if let expected = self.hittable {
            if let actual = hittable(node) {
                check("hittable", actual, expected)
            } else {
                failures.append("hittable cannot be read: the element cannot be found again by identifier or label")
            }
        }
        return failures
    }

    private static func describe<T>(_ value: T?) -> String {
        switch value {
        case let text as String: "\"\(text)\""
        case let value?: "\(value)"
        case nil: "none"
        }
    }
}
