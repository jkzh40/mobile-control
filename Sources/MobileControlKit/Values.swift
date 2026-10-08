import Foundation

/// How a coordinate's numbers are read. Points and normalized coordinates are
/// the app's, in its interface orientation. Pixels are those of a full-screen
/// screenshot.
public enum CoordinateSpace: String, Codable, Sendable, CaseIterable {
    case points
    case pixels
    case normalized
}

public enum SwipeDirection: String, Codable, Sendable, CaseIterable {
    case up, down, left, right
}

/// A key to press on the focused element's keyboard. Escape and the arrow
/// keys are left out: XCTest types them only from a hardware keyboard, and
/// without one they report success and do nothing.
public enum KeyName: String, Codable, Sendable, CaseIterable {
    case `return`, delete, tab, space
}

/// A drag's speed: one of XCUITest's named speeds, or points per second.
public enum GestureVelocity: Codable, Sendable, Equatable {
    case slow
    case standard
    case fast
    case pointsPerSecond(Double)

    /// slow, default, fast, or a positive number of points per second.
    public init?(_ text: String) {
        switch text {
        case "slow": self = .slow
        case "default": self = .standard
        case "fast": self = .fast
        default:
            guard let speed = Double(text), speed > 0, speed.isFinite else { return nil }
            self = .pointsPerSecond(speed)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text: String
        if let speed = try? container.decode(Double.self) {
            text = "\(speed)"
        } else {
            text = try container.decode(String.self)
        }
        guard let velocity = Self(text) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "velocity \(text) is not slow, default, fast or a positive number")
        }
        self = velocity
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .slow: try container.encode("slow")
        case .standard: try container.encode("default")
        case .fast: try container.encode("fast")
        case .pointsPerSecond(let speed): try container.encode(speed)
        }
    }
}

public struct Point: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct Frame: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Where a finger is at t seconds from the start of its gesture.
public struct TouchSample: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var t: Double

    public init(x: Double, y: Double, t: Double) {
        self.x = x
        self.y = y
        self.t = t
    }
}

/// XCUIElement.ElementType by name. The runner maps each case to its type.
public enum ElementTypeName: String, Codable, Sendable, CaseIterable {
    case any, other, application, group, window, sheet, alert, dialog, button
    case radioButton, radioGroup, checkBox, popover, keyboard, key, navigationBar
    case tabBar, toolbar, statusBar, table, tableRow, collectionView, slider
    case pageIndicator, progressIndicator, activityIndicator, segmentedControl
    case picker, pickerWheel, `switch`, toggle, link, image, icon, searchField
    case scrollView, staticText, textField, secureTextField, datePicker, textView
    case menu, menuItem, map, webView, cell, stepper, tab

    /// Matches case, `_` and `-` loosely: `static_text` and `StaticText` both
    /// name `staticText`.
    public init?(loosely name: String) {
        let key = Self.key(name)
        guard let match = Self.allCases.first(where: { Self.key($0.rawValue) == key }) else { return nil }
        self = match
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let type = Self(loosely: name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown element type \(name)")
        }
        self = type
    }

    private static func key(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// Which element a command acts on: the first match of every given field, or
/// the match at index.
public struct ElementSelector: Codable, Sendable, Equatable {
    public var type: ElementTypeName
    public var identifier: String?
    public var label: String?
    public var value: String?
    public var index: Int?

    public init(
        type: ElementTypeName = .any, identifier: String? = nil, label: String? = nil, value: String? = nil,
        index: Int? = nil
    ) {
        self.type = type
        self.identifier = identifier
        self.label = label
        self.value = value
        self.index = index
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(ElementTypeName.self, forKey: .type) ?? .any
        identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        index = try container.decodeIfPresent(Int.self, forKey: .index)
        if let index, index < 0 {
            throw DecodingError.dataCorruptedError(forKey: .index, in: container, debugDescription: "index is negative")
        }
    }

    public var description: String {
        var parts = ["type=\(type.rawValue)"]
        if let identifier { parts.append("identifier=\(identifier)") }
        if let label { parts.append("label=\(label)") }
        if let value { parts.append("value=\(value)") }
        if let index { parts.append("index=\(index)") }
        return parts.joined(separator: ", ")
    }
}
