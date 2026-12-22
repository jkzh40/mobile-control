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
/// the match at index, among the descendants of the app, or of the element
/// within names. A ref names an element of an earlier tree instead, and
/// excludes the other fields. A screen target finds text or an image on a
/// screenshot instead of the tree, and excludes the tree's fields.
public struct ElementSelector: Codable, Sendable, Equatable {
    public var type: ElementTypeName
    /// The exact accessibility identifier.
    public var identifier: String?
    public var identifierPrefix: String?
    public var label: String?
    /// Text the label holds, ignoring case.
    public var labelContains: String?
    /// A regular expression the whole label matches.
    public var labelMatches: String?
    public var value: String?
    public var valueContains: String?
    public var valueMatches: String?
    public var index: Int?
    public var ref: String?
    public var screen: ScreenTarget?
    /// An array of at most one, since a struct cannot hold itself.
    private var ancestor: [ElementSelector] = []

    /// The element whose descendants the selector matches, instead of the
    /// app's.
    public var within: ElementSelector? {
        get { ancestor.first }
        set { ancestor = newValue.map { [$0] } ?? [] }
    }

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

    public init(ref: String) {
        type = .any
        self.ref = ref
    }

    /// index picks among the matches, best first.
    public init(screen: ScreenTarget, index: Int? = nil) {
        type = .any
        self.screen = screen
        self.index = index
    }

    /// The selector that finds a remembered element again: its type and
    /// identifier, or else its type and label. Nil when it has neither.
    public init?(findingAgain type: String, identifier: String?, label: String?) {
        let type = ElementTypeName(loosely: type) ?? .any
        if let identifier, !identifier.isEmpty {
            self.init(type: type, identifier: identifier)
        } else if let label, !label.isEmpty {
            self.init(type: type, label: label)
        } else {
            return nil
        }
    }

    /// The selector that finds node again in tree: findingAgain's, with
    /// node's index among the elements it matches when it is not the only
    /// one. XCUITest numbers the matches in the tree's order, below its root.
    /// Nil when node has neither an identifier nor a label, or tree does not
    /// hold node's ref.
    public init?(findingAgain node: ElementNode, in tree: ElementNode) {
        guard let ref = node.ref,
            var selector = ElementSelector(findingAgain: node.type, identifier: node.identifier, label: node.label)
        else { return nil }
        let matches = selector.matches(in: tree).map(\.ref)
        guard let index = matches.firstIndex(of: ref) else { return nil }
        if matches.count > 1 { selector.index = index }
        self = selector
    }

    /// The selector that finds node again in tree: findingAgain's, or else
    /// node's type and its index among the elements of that type, for an
    /// element with neither an identifier nor a label, such as a picker
    /// wheel. Nil when tree does not hold node's ref.
    public init?(findingAgainByType node: ElementNode, in tree: ElementNode) {
        if let selector = ElementSelector(findingAgain: node, in: tree) {
            self = selector
            return
        }
        guard let ref = node.ref else { return nil }
        var selector = ElementSelector(type: ElementTypeName(loosely: node.type) ?? .any)
        guard let index = selector.matches(in: tree).map(\.ref).firstIndex(of: ref) else { return nil }
        selector.index = index
        self = selector
    }

    /// The element of tree the selector names, as XCUITest's query would
    /// find it: by ref, or the match at index, or the first, in tree order
    /// below the root.
    public func match(in tree: ElementNode) -> ElementNode? {
        if let ref { return CompactTree.find(ref, in: tree) }
        let matches = matches(in: tree)
        let index = index ?? 0
        return index < matches.count ? matches[index] : nil
    }

    /// The match, when its centre lies inside tree's frame and the within
    /// element's, as a scroll looks for it. A list can hold rows outside
    /// the screen.
    public func shownMatch(in tree: ElementNode) -> ElementNode? {
        guard let node = match(in: tree) else { return nil }
        let area = within.map { $0.match(in: tree)?.frame } ?? tree.frame
        guard let area, tree.frame.contains(node.frame.center), area.contains(node.frame.center) else { return nil }
        return node
    }

