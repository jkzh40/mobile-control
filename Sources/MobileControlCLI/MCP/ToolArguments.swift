import Foundation
import MobileControlCore
import MobileControlKit

/// A tool's arguments as one type. keys lists every key it decodes, and an
/// argument outside them fails the call, so that a typo does not fall back to
/// a default. A nil field takes the default of the Core or Kit type it feeds.
protocol ToolArguments: Decodable {
    static var keys: Set<String> { get }
}

private struct Strict<T: ToolArguments>: Decodable {
    let value: T

    init(from decoder: any Decoder) throws {
        try decoder.rejectUnknownKeys(T.keys, in: "the tool's arguments")
        value = try T(from: decoder)
    }
}

extension JSONValue {
    func arguments<T: ToolArguments>(_ type: T.Type) throws -> T { try decode(Strict<T>.self).value }
}

struct QueryArguments: ToolArguments {
    var query: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case query }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct DeviceArguments: ToolArguments {
    var device: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case device }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct AppsArguments: ToolArguments {
    var device: String?
    var query: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case device, query }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct SessionArguments: ToolArguments {
    var device: String?
    var deviceLog: Bool?

    var options: SessionOptions {
        var options = SessionOptions()
        if let deviceLog { options.recordsDeviceLog = deviceLog }
        return options
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case device, deviceLog }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

enum TreeFormat: String, Decodable {
    case text, json
}

/// A plan given inline. Without initialState, waitsForIdle or reportsChanges
/// it takes a shortcut's: activate, idle waits on, and changes reported.
/// launchConsole implies initialState launch, as --console does.
struct RunStepsArguments: ToolArguments {
    var device: String?
    var bundleIdentifier: String
    var initialState: InitialState?
    var launchArguments: [String]?
    var launchEnvironment: [String: String]?
    var launchConsole: Bool?
    var waitsForIdle: Bool?
    var reportsChanges: Bool?
    var failureContext: FailureContext?
    var treeFormat: TreeFormat?
    var variables: [String: String]?
    var secrets: [String]?
    var trace: String?
    var steps: [Step]

    func plan() throws -> Plan {
        var plan = Plan(
            bundleIdentifier: bundleIdentifier, reportsChanges: Plan.interactiveReportsChanges,
            failureContext: Plan.interactiveFailureContext, commands: steps)
        if launchConsole == true {
            guard initialState ?? .launch == .launch else {
                throw MobileControlError.message("launchConsole needs initialState launch")
            }
            plan.initialState = .launch
        }
        if let initialState { plan.initialState = initialState }
        if let launchArguments { plan.launchArguments = launchArguments }
        if let launchEnvironment { plan.launchEnvironment = launchEnvironment }
        if let launchConsole { plan.launchConsole = launchConsole }
        if let waitsForIdle { plan.waitsForIdle = waitsForIdle }
        if let reportsChanges { plan.reportsChanges = reportsChanges }
        if let failureContext { plan.failureContext = failureContext }
        return plan
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, bundleIdentifier, initialState, launchArguments, launchEnvironment, launchConsole, waitsForIdle
        case reportsChanges, failureContext, treeFormat, variables, secrets, trace, steps
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct ScreenshotArguments: ToolArguments {
    var device: String?
    var bundleIdentifier: String?
    var maxSize: Int?
    var ref: String?
    var region: Frame?

    func steps(_ crop: ScreenshotCrop) throws -> [Step] {
        guard let bundleIdentifier else {
            guard ref == nil else { throw MobileControlError.message("ref needs the bundleIdentifier of its tree") }
            return crop.commands.map { Step($0) }
        }
        return Plan.steps(crop.commands, on: bundleIdentifier)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case device, bundleIdentifier, maxSize, ref, region }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct TreeArguments: ToolArguments {
    var device: String?
    var bundleIdentifier: String
    var maxDepth: Int?
    var interactive: Bool?
    var root: String?
    var maxElements: Int?
    var actions: Bool?
    var format: TreeFormat?
    var template: Bool?

    var filter: TreeFilter {
        var filter = TreeFilter(root: root, maxElements: maxElements)
        if let interactive { filter.interactiveOnly = interactive }
        return filter
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, bundleIdentifier, maxDepth, interactive, root, maxElements, actions, format, template
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct RecordingArguments: ToolArguments {
    var device: String?
    var quality: Double?
    var fps: Double?

    func request() throws -> FrameRequest {
        try FrameRequest(
            quality: quality ?? FrameRequest.defaultQuality, framesPerSecond: fps ?? FrameRequest.defaultFramesPerSecond
        )
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case device, quality, fps }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct ClipArguments: ToolArguments {
    var video: String
    var from: Double
    var to: Double

    enum CodingKeys: String, CodingKey, CaseIterable { case video, from, to }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct RunPlanArguments: ToolArguments {
    var device: String?
    var path: String
    var variables: [String: String]?
    var secrets: [String]?
    var verbose: Bool?
    var updateBaselines: Bool?
    var measure: Bool?
    var screenshotEach: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, path, variables, secrets, verbose, updateBaselines, measure, screenshotEach
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct DiffRunsArguments: ToolArguments {
    var a: String
    var b: String
    var output: String?
    var mask: [ScreenMask]?
    var space: CoordinateSpace?
    var maximumDifference: Double?
    var frameTolerance: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case a, b, output, mask, space, maximumDifference, frameTolerance
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))

    var differ: RunDiff {
        var differ = RunDiff()
        differ.masks = mask ?? []
        if let space { differ.space = space }
        if let maximumDifference { differ.maximumDifference = maximumDifference }
        if let frameTolerance { differ.frameTolerance = frameTolerance }
        return differ
    }
}

struct CrawlArguments: ToolArguments {
    var device: String?
    var bundleIdentifier: String
    var deny: String?
    var maxScreens: Int?
    var maxDepth: Int?
    var seconds: Double?
    var variables: [String: String]?
    var output: String?
    var checkPlans: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, bundleIdentifier, deny, maxScreens, maxDepth, seconds, variables, output, checkPlans
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))

    func options() throws -> CrawlOptions {
        CrawlOptions(
            bundleIdentifier: bundleIdentifier,
            rules: try CrawlRules(deny: deny, variables: variables ?? [:]),
            maxScreens: maxScreens ?? CrawlOptions.defaultMaxScreens,
            maxDepth: maxDepth ?? CrawlOptions.defaultMaxDepth,
            seconds: seconds ?? CrawlOptions.defaultSeconds, output: absolute(output ?? CrawlOptions.defaultOutput),
            checksPlans: checkPlans == true)
    }
}

struct DeepLinksArguments: ToolArguments {
    var device: String?
    var bundleIdentifier: String?
    var urls: [String]?
    var fromApp: String?
    var output: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, bundleIdentifier, urls, fromApp, output
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))

    func options() throws -> DeepLinkOptions {
        guard let bundleIdentifier, let urls else {
            throw MobileControlError.message("give bundleIdentifier and urls, or fromApp")
        }
        return DeepLinkOptions(
            bundleIdentifier: bundleIdentifier, urls: try LinksFile.urls(in: urls.joined(separator: "\n")),
            output: absolute(output ?? DeepLinkOptions.defaultOutput))
    }
}

/// A watch through MCP blocks the call, so it is bounded: a client waits for
/// the reply, and each scene costs the model its text.
struct WatchArguments: ToolArguments {
    static let longestSeconds = 60.0
    static let mostScenes = 20
    var device: String?
    var seconds: Double
    var scenes: Int
    var quiet: Double?
    var longest: Double?
    var images: Bool?
    var reading: ScreenReading

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        seconds = try c.decode(Double.self, forKey: .seconds)
        scenes = try c.decode(Int.self, forKey: .scenes)
        quiet = try c.decodeIfPresent(Double.self, forKey: .quiet)
        longest = try c.decodeIfPresent(Double.self, forKey: .longest)
        images = try c.decodeIfPresent(Bool.self, forKey: .images)
        reading = try ScreenReading(from: decoder)
        do {
            try reading.validate()
        } catch let error as CommandError {
            throw MobileControlError.message(error.message)
        }
    }

    func thresholds() throws -> ChangeGate.Thresholds {
        guard seconds > 0, seconds <= Self.longestSeconds else {
            throw MobileControlError.message("seconds runs above 0 to \(Int(Self.longestSeconds))")
        }
        guard (1...Self.mostScenes).contains(scenes) else {
            throw MobileControlError.message("scenes runs from 1 to \(Self.mostScenes)")
        }
        var thresholds = ChangeGate.Thresholds()
        if let quiet { thresholds.settle = quiet }
        if let longest { thresholds.longest = longest }
        guard thresholds.settle > 0, thresholds.longest >= thresholds.settle else {
            throw MobileControlError.message("quiet must be above 0 and up to longest")
        }
        return thresholds
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case device, seconds, scenes, quiet, longest, images }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue)).union(
        ScreenReading.CodingKeys.allCases.map(\.rawValue))
}

