import Foundation

/// How see, find and waitScreen read the screen with Apple Vision. The
/// defaults here are the only ones: the CLI and the MCP tools leave a field
/// they are not given as it is.
public struct ScreenReading: Sendable, Equatable {
    /// Favours OCR speed over accuracy.
    public var fast = false
    public var languages: [String] = []
    /// The smallest text read, as a fraction of the screenshot's height.
    public var minimumTextHeight = 0.006
    /// Rectangle-based control candidates.
    public var controls = true
    /// Contour-based icon candidates, which take seconds more.
    public var icons = false
    /// Regions that stand out as objects.
    public var objects = false
    /// QR codes and barcodes, with their payloads as labels.
    public var barcodes = false

    public init() {}

    public func validate() throws {
        guard (0...1).contains(minimumTextHeight) else { throw CommandError("minimumTextHeight runs from 0 to 1") }
    }
}

/// The reading fields sit in the object of the step or tool call that reads
/// the screen, beside its other fields. A missing field keeps its default.
extension ScreenReading: Codable {
    public enum CodingKeys: String, CodingKey, CaseIterable {
        case fast, languages, minimumTextHeight, controls, icons, objects, barcodes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func optional<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let decoded = try c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        try optional(.fast, &fast)
        try optional(.languages, &languages)
        try optional(.minimumTextHeight, &minimumTextHeight)
        try optional(.controls, &controls)
        try optional(.icons, &icons)
        try optional(.objects, &objects)
        try optional(.barcodes, &barcodes)
    }
}

/// A search of the screen for text, a reference image, or both. A region in
/// space limits the search. The step fails when nothing matches.
public struct ScreenSearch: Sendable, Equatable {
    public var text: String?
    /// The path of the reference image.
    public var reference: String?
    public var region: Frame?
    public var space: CoordinateSpace = .points
    public var limit = 10
    /// The lowest fuzzy text score a match returns.
    public var minimumScore = 0.45
    /// The lowest template score a match returns.
    public var minimumTemplateScore = 0.8
    /// The reference's size on the screen, from scaleMin to scaleMax times its own.
    public var scaleMin = 0.75
    public var scaleMax = 1.5
    public var reading = ScreenReading()
    /// Writes the screenshot with a box over each match.
    public var overlay = false

    public init(text: String? = nil, reference: String? = nil) {
        self.text = text
        self.reference = reference
    }

    public func validate() throws {
        guard text?.isEmpty == false || reference?.isEmpty == false else {
            throw CommandError("find needs text, a reference or both")
        }
        guard limit > 0 else { throw CommandError("limit must be above 0") }
        guard (0...1).contains(minimumScore), (0...1).contains(minimumTemplateScore) else {
            throw CommandError("scores run from 0 to 1")
        }
        guard scaleMin > 0, scaleMax >= scaleMin else {
            throw CommandError("scaleMin must be above 0 and up to scaleMax")
        }
        try region.map(ScreenComparison.validate)
        try reading.validate()
    }
}

/// Text or an image on the screen, as a selector names it: tap, doubleTap and
/// press act at the centre of a match, wait and waitGone poll screenshots,
/// and exists reports the matches.
public struct ScreenTarget: Sendable, Equatable {
    public var text: String?
    /// The path of the reference image.
    public var image: String?
    public var region: Frame?
    public var space: CoordinateSpace = .points
    /// The lowest text or template score that counts as a match. Higher than
    /// find's, since a step acts on the match.
    public var minimumScore = 0.8

    public init(text: String? = nil, image: String? = nil) {
        self.text = text
        self.image = image
    }

    public func validate() throws {
        guard (text?.isEmpty == false) != (image?.isEmpty == false) else {
            throw CommandError("a screen selector needs \(.text) or \(.image), not both")
        }
        guard (0...1).contains(minimumScore) else { throw CommandError("\(.minimumScore) runs from 0 to 1") }
        try region.map(ScreenComparison.validate)
    }

    public var search: ScreenSearch {
        var search = ScreenSearch(text: text, reference: image)
        search.region = region
        search.space = space
        search.minimumScore = minimumScore
        search.minimumTemplateScore = minimumScore
        return search
    }
}

/// A region of the screen compared with a reference scaled to fill it. The
/// step fails when the score is below minimumScore.
public struct ScreenComparison: Sendable, Equatable {
    /// The path of the reference image.
    public var reference: String
    public var region: Frame
    public var space: CoordinateSpace = .points
    public var minimumScore = 0.8
    /// Writes the screenshot with the region boxed.
    public var overlay = false

    public init(reference: String, region: Frame) {
        self.reference = reference
        self.region = region
    }

    public func validate() throws {
        guard !reference.isEmpty else { throw CommandError("compare needs a reference") }
        guard (0...1).contains(minimumScore) else { throw CommandError("minimumScore runs from 0 to 1") }
        try Self.validate(region)
    }

    static func validate(_ region: Frame) throws {
        guard region.width > 0, region.height > 0 else { throw CommandError("a region needs a width and a height") }
    }
}