    /// The elements a selector that found nothing may have meant: those
    /// whose identifier or label equals the selector's identifier or label,
    /// whatever their type, then those whose identifier or label is close to
    /// it, most similar first, ignoring case. Close is at most 15% of the
    /// longer text's characters apart, or holding the other text when it
    /// is at least half as long. A ref or a selector without an identifier
    /// or a label has none.
    public func nearby(in tree: ElementNode) -> [ElementNode] {
        guard ref == nil else { return [] }
        let texts = [identifier, label].compactMap { $0?.lowercased() }.filter { $0.count >= 2 }
        guard !texts.isEmpty else { return [] }
        var exact: [ElementNode] = []
        var close: [(element: ElementNode, similarity: Double)] = []
        func visit(_ element: ElementNode) {
            let names = [element.identifier, element.label].map { $0.lowercased() }.filter { $0.count >= 2 }
            if names.contains(where: texts.contains) {
                exact.append(element)
            } else if let similarity = names.flatMap({ name in texts.map { Self.similarity(name, $0) } }).max(),
                similarity > 0
            {
                close.append((element, similarity))
            }
            element.children?.forEach(visit)
        }
        tree.children?.forEach(visit)
        return exact + close.sorted { $0.similarity > $1.similarity }.map(\.element)
    }

    /// 1 less the edit distance over the longer length, when that is at
    /// least 0.85 or one text holds the other and is at most twice as long.
    /// 0 otherwise. Both texts are not empty.
    static func similarity(_ a: String, _ b: String) -> Double {
        let (a, b) = (Array(a), Array(b))
        let longer = Double(max(a.count, b.count))
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        let similarity = 1 - Double(row[b.count]) / longer
        if similarity >= 0.85 { return similarity }
        let holds = String(a).contains(String(b)) || String(b).contains(String(a))
        return holds && Double(min(a.count, b.count)) * 2 >= longer ? similarity : 0
    }

    /// The elements of tree that the selector, other than its index,
    /// matches, in tree order: below the root, or below the element within
    /// names. None when within names nothing.
    public func matches(in tree: ElementNode) -> [ElementNode] {
        guard let scope = within.map({ $0.match(in: tree) }) ?? tree else { return [] }
        let predicate = predicate
        var matches: [ElementNode] = []
        func visit(_ element: ElementNode) {
            if type == .any || type.rawValue == element.type,
                predicate?.evaluate(with: Self.attributes(of: element)) ?? true
            {
                matches.append(element)
            }
            element.children?.forEach(visit)
        }
        scope.children?.forEach(visit)
        return matches
    }