struct ReportArguments: ToolArguments {
    var device: String?
    var run: String?
    var lastRun: Bool?
    var seq: Int?
    var seconds: Double?
    var output: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case device, run, lastRun, seq, seconds, output }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

struct JournalArguments: ToolArguments {
    struct Mark: Decodable {
        var edge: JournalMark.Edge
        var name: String

        init(from decoder: any Decoder) throws {
            try decoder.rejectUnknownKeys(Set(JournalMark.Edge.allCases.map(\.rawValue)), in: "a mark")
            let container = try decoder.singleValueContainer()
            let edges = try container.decode([String: String].self)
            guard edges.count == 1, let (key, name) = edges.first, let edge = JournalMark.Edge(rawValue: key) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "a mark is {\"start\": name} or {\"stop\": name}")
            }
            self.edge = edge
            self.name = name
        }
    }

    var device: String?
    var exportPlan: String?
    var run: String?
    var lastRun: Bool?
    var marked: String?
    var keepReads: Bool?
    var since: Int?
    var lastSteps: Int?
    var mark: Mark?
    var note: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case device, exportPlan, run, lastRun, marked, keepReads, since, lastSteps, mark, note
    }
    static let keys = Set(CodingKeys.allCases.map(\.rawValue))
}

/// A tool that runs one command: its arguments are the command's fields,
/// the device, and for an app's tool, the bundle identifier, which brings the
/// app forward first.
struct CommandArguments {
    static let envelope: Set<String> = ["device", "bundleIdentifier"]

    var device: String?
    var bundleIdentifier: String?
    var command: Command

    /// Without app, a bundleIdentifier is an unknown key.
    init(_ action: String, from arguments: JSONValue, app: Bool, except: Set<String> = []) throws {
        guard case .object(var fields) = arguments else {
            throw MobileControlError.message("the tool's arguments are an object")
        }
        device = try fields.removeValue(forKey: "device")?.decode(String.self)
        if app { bundleIdentifier = try fields.removeValue(forKey: "bundleIdentifier")?.decode(String.self) }
        for key in except { fields[key] = nil }
        fields["action"] = .string(action)
        command = try JSONValue.object(fields).decode(Command.self)
    }

    static func keys(_ actions: String..., app: Bool) -> Set<String> {
        let fields = actions.map { Command.fieldNames(of: $0) ?? [] }.reduce(Set(), { $0.union($1) })
        return fields.union(app ? envelope : ["device"])
    }
}
