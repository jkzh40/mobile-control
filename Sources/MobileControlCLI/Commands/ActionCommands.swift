import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

struct RunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "run", abstract: "Run a JSON plan.")

    @Argument(help: "The plan file.")
    var plan: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let url = absolute(plan)
        let decoded: Plan
        do {
            decoded = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: url))
        } catch {
            throw MobileControlError.message("cannot read the plan \(url.path): \(error)")
        }
        try execution.run(decoded.steps)
    }
}

struct TreeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree", abstract: "Print the app's accessibility tree.",
        discussion: """
            Prints one line per element worth reading: its ref, type, "label", #identifier, ="value", \
            @x,y,widthxheight in points, and disabled or selected. Pass a ref to --ref on tap, type, press \
            and the other element commands.
            """)

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    @Option(help: "The deepest level to include.")
    var maxDepth: Int?

    @Flag(help: "Only elements that take input: buttons, fields, switches, cells.")
    var interactive = false

    @Option(help: "The ref of the element whose subtree to print.")
    var root: String?

    @Option(help: "The most elements to print.")
    var maxElements: Int?

    @Flag(help: "Print the run's JSON report with the whole tree.")
    var json = false

    func run() throws {
        let report = try execution.execute(target.steps(.tree(maxDepth: maxDepth)))
        guard !json, report.succeeded, case .tree(let tree)? = report.results.last?.output else {
            try printJSON(report)
            if !report.succeeded { throw ExitCode.failure }
            return
        }
        let filter = TreeFilter(interactiveOnly: interactive, root: root, maxElements: maxElements)
        if let root, CompactTree.find(root, in: tree) == nil {
            throw MobileControlError.message("the tree has no element \(root)")
        }
        print(CompactTree.text(tree, filter: filter))
    }
}

struct WaitStableCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait-stable", abstract: "Wait until the accessibility tree holds still.")

    @OptionGroup var target: TargetOptions

    @Option(help: "Seconds the tree must hold still.")
    var quiet = 0.3

    @Option(help: "Seconds to wait before failing.")
    var timeout = 5.0

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.waitStable(quietSeconds: quiet, timeout: timeout))) }
}

struct OrientationCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "orientation", abstract: "Rotate the device, through the runner.")

    @OptionGroup var target: TargetOptions

    @Argument(help: "portrait, portraitUpsideDown, landscapeLeft, landscapeRight, faceUp or faceDown.")
    var orientation: DeviceOrientation

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.orientation(orientation))) }
}

struct TapCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Tap an element.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.tap(selection.query))) }
}

struct TapAtCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tap-at", abstract: "Tap a coordinate.")

    @OptionGroup var target: TargetOptions

    @Argument var x: Double
    @Argument var y: Double

    @Option(help: "points, pixels or normalized.")
    var space: CoordinateSpace = .points

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.tapAt(Point(x: x, y: y), space: space))) }
}

struct ElementAtCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "element-at",
        abstract: "The elements at a coordinate, outermost first, from the accessibility tree.",
        discussion: """
            Among overlapping siblings the later one wins, as it draws on top. hittable is the deepest \
            element's, when it has an identifier or label to find it by.
            """)

    @OptionGroup var target: TargetOptions

    @Argument var x: Double
    @Argument var y: Double

    @Option(help: "points, pixels or normalized.")
    var space: CoordinateSpace = .points

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.elementAt(Point(x: x, y: y), space: space))) }
}

struct TypeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type", abstract: "Tap an element and type into it, or type into the focused element.")

    @OptionGroup var target: TargetOptions

    @Argument(help: "The text to type.")
    var text: String

    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.type(selection.optionalQuery, text: text))) }
}

struct SwipeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "swipe", abstract: "Swipe the app.")

    @OptionGroup var target: TargetOptions

    @Argument(help: "up, down, left or right.")
    var direction: SwipeDirection

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.swipe(direction, on: nil))) }
}

struct DragCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "drag", abstract: "Drag between two coordinates.")

    @OptionGroup var target: TargetOptions

    @Argument var startX: Double
    @Argument var startY: Double
    @Argument var endX: Double
    @Argument var endY: Double

    @Option(help: "points, pixels or normalized.")
    var space: CoordinateSpace = .points

    @Option(help: "Seconds to press before moving.")
    var pressSeconds = 0.05

    @Option(help: "slow, default, fast, or points per second.")
    var velocity: GestureVelocity = .fast

    @Option(help: "Seconds to hold at the end before lifting.")
    var holdSeconds = 0.0

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let drag = Drag(
            from: Point(x: startX, y: startY), to: Point(x: endX, y: endY), space: space, pressSeconds: pressSeconds,
            velocity: velocity, holdSeconds: holdSeconds)
        try execution.run(target.steps(.drag(drag)))
    }
}

struct ScreenshotCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "screenshot", abstract: "Capture the screen.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.screenshot)) }
}

struct DescribeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "describe", abstract: "Save XCUITest's debug description of the app.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.describe)) }
}

struct AuditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "audit", abstract: "Run Apple's accessibility audit.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.audit)) }
}

struct KeyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "key", abstract: "Press a key on the focused element.")

    @OptionGroup var target: TargetOptions

    @Argument(help: "return, delete, tab or space.")
    var key: KeyName

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.key(key))) }
}

struct WaitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait", abstract: "Wait for an element to exist, or with --gone, to stop existing.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    @Flag(help: "Wait for the element to stop existing.")
    var gone = false

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(gone ? .waitGone(selection.query) : .wait(selection.query))) }
}

struct ExistsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "exists", abstract: "Report an element now: whether it exists, its attributes and frame.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.exists(selection.query.selector))) }
}

struct PressCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "press", abstract: "Long-press an element.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    @Option(help: "Seconds to hold.")
    var seconds = 1.0

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.press(selection.query, seconds: seconds))) }
}

struct HomeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "home", abstract: "Press the Home button.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.home)) }
}