    /// The predicate on the identifier, label and value that the runner's
    /// XCUITest query and matches(in:) both evaluate, so that they find the
    /// same elements. Nil when the selector names none of them.
    public var predicate: NSPredicate? {
        let parts: [(String?, String)] = [
            (identifier, "identifier == %@"), (identifierPrefix, "identifier BEGINSWITH %@"),
            (label, "label == %@"), (labelContains, "label CONTAINS[c] %@"), (labelMatches, "label MATCHES %@"),
            (value, "value == %@"), (valueContains, "value CONTAINS[c] %@"), (valueMatches, "value MATCHES %@"),
        ]
        let predicates = parts.compactMap { text, format in text.map { NSPredicate(format: format, $0) } }
        return predicates.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    /// Whether text holds part, ignoring case, as a selector's
    /// labelContains and valueContains match.
    public static func contains(_ text: String?, _ part: String) -> Bool {
        NSPredicate(format: "SELF CONTAINS[c] %@", part).evaluate(with: text)
    }

    /// node's attributes under the names XCUITest's predicates use. A node
    /// without a value has no value key, which no comparison matches.
    private static func attributes(of node: ElementNode) -> NSDictionary {
        var attributes: [String: String] = ["identifier": node.identifier, "label": node.label]
        attributes["value"] = node.value
        return attributes as NSDictionary
    }

    /// The fields that name an element of the tree.
    static let attributeFields: [CodingKeys] = [
        .type, .identifier, .identifierPrefix, .label, .labelContains, .labelMatches, .value, .valueContains,
        .valueMatches,
    ]

    /// Whether the selector says which element: a ref, a screen target, a
    /// type other than any, or an attribute. One without matches the first
    /// element.
    public var namesAnElement: Bool {
        ref != nil || screen != nil || type != .any || predicate != nil
    }

    public init(from decoder: any Decoder) throws {
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)), in: "a selector")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(ElementTypeName.self, forKey: .type) ?? .any
        identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        identifierPrefix = try container.decodeIfPresent(String.self, forKey: .identifierPrefix)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        labelContains = try container.decodeIfPresent(String.self, forKey: .labelContains)
        labelMatches = try container.decodeIfPresent(String.self, forKey: .labelMatches)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        valueContains = try container.decodeIfPresent(String.self, forKey: .valueContains)
        valueMatches = try container.decodeIfPresent(String.self, forKey: .valueMatches)
        index = try container.decodeIfPresent(Int.self, forKey: .index)
        ref = try container.decodeIfPresent(String.self, forKey: .ref)
        within = try container.decodeIfPresent(ElementSelector.self, forKey: .within)
        let screenKeys: [CodingKeys] = [.text, .image, .region, .space, .minimumScore]
        if screenKeys.contains(where: container.contains) {
            var screen = ScreenTarget(
                text: try container.decodeIfPresent(String.self, forKey: .text),
                image: try container.decodeIfPresent(String.self, forKey: .image))
            screen.region = try container.decodeIfPresent(Frame.self, forKey: .region)
            screen.space = try container.decodeIfPresent(CoordinateSpace.self, forKey: .space) ?? .points
            screen.minimumScore = try container.decodeIfPresent(Double.self, forKey: .minimumScore) ?? 0.8
            self.screen = screen
        }
        do {
            try validate()
        } catch let error as CommandError {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: error.message))
        }
    }

    public static let namesNoElement = CommandError(
        "a selector needs \(list: [.ref] + attributeFields + [.text, .image], "or")")

    /// The rules a selector's fields keep, wherever the selector comes from:
    /// a plan, an MCP call or the CLI's options.
    public func validate() throws {
        if let index, index < 0 { throw CommandError("\(.index) is negative") }
        if ref?.isEmpty == true { throw CommandError("\(.ref) is empty") }
        let loose: [(CodingKeys, String?)] = [
            (.identifierPrefix, identifierPrefix), (.labelContains, labelContains), (.labelMatches, labelMatches),
            (.valueContains, valueContains), (.valueMatches, valueMatches),
        ]
        for case (let field, let text?) in loose where text.isEmpty { throw CommandError("\(field) is empty") }
        for case (let field, let pattern?) in [(CodingKeys.labelMatches, labelMatches), (.valueMatches, valueMatches)] {
            do {
                _ = try NSRegularExpression(pattern: pattern)
            } catch {
                throw CommandError("\(field) \(pattern) is not a regular expression")
            }
        }
        let treeFields = Self.attributeFields + [.within]
        if ref != nil, type != .any || predicate != nil || within != nil || index != nil {
            throw CommandError("\(.ref) excludes \(list: treeFields + [.index], "and")")
        }
        if let screen {
            try screen.validate()
            if ref != nil || type != .any || predicate != nil || within != nil {
                throw CommandError(
                    "\(.text) or \(.image) excludes \(list: [.ref] + treeFields, "and")")
            }
        }
        if let within {
            guard within.ref == nil, within.screen == nil else {
                throw CommandError("\(.within) takes no \(.ref), \(.text) or \(.image)")
            }
            try within.validate()
        }
        guard namesAnElement else { throw Self.namesNoElement }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let screen {
            try container.encodeIfPresent(screen.text, forKey: .text)
            try container.encodeIfPresent(screen.image, forKey: .image)
            try container.encodeIfPresent(screen.region, forKey: .region)
            try container.encode(screen.space, forKey: .space)
            try container.encode(screen.minimumScore, forKey: .minimumScore)
        } else if ref == nil {
            try container.encode(type, forKey: .type)
        }
        try container.encodeIfPresent(identifier, forKey: .identifier)
        try container.encodeIfPresent(identifierPrefix, forKey: .identifierPrefix)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(labelContains, forKey: .labelContains)
        try container.encodeIfPresent(labelMatches, forKey: .labelMatches)
        try container.encodeIfPresent(value, forKey: .value)
        try container.encodeIfPresent(valueContains, forKey: .valueContains)
        try container.encodeIfPresent(valueMatches, forKey: .valueMatches)
        try container.encodeIfPresent(within, forKey: .within)
        try container.encodeIfPresent(index, forKey: .index)
        try container.encodeIfPresent(ref, forKey: .ref)
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case type, identifier, identifierPrefix, label, labelContains, labelMatches, value, valueContains
        case valueMatches, within, index, ref, text, image, region, space, minimumScore
    }

    public var description: String {
        if let ref { return "ref=\(ref)" }
        if let screen {
            var parts = [screen.text.map { "text=\($0)" }, screen.image.map { "image=\($0)" }].compactMap { $0 }
            if let index { parts.append("index=\(index)") }
            return parts.joined(separator: ", ")
        }
        var parts = ["type=\(type.rawValue)"]
        let fields: [(String, String?)] = [
            ("identifier", identifier), ("identifierPrefix", identifierPrefix), ("label", label),
            ("labelContains", labelContains), ("labelMatches", labelMatches), ("value", value),
            ("valueContains", valueContains), ("valueMatches", valueMatches),
        ]
        for case (let name, let text?) in fields { parts.append("\(name)=\(text)") }
        if let within { parts.append("within=(\(within.description))") }
        if let index { parts.append("index=\(index)") }
        return parts.joined(separator: ", ")
    }
}

