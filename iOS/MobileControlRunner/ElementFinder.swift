import Foundation
import MobileControlKit
import XCTest

/// Finds an app's elements by selector, and describes them.
@MainActor
struct ElementFinder {
    let app: XCUIApplication

    func element(_ selector: ElementSelector) -> XCUIElement {
        var query = app.descendants(matching: selector.type.elementType)
        if let identifier = selector.identifier { query = query.matching(identifier: identifier) }
        if let label = selector.label { query = query.matching(NSPredicate(format: "label == %@", label)) }
        if let value = selector.value { query = query.matching(NSPredicate(format: "value == %@", value)) }
        return selector.index.map { query.element(boundBy: $0) } ?? query.firstMatch
    }

    /// The element, once it exists within the query's timeout.
    func existing(_ query: ElementQuery) throws -> XCUIElement {
        let element = element(query.selector)
        guard element.waitForExistence(timeout: query.timeout) else {
            throw RunnerError("no element \(query.selector.description) within \(query.timeout) s")
        }
        return element
    }

    /// Whether node's element can take a tap, found again by its type and its
    /// identifier or label. Nil when it has neither, or no longer exists.
    func hittable(_ node: ElementNode?) -> Bool? {
        guard let node else { return nil }
        let type = ElementTypeName(loosely: node.type) ?? .any
        let selector =
            if !node.identifier.isEmpty {
                ElementSelector(type: type, identifier: node.identifier)
            } else if !node.label.isEmpty {
                ElementSelector(type: type, label: node.label)
            } else {
                nil as ElementSelector?
            }
        guard let selector else { return nil }
        let match = element(selector)
        return match.exists ? match.isHittable : nil
    }

    static func snapshot(of element: XCUIElement) -> ElementSnapshot {
        guard element.exists else { return ElementSnapshot(exists: false, hittable: false) }
        return ElementSnapshot(
            exists: true, hittable: element.isHittable, type: element.elementType.name, identifier: element.identifier,
            label: element.label, value: element.value.map { String(describing: $0) }, enabled: element.isEnabled,
            selected: element.isSelected, frame: Frame(element.frame))
    }

    static func node(of snapshot: any XCUIElementSnapshot, depth: Int, maxDepth: Int?) -> ElementNode {
        let expands = maxDepth.map { depth < $0 } ?? true
        return ElementNode(
            type: snapshot.elementType.name, identifier: snapshot.identifier, label: snapshot.label,
            title: snapshot.title, value: snapshot.value.map { String(describing: $0) },
            placeholder: snapshot.placeholderValue, enabled: snapshot.isEnabled, selected: snapshot.isSelected,
            frame: Frame(snapshot.frame),
            children: expands ? snapshot.children.map { node(of: $0, depth: depth + 1, maxDepth: maxDepth) } : nil)
    }
}

extension Frame {
    init(_ rect: CGRect) {
        self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}

extension XCUIElement.ElementType {
    private static let names: [UInt: String] = Dictionary(
        uniqueKeysWithValues: ElementTypeName.allCases.map { ($0.elementType.rawValue, $0.rawValue) })

    /// The ElementTypeName of the type, or its raw value for a type that has none.
    var name: String { Self.names[rawValue] ?? "type-\(rawValue)" }
}

extension ElementTypeName {
    // swiftlint:disable:next cyclomatic_complexity - one case per type
    var elementType: XCUIElement.ElementType {
        switch self {
        case .any: .any
        case .other: .other
        case .application: .application
        case .group: .group
        case .window: .window
        case .sheet: .sheet
        case .alert: .alert
        case .dialog: .dialog
        case .button: .button
        case .radioButton: .radioButton
        case .radioGroup: .radioGroup
        case .checkBox: .checkBox
        case .popover: .popover
        case .keyboard: .keyboard
        case .key: .key
        case .navigationBar: .navigationBar
        case .tabBar: .tabBar
        case .toolbar: .toolbar
        case .statusBar: .statusBar
        case .table: .table
        case .tableRow: .tableRow
        case .collectionView: .collectionView
        case .slider: .slider
        case .pageIndicator: .pageIndicator
        case .progressIndicator: .progressIndicator
        case .activityIndicator: .activityIndicator
        case .segmentedControl: .segmentedControl
        case .picker: .picker
        case .pickerWheel: .pickerWheel
        case .switch: .switch
        case .toggle: .toggle
        case .link: .link
        case .image: .image
        case .icon: .icon
        case .searchField: .searchField
        case .scrollView: .scrollView
        case .staticText: .staticText
        case .textField: .textField
        case .secureTextField: .secureTextField
        case .datePicker: .datePicker
        case .textView: .textView
        case .menu: .menu
        case .menuItem: .menuItem
        case .map: .map
        case .webView: .webView
        case .cell: .cell
        case .stepper: .stepper
        case .tab: .tab
        }
    }
}
