import Foundation

/// The configurations run --matrix plays a plan in: every combination of
/// the values of the axes it lists, in the order of the axes here.
public struct Matrix: Sendable, Equatable {
    /// Locale identifiers, such as de_DE or ar. The language is the part
    /// before the underscore.
    public var locale: [String]?
    public var pseudo: [PseudoLanguage]?
    public var appearance: [Appearance]?
    public var orientation: [DeviceOrientation]?
    public var contentSize: [ContentSize]?

    public init(
        locale: [String]? = nil, pseudo: [PseudoLanguage]? = nil, appearance: [Appearance]? = nil,
        orientation: [DeviceOrientation]? = nil, contentSize: [ContentSize]? = nil
    ) {
        self.locale = locale
        self.pseudo = pseudo
        self.appearance = appearance
        self.orientation = orientation
        self.contentSize = contentSize
    }

    public var combinations: [MatrixCombination] {
        var combinations = [MatrixCombination()]
        func cross<T>(_ values: [T]?, _ set: (inout MatrixCombination, T) -> Void) {
            guard let values else { return }
            combinations = combinations.flatMap { combination in
                values.map { value in
                    var next = combination
                    set(&next, value)
                    return next
                }
            }
        }
        cross(locale) { $0.locale = $1 }
        cross(pseudo) { $0.pseudo = $1 }
        cross(appearance) { $0.appearance = $1 }
        cross(orientation) { $0.orientation = $1 }
        cross(contentSize) { $0.contentSize = $1 }
        return combinations
    }

    func validate() throws {
        let axes: [(String, [String]?)] = [
            ("locale", locale), ("pseudo", pseudo?.map(\.rawValue)), ("appearance", appearance?.map(\.rawValue)),
            ("orientation", orientation?.map(\.rawValue)), ("contentSize", contentSize?.map(\.rawValue)),
        ]
        guard axes.contains(where: { $0.1 != nil }) else {
            throw CommandError("a matrix lists at least one of locale, pseudo, appearance, orientation and contentSize")
        }
        for case (let axis, let values?) in axes {
            guard !values.isEmpty else { throw CommandError("\(axis) lists no values") }
            guard Set(values).count == values.count else { throw CommandError("\(axis) lists a value twice") }
        }
        for locale in locale ?? [] where !Self.isLocale(locale) {
            throw CommandError("\(locale) is not a locale identifier such as de_DE or zh-Hans_CN")
        }
    }

    /// Letters, digits, hyphens and underscores: a launch argument and a
    /// directory name can hold it.
    static func isLocale(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("_") && !text.hasPrefix("-")
            && text.unicodeScalars.allSatisfy {
                ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" || $0 == "-"
            }
    }
}

extension Matrix: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable { case locale, pseudo, appearance, orientation, contentSize }

    public init(from decoder: any Decoder) throws {
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)), in: "the matrix")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        locale = try c.decodeIfPresent([String].self, forKey: .locale)
        pseudo = try c.decodeIfPresent([PseudoLanguage].self, forKey: .pseudo)
        appearance = try c.decodeIfPresent([Appearance].self, forKey: .appearance)
        orientation = try c.decodeIfPresent([DeviceOrientation].self, forKey: .orientation)
        contentSize = try c.decodeIfPresent([ContentSize].self, forKey: .contentSize)
        do {
            try validate()
        } catch let error as CommandError {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: error.message))
        }
    }
}

/// Apple's pseudolanguages, which an app takes as launch arguments.
public enum PseudoLanguage: String, Codable, Sendable, CaseIterable {
    case none
    /// Every localized string twice over.
    case doubleLength
    /// The layout and the writing direction right to left.
    case rightToLeft

    var launchArguments: [String] {
        switch self {
        case .none: []
        case .doubleLength: ["-NSDoubleLocalizedStrings", "YES"]
        case .rightToLeft: ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        }
    }
}

/// One value of each axis a matrix lists.
public struct MatrixCombination: Codable, Sendable, Equatable {
    public var locale: String?
    public var pseudo: PseudoLanguage?
    public var appearance: Appearance?
    public var orientation: DeviceOrientation?
    public var contentSize: ContentSize?

    public init() {}

    /// The values in the matrix's order of axes, joined by hyphens: the name
    /// of the combination's directory and JUnit testsuite.
    public var name: String {
        [locale, pseudo?.rawValue, appearance?.rawValue, orientation?.rawValue, contentSize?.rawValue]
            .compactMap { $0 }.joined(separator: "-")
    }

    /// What the app takes at launch: the language and the locale, the
    /// pseudolanguage, and the content size, which an app may honour.
    public var launchArguments: [String] {
        var arguments: [String] = []
        if let locale {
            let language = locale.split(separator: "_", maxSplits: 1).first.map(String.init) ?? locale
            arguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        }
        arguments += pseudo?.launchArguments ?? []
        if let contentSize { arguments += ["-UIPreferredContentSizeCategoryName", contentSize.category] }
        return arguments
    }

    /// The steps that set the device up before the app starts: a
    /// simulator's content size, which the system and every app then use.
    public func stepsBeforeStart(simulator: Bool) -> [Step] {
        guard simulator, let contentSize else { return [] }
        return [Step(id: "matrix-contentSize", .contentSize(contentSize), isPrologue: true)]
    }

    /// The steps that set the device up once the app runs: the appearance
    /// and the orientation.
    public var stepsAfterStart: [Step] {
        [
            appearance.map { Step(id: "matrix-appearance", .appearance($0), isPrologue: true) },
            orientation.map { Step(id: "matrix-orientation", .orientation($0), isPrologue: true) },
        ].compactMap { $0 }
    }
}

extension ContentSize {
    /// UIKit's name of the category.
    var category: String {
        let size =
            switch self {
            case .extraSmall: "XS"
            case .small: "S"
            case .medium: "M"
            case .large: "L"
            case .extraLarge: "XL"
            case .extraExtraLarge: "XXL"
            case .extraExtraExtraLarge: "XXXL"
            case .accessibilityMedium: "AccessibilityM"
            case .accessibilityLarge: "AccessibilityL"
            case .accessibilityExtraLarge: "AccessibilityXL"
            case .accessibilityExtraExtraLarge: "AccessibilityXXL"
            case .accessibilityExtraExtraExtraLarge: "AccessibilityXXXL"
            }
        return "UICTContentSizeCategory" + size
    }
}