/// XCUIApplication.State by name.
public enum AppState: String, Codable, Sendable {
    case unknown, notRunning, runningBackgroundSuspended, runningBackground, runningForeground

    public var isRunning: Bool { self == .runningBackgroundSuspended || self == .runningBackground || isForeground }
    public var isForeground: Bool { self == .runningForeground }
}

/// A device orientation, as UIDeviceOrientation names it.
public enum DeviceOrientation: String, Codable, Sendable, CaseIterable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight, faceUp, faceDown
}

/// A hardware button. Volume buttons exist on devices only, the action
/// button on some iPhones, and the camera button on fewer.
public enum DeviceButton: String, Codable, Sendable, CaseIterable {
    case home, volumeUp, volumeDown, action, camera
}

public enum Appearance: String, Codable, Sendable, CaseIterable {
    case light, dark
}

/// A part of the system over the apps, shown by its gesture.
public enum SystemSurface: String, Codable, Sendable, CaseIterable {
    case appSwitcher, notificationCenter, controlCenter, spotlight
}

/// A privacy service, as simctl privacy names it.
public enum PrivacyService: String, Codable, Sendable, CaseIterable {
    case all, calendar, contacts, location, microphone, motion, photos, reminders, siri
    case contactsLimited = "contacts-limited"
    case locationAlways = "location-always"
    case photosAdd = "photos-add"
    case mediaLibrary = "media-library"
}

/// A change to an app's access to a privacy service on a simulator. reset
/// prompts again at the next use.
public struct PermissionChange: Sendable, Equatable {
    public enum Access: String, Codable, Sendable, CaseIterable {
        case grant, revoke, reset
    }

    public var service: PrivacyService
    public var access: Access
    /// Nil resets the service for every app. grant and revoke need one.
    public var bundleIdentifier: String?

    public init(service: PrivacyService, access: Access, bundleIdentifier: String?) throws {
        guard bundleIdentifier != nil || access == .reset else {
            throw CommandError("\(access.rawValue) needs a bundleIdentifier")
        }
        self.service = service
        self.access = access
        self.bundleIdentifier = bundleIdentifier
    }
}

/// A push notification for an app on a simulator: its payload, or a file
/// that holds it.
public enum PushPayload: Sendable, Equatable {
    case payload([String: JSONValue])
    case path(String)
}

/// match and fail answer the Face ID or Touch ID prompt in front.
public enum BiometricEvent: String, Codable, Sendable, CaseIterable {
    case enroll, unenroll, match, fail
}

/// A preferred content size category, by simctl's name for it. large is
/// iOS's default.
public enum ContentSize: String, Codable, Sendable, CaseIterable {
    case extraSmall = "extra-small"
    case small, medium, large
    case extraLarge = "extra-large"
    case extraExtraLarge = "extra-extra-large"
    case extraExtraExtraLarge = "extra-extra-extra-large"
    case accessibilityMedium = "accessibility-medium"
    case accessibilityLarge = "accessibility-large"
    case accessibilityExtraLarge = "accessibility-extra-large"
    case accessibilityExtraExtraLarge = "accessibility-extra-extra-large"
    case accessibilityExtraExtraExtraLarge = "accessibility-extra-extra-extra-large"
}