/// The whole screen compared with a baseline image, pixel by pixel, outside
/// the masks. The step fails when a larger share of the pixels than
/// maximumDifference differs, when the sizes differ, or when the baseline is
/// missing, which it then writes.
public struct ScreenAssertion: Sendable, Equatable {
    /// The path of the baseline PNG.
    public var path: String
    public var mask: [ScreenMask] = []
    /// The space of the masks' regions.
    public var space: CoordinateSpace = .points
    public var maximumDifference = defaultMaximumDifference
    public static let defaultMaximumDifference = 0.001
    /// Screenshots are taken until one matches, or timeout passes.
    public var timeout = 0.0

    public init(path: String) { self.path = path }

    public func validate() throws {
        guard !path.isEmpty else { throw CommandError("assertScreen needs a path") }
        guard (0...1).contains(maximumDifference) else { throw CommandError("maximumDifference runs from 0 to 1") }
        for case .region(let region) in mask { try ScreenComparison.validate(region) }
    }
}

/// What an assertScreen fills before it compares: the elements a selector
/// matches in the tree, or a region.
public enum ScreenMask: Sendable, Equatable {
    /// Every element the selector matches, or the one its index or ref names.
    case element(ElementSelector)
    case region(Frame)
}

extension ScreenMask: Codable {
    enum CodingKeys: String, CodingKey { case selector, region }

    public init(from decoder: any Decoder) throws {
        try decoder.rejectUnknownKeys([CodingKeys.selector.rawValue, CodingKeys.region.rawValue], in: "mask")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch (
            try c.decodeIfPresent(ElementSelector.self, forKey: .selector),
            try c.decodeIfPresent(Frame.self, forKey: .region)
        ) {
        case (let selector?, nil):
            guard selector.screen == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .selector, in: c, debugDescription: "a mask's selector finds elements, not text or an image"
                )
            }
            self = .element(selector)
        case (nil, let region?): self = .region(region)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .selector, in: c, debugDescription: "a mask needs a selector or a region, not both")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .element(let selector): try c.encode(selector, forKey: .selector)
        case .region(let region): try c.encode(region, forKey: .region)
        }
    }
}

/// A wait on the screen's pixels: for the first scene that settles, or that
/// shows text, or no longer shows it when gone is set. The step fails at
/// timeout.
public struct ScreenWait: Sendable, Equatable {
    public var text: String?
    public var gone = false
    /// The lowest fuzzy text score that counts as a match.
    public var minimumScore = 0.8
    /// Seconds without a change before the screen counts as settled.
    public var quiet = 0.3
    /// Seconds of change after which the newest frame is taken anyway.
    public var longest = 2.0
    public var timeout = 10.0
    public var reading = ScreenReading()

    public init(text: String? = nil, gone: Bool = false) {
        self.text = text
        self.gone = gone
    }

    public func validate() throws {
        if gone, text == nil { throw CommandError("gone needs text") }
        guard (0...1).contains(minimumScore) else { throw CommandError("minimumScore runs from 0 to 1") }
        guard quiet > 0, longest >= quiet else { throw CommandError("quiet must be above 0 and up to longest") }
        guard timeout > 0 else { throw CommandError("timeout must be above 0") }
        try reading.validate()
    }
}

extension Plan {
    /// The plan with each relative reference image path, the path of each
    /// plan it runs, of each app it installs, of each push payload, of each
    /// media file, of each tree template, of each baseline and of each
    /// step's screenshot, resolved against directory, the plan file's.
    public func resolvingReferences(relativeTo directory: URL) -> Plan {
        func resolved(_ path: String) -> String {
            path.hasPrefix("/") ? path : directory.appending(path: path).standardizedFileURL.path
        }
        func resolving(_ command: Command) -> Command {
            switch command {
            case .find(var search):
                search.reference = search.reference.map(resolved)
                return .find(search)
            case .compare(var comparison):
                comparison.reference = resolved(comparison.reference)
                return .compare(comparison)
            case .runPlan(var call):
                call.path = resolved(call.path)
                return .runPlan(call)
            case .install(let path): return .install(path: resolved(path))
            case .addMedia(let paths): return .addMedia(paths: paths.map(resolved))
            case .assertScreen(var assertion):
                assertion.path = resolved(assertion.path)
                return .assertScreen(assertion)
            case .assertTree(.path(let path), let timeout): return .assertTree(.path(resolved(path)), timeout: timeout)
            case .push(let bundleIdentifier, .path(let path)):
                return .push(bundleIdentifier: bundleIdentifier, .path(resolved(path)))
            case .resetApp(let bundleIdentifier, let path?):
                return .resetApp(bundleIdentifier: bundleIdentifier, path: resolved(path))
            case let command:
                guard var selector = command.selector, let image = selector.screen?.image else { return command }
                selector.screen?.image = resolved(image)
                return command.replacingSelector(with: selector)
            }
        }
        var plan = self
        func resolving(_ step: inout Step) {
            step.command = resolving(step.command)
            step.screenshot = step.screenshot.map(resolved)
        }
        for index in plan.commands.indices { resolving(&plan.commands[index]) }
        for index in plan.finally.indices { resolving(&plan.finally[index]) }
        return plan
    }
}