/// What a simulator's status bar shows instead of its state. A nil field
/// keeps its own.
public struct StatusBarOverride: Sendable, Equatable {
    public enum BatteryState: String, Codable, Sendable, CaseIterable {
        case charging, charged, discharging
    }

    /// A time such as 9:41, or an ISO date, which sets the date too.
    public var time: String?
    public var batteryLevel: Int?
    public var batteryState: BatteryState?
    public var wifiBars: Int?
    public var cellularBars: Int?
    public var operatorName: String?

    public init(
        time: String? = nil, batteryLevel: Int? = nil, batteryState: BatteryState? = nil, wifiBars: Int? = nil,
        cellularBars: Int? = nil, operatorName: String? = nil
    ) {
        self.time = time
        self.batteryLevel = batteryLevel
        self.batteryState = batteryState
        self.wifiBars = wifiBars
        self.cellularBars = cellularBars
        self.operatorName = operatorName
    }

    /// The ranges simctl status_bar takes.
    public func validate() throws {
        guard
            time != nil || batteryLevel != nil || batteryState != nil || wifiBars != nil || cellularBars != nil
                || operatorName != nil
        else { throw CommandError("a status bar override needs a field, or clear") }
        guard batteryLevel.map({ (0...100).contains($0) }) ?? true else {
            throw CommandError("batteryLevel runs from 0 to 100")
        }
        guard wifiBars.map({ (0...3).contains($0) }) ?? true else { throw CommandError("wifiBars runs from 0 to 3") }
        guard cellularBars.map({ (0...4).contains($0) }) ?? true else {
            throw CommandError("cellularBars runs from 0 to 4")
        }
    }
}

/// A change to the wall clock and time zone of simulator apps launched with
/// the clock stand-in. It applies in this order: reset, zone, now, shift,
/// rate. The clock keeps running from where it is unless now, shift or rate
/// moves it.
public struct ClockChange: Sendable, Equatable {
    /// The app whose own clock changes. With nil, the clock of every app
    /// without its own.
    public var bundleIdentifier: String?
    /// Ends the clock's changes first, so that the changes that follow start
    /// from the Mac's time, rate and time zone. Without bundleIdentifier, it
    /// also ends every app's own clock. With it alone, the app follows the
    /// clock of every app again.
    public var reset: Bool
    /// A time zone identifier, such as Europe/Stockholm.
    public var zone: String?
    /// An ISO date, such as 2027-03-28T01:59:50 or 2027-03-28. Without an
    /// offset it is local time in the clock's time zone.
    public var now: String?
    /// A signed amount such as +1d, -90m or +1h30m, in s, m, h, d or w.
    public var shift: String?
    /// Seconds of the app's clock per real second: 0 stops it, 60 runs a
    /// minute each second.
    public var rate: Double?

    public init(
        bundleIdentifier: String? = nil, reset: Bool = false, zone: String? = nil, now: String? = nil,
        shift: String? = nil, rate: Double? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.reset = reset
        self.zone = zone
        self.now = now
        self.shift = shift
        self.rate = rate
    }

    public func validate() throws {
        guard reset || zone != nil || now != nil || shift != nil || rate != nil else {
            throw CommandError("a clock change needs reset, zone, now, shift or rate")
        }
        if let zone, TimeZone(identifier: zone) == nil {
            throw CommandError("\(zone) is not a time zone such as Europe/Stockholm")
        }
        if let now, Self.date(now, in: TimeZone(identifier: "UTC")!) == nil {
            throw CommandError("now \(now) is not an ISO date such as 2027-03-28T01:59:50 or 2027-03-28")
        }
        if let shift, Self.seconds(shift) == nil {
            throw CommandError("shift \(shift) is not an amount such as +1d, -90m or +1h30m")
        }
        if let rate, !(rate >= 0 && rate.isFinite) { throw CommandError("rate must be 0 or more") }
    }

    /// text as a date, read in zone when it gives no offset.
    public static func date(_ text: String, in zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        for format in [
            "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// A shift such as +1d, -90m or +1h30m in seconds.
    public static func seconds(_ text: String) -> Double? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86_400, "w": 604_800]
        var rest = Substring(text)
        let sign: Double = rest.first == "-" ? -1 : 1
        if rest.first == "-" || rest.first == "+" { rest = rest.dropFirst() }
        var total = 0.0
        var number = ""
        for character in rest {
            if character.isASCII, character.isNumber || character == "." {
                number.append(character)
            } else if let unit = units[character], let value = Double(number) {
                total += value * unit
                number = ""
            } else {
                return nil
            }
        }
        guard number.isEmpty, !rest.isEmpty else { return nil }
        return sign * total
    }
}

/// A change to a simulator's phone and pad state. It applies in this order:
/// reset, lowPowerMode, thermalState, the battery, memoryWarning. The
/// simulator keeps the state until it shuts down.
public struct DeviceStateChange: Sendable, Equatable {
    /// ProcessInfo.ThermalState's cases.
    public enum ThermalState: String, Codable, Sendable, CaseIterable {
        case nominal, fair, serious, critical
    }

    /// Turns Low Power Mode off, the thermal state to nominal and the
    /// battery to none, which apps read as unknown, first.
    public var reset: Bool
    public var lowPowerMode: Bool?
    public var thermalState: ThermalState?
    /// The battery's percentage, which an app reads only with the battery
    /// stand-in.
    public var batteryLevel: Int?
    /// discharging by default, or charged at 100.
    public var batteryState: StatusBarOverride.BatteryState?
    /// Sends each app in the simulator a memory warning.
    public var memoryWarning: Bool

    public init(
        reset: Bool = false, lowPowerMode: Bool? = nil, thermalState: ThermalState? = nil, batteryLevel: Int? = nil,
        batteryState: StatusBarOverride.BatteryState? = nil, memoryWarning: Bool = false
    ) {
        self.reset = reset
        self.lowPowerMode = lowPowerMode
        self.thermalState = thermalState
        self.batteryLevel = batteryLevel
        self.batteryState = batteryState
        self.memoryWarning = memoryWarning
    }

    public func validate() throws {
        guard batteryState == nil || batteryLevel != nil else {
            throw CommandError("batteryState needs batteryLevel")
        }
        guard reset || lowPowerMode != nil || thermalState != nil || batteryLevel != nil || memoryWarning else {
            throw CommandError(
                "a device state change needs reset, lowPowerMode, thermalState, batteryLevel or memoryWarning")
        }
        guard batteryLevel.map({ (0...100).contains($0) }) ?? true else {
            throw CommandError("batteryLevel runs from 0 to 100")
        }
    }
}

/// A place on Earth in decimal degrees.
public struct Coordinate: Codable, Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) throws {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw CommandError("latitude runs from -90 to 90 and longitude from -180 to 180")
        }
        self.latitude = latitude
        self.longitude = longitude
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                latitude: container.decode(Double.self, forKey: .latitude),
                longitude: container.decode(Double.self, forKey: .longitude))
        } catch let error as CommandError {
            throw DecodingError.dataCorruptedError(forKey: .latitude, in: container, debugDescription: error.message)
        }
    }
}

/// Movement along waypoints at a speed, with a location update every
/// interval seconds or every distance meters.
public struct LocationRoute: Sendable, Equatable {
    public enum Updates: Sendable, Equatable {
        case interval(Double)
        case distance(Double)
    }

    public var waypoints: [Coordinate]
    /// Meters per second.
    public var speed: Double
    public var updates: Updates

    public init(waypoints: [Coordinate], speed: Double, updates: Updates = .interval(1)) throws {
        guard waypoints.count >= 2 else { throw CommandError("a route needs at least two waypoints") }
        let step: Double
        switch updates {
        case .interval(let seconds): step = seconds
        case .distance(let meters): step = meters
        }
        guard speed > 0, speed.isFinite, step > 0, step.isFinite else {
            throw CommandError("a route's speed, interval and distance must be above 0")
        }
        self.waypoints = waypoints
        self.speed = speed
        self.updates = updates
    }
}
