import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit
import UniformTypeIdentifiers

struct RunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run", abstract: "Run JSON plans.",
        discussion: """
            Runs the plans one after another in one session, and exits 1 when any fails. Prints the report, or \
            an array of reports for several plans. Reads a plan from standard input when the file is -. Its \
            references then resolve from here. ${NAME} in the plans' strings takes the value of --var \
            NAME=value, or else of the environment. A result shows the value of a --secret NAME as ${NAME}. \
            With --update-baselines, an assertScreen step whose screen differs from its baseline writes the \
            screen as the baseline and passes. With --measure, each tap, doubleTap, press, tapAt and gesture \
            reports the screen's response to its touch, as a step with measure does. With --matrix, each plan \
            plays once in each combination of the matrix's locales, pseudolanguages, appearances, orientations \
            and content sizes, in one session, each into a directory named by the combination's values. With \
            --repeat N, each plan plays N times in one session, each from a fresh launch unless \
            --no-fresh-launch, each into a directory repeat-<n>. The run then prints, per plan, each step's \
            failure rate and errors, and the median and range of its seconds, response and settled. --memory, \
            on a simulator, adds the app's footprint after each repeat, its growth a repeat, and what leaks \
            finds at the end, whose report goes to leaks.txt. With --screenshot-each, each step after the \
            prologue leaves NN-<id>-after.png and NN-<id>-after.json, the screen and the tree after it, which \
            diff compares between two runs. A plan with devices starts or reuses a session on each, and plays \
            each step on the device it names after the step before it. It runs as the only plan, without \
            --device, --matrix, --repeat, --video, --screenshot and --trace. With --trace, xctrace records an \
            Instruments trace of the plan's app on a device, which must be development-signed, into trace.trace \
            in the run's directory, and each step's start and end on the trace's timeline into trace-steps.json. \
            It launches the app when the plan's initialState is launch or the app does not run, and attaches to \
            it otherwise. The run waits for xctrace to save the trace. With --repeat or --matrix, each run \
            records its own.
            """)

    @Argument(help: "The plan files, or - for standard input.")
    var plans: [String]

    @Option(help: "Write a JUnit XML report: a testsuite per plan and a testcase per step.")
    var junit: String?

    @Flag(help: "Rewrite the baseline of each assertScreen step whose screen differs from it.")
    var updateBaselines = false

    @Flag(help: "Measure the screen's response to each step that touches it.")
    var measure = false

    @Flag(help: "Capture the screenshot and the tree after each step, for diff.")
    var screenshotEach = false

    @Option(
        help: ArgumentHelp(
            "Record an Instruments trace of the plan's app with this template, such as \"Time Profiler\".",
            valueName: "template"))
    var trace: String?

    @Option(help: "A matrix file: play each plan once in each combination of its axes' values.")
    var matrix: String?

    @Option(
        name: .customLong("repeat"),
        help: "Play each plan this many times, and report each step's failure rate and the spread of its timing.")
    var repetitions: Int?

    @Flag(inversion: .prefixedNo, help: "With --repeat, launch the app afresh before each repeat.")
    var freshLaunch = true

    @Flag(help: "With --repeat on a simulator, read the app's memory footprint after each repeat, then run leaks.")
    var memory = false

    @OptionGroup var variables: VariableOptions
    @OptionGroup var execution: ExecutionOptions

    func validate() throws {
        if plans.filter({ $0 == "-" }).count > 1 { throw ValidationError("give standard input as - once") }
        if let repetitions {
            guard repetitions > 0 else { throw ValidationError("--repeat must be 1 or more") }
            if matrix != nil { throw ValidationError("--repeat and --matrix exclude each other") }
        } else {
            if !freshLaunch { throw ValidationError("--no-fresh-launch goes with --repeat") }
            if memory { throw ValidationError("--memory goes with --repeat") }
        }
    }

    func run() throws {
        let values = try variables.values()
        let loaded = try plans.map { plan in
            let decoded =
                plan == "-"
                ? try Plan.decode(
                    FileHandle.standardInput.readDataToEndOfFile(), source: "standard input",
                    referencesIn: absolute("."))
                : try Plan.read(absolute(plan))
            var run = try decoded.run(
                variables: values, secrets: Set(variables.secrets), file: plan == "-" ? nil : absolute(plan))
            run.updatesBaselines = updateBaselines
            run.measures = measure
            run.capturesEachStep = screenshotEach
            run.traceTemplate = trace
            return (app: decoded.bundleIdentifier, run: run)
        }
        let runs = loaded.map(\.run)
        if let devices = runs.first(where: { !$0.devices.isEmpty })?.devices {
            try runAcross(devices, runs)
            return
        }
        if let repetitions {
            try repeating(loaded, Repetition(times: repetitions, freshLaunch: freshLaunch))
            return
        }
        let reports: [Report]
        let names: [String]
        if let matrix {
            (reports, names) = try sweep(runs, over: try Matrix.read(absolute(matrix)))
        } else {
            reports = try execution.execute(runs, names: plans)
            names = plans
        }
        if let junit {
            let xml = JUnitReport.xml(Array(zip(names, reports)).map { (name: $0, report: $1) })
            try Data(xml.utf8).write(to: absolute(junit))
        }
        if reports.count == 1 { try printJSON(reports[0]) } else { try printJSON(reports) }
        if !reports.allSatisfy(\.succeeded) { throw ExitCode.failure }
    }

    /// Plays the one plan, whose devices are devices, across their sessions.
    private func runAcross(_ devices: [String: String], _ runs: [PlanRun]) throws {
        let excluded = [
            (runs.count > 1, "other plans"), (execution.destination.device != nil, "--device"),
            (matrix != nil, "--matrix"), (repetitions != nil, "--repeat"), (execution.video, "--video"),
            (execution.screenshot, "--screenshot"), (trace != nil, "--trace"),
        ].filter(\.0).map(\.1)
        if !excluded.isEmpty {
            throw ValidationError(
                "a plan with devices runs on its own devices, alone: drop \(excluded.joined(separator: ", "))")
        }
        let destination = execution.destination
        let across = try RunDevices.configured(devices, projectRoot: destination.projectRoot, team: destination.team)
        let report = try StopSignals.during {
            try across.run(
                runs[0], options: execution.session.lingeringOptions(), artifacts: execution.output.map(absolute))
        }
        if let junit {
            try Data(JUnitReport.xml([(name: plans[0], report: report)]).utf8).write(to: absolute(junit))
        }
        try printJSON(report)
        if !report.succeeded { throw ExitCode.failure }
    }

    /// Plays each plan repetition's times and prints a RepeatReport per plan.
    private func repeating(_ loaded: [(app: String, run: PlanRun)], _ repetition: Repetition) throws {
        let automation = try execution.destination.automation()
        if memory, automation.device.kind != .simulator {
            throw MobileControlError.message(
                "--memory reads the memory of a simulator's app: \(automation.device.name) is a device")
        }
        let repeated = RepeatedPlans(
            loaded.enumerated().map { index, plan in
                RepeatedPlans.Plan(name: plans[index], app: plan.app, run: plan.run, directory: directoryPrefix(index))
            }, repetition: repetition)
        let played = try repeated.play(memory: memory ? .simulator(automation.device) : nil) {
            runs, directories, afterEach in
            try execution.execute(runs, directories: directories, on: automation, afterEach: afterEach)
        }
        let summaries = played.map(\.report)
        if let junit {
            let suites = played.flatMap { plan in
                plan.repeats.enumerated().map { (name: "\(plan.report.plan) repeat \($0 + 1)", report: $1) }
            }
            try Data(JUnitReport.xml(suites).utf8).write(to: absolute(junit))
        }
        if summaries.count == 1 { try printJSON(summaries[0]) } else { try printJSON(summaries) }
        if !summaries.allSatisfy(\.succeeded) { throw ExitCode.failure }
    }

    /// The directory of a plan's runs among several: its position and name.
    private func directoryPrefix(_ index: Int) -> String {
        plans.count == 1
            ? "" : "\(index + 1)-\(URL(fileURLWithPath: plans[index]).deletingPathExtension().lastPathComponent)/"
    }

    /// Plays each run in each combination, plan by plan, and returns the
    /// reports with their JUnit testsuite names: the plan and the
    /// combination's name.
    private func sweep(_ runs: [PlanRun], over matrix: Matrix) throws -> (reports: [Report], names: [String]) {
        let automation = try execution.destination.automation()
        let simulator = automation.device.kind == .simulator
        var swept: [(run: PlanRun, combination: MatrixCombination, directory: String, name: String)] = []
        for (index, (run, plan)) in zip(runs, plans).enumerated() {
            let prefix = directoryPrefix(index)
            for combination in matrix.combinations {
                swept.append(
                    (
                        try run.sweeping(combination, simulator: simulator), combination, prefix + combination.name,
                        "\(plan) \(combination.name)"
                    ))
            }
        }
        var reports = try execution.execute(swept.map(\.run), directories: swept.map(\.directory), on: automation)
        for index in reports.indices { reports[index].combination = swept[index].combination }
        return (reports, swept.map(\.name))
    }
}

struct StepsCommand: ParsableCommand {
    static let actionsWithoutShortcut: Set<String> = [
        "activate", "assert", "assertLayout", "assertScreen", "assertTree", "doubleTap", "forceClose", "gesture",
        "idleWaits", "launch", "pause", "runPlan", "target", "terminate",
    ]

    static let configuration = CommandConfiguration(
        commandName: "steps", abstract: "Run steps given as JSON on an app.",
        discussion: """
            Takes a JSON array of steps, each {"action": ..., fields}, as a plan's commands are written. It is \
            the counterpart of the MCP tool run_steps. These actions have no shortcut: \
            \(actionsWithoutShortcut.sorted().joined(separator: ", ")). ${NAME} in the steps' strings takes \
            the value of --var NAME=value, or else of the environment. A result shows the value of a --secret \
            NAME as ${NAME}.
            """)

    @OptionGroup var target: TargetOptions

    @Argument(help: #"A JSON array of steps, such as '[{"action": "doubleTap", "selector": {"ref": "e12"}}]'."#)
    var steps: String

    @OptionGroup var variables: VariableOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let decoded: [Step]
        do {
            decoded = try JSONDecoder().decode([Step].self, from: Data(steps.utf8))
        } catch {
            throw MobileControlError.message("cannot read the steps: \(error)")
        }
        let plan = target.plan(decoded).resolvingReferences(relativeTo: absolute("."))
        try execution.run(try plan.run(variables: try variables.values(), secrets: Set(variables.secrets)))
    }
}

struct TreeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree", abstract: "Print the app's accessibility tree.",
        discussion: """
            Prints one line per element worth reading: its ref, type, "label", #identifier, ="value", \
            @x,y,widthxheight in points, and disabled or selected. With --actions, a line ends with \
            actions= and the element's accessibility actions, which accessibility-action performs. Pass a ref \
            to --ref on tap, type, press and the other element commands. --template prints the lines as an \
            assertTree step's template: without refs and frames, with whole labels and values.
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

    @Flag(help: "Read each element's accessibility actions, such as a row's Delete. Costs 2 to 3 ms an element.")
    var actions = false

    @Flag(help: "Print the run's JSON report with the whole tree.")
    var json = false

    @Flag(help: "Print the tree as an assertTree template: without refs and frames, with whole texts.")
    var template = false

    func validate() throws {
        if template, json { throw ValidationError("--template and --json exclude each other") }
    }

    func run() throws {
        let report = try execution.execute(target.steps(.tree(maxDepth: maxDepth, actions: actions)))
        guard !json, report.succeeded, case .tree(let tree)? = report.results.last?.output else {
            try printJSON(report)
            if !report.succeeded { throw ExitCode.failure }
            return
        }
        let filter = TreeFilter(interactiveOnly: interactive, root: root, maxElements: maxElements)
        if let root, CompactTree.find(root, in: tree) == nil {
            throw MobileControlError.message("the tree has no element \(root)")
        }
        print(template ? TreeTemplate.text(tree, filter: filter) : CompactTree.text(tree, filter: filter))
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

    func run() throws { try execution.run(target.steps(.tap(try selection.query()))) }
}

struct TapAtCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tap-at", abstract: "Tap a coordinate.")

    @OptionGroup var target: TargetOptions

    @Argument var x: Double
    @Argument var y: Double

    @Option(help: "points, pixels or normalized.")
    var space: CoordinateSpace = .points

    @Option(name: .customLong("from-screenshot"), help: ArgumentHelp(Self.screenshotHelp, valueName: "path"))
    var fromScreenshot: String?

    @OptionGroup var execution: ExecutionOptions

    static let screenshotHelp =
        "The screenshot the coordinates came from. Fails without touching when the screen now differs there."

    func run() throws {
        let tap = Step(.tapAt(Point(x: x, y: y), space: space), screenshot: fromScreenshot.map { absolute($0).path })
        try execution.run(target.plan([tap]).steps)
    }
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

    @Argument(help: "The text to type. With --clear, it may be left out to only empty the field.")
    var text: String?

    @Flag(help: "Delete what the field holds before typing.")
    var clear = false

    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func validate() throws {
        guard text != nil || clear else { throw ValidationError("give the text to type, or --clear") }
    }

    func run() throws {
        let command = Command.type(selection.optionalQuery, text: text ?? "", clear: clear)
        try execution.run(target.steps(try screenChecked(command)))
    }
}

private func screenChecked(_ command: Command) throws -> Command {
    do {
        try command.checkScreenSelector()
    } catch let error as CommandError {
        throw SelectorOptions.validationError(error)
    }
    return command
}

struct SwipeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swipe", abstract: "Swipe the app, or with an element option, the element.")

    @OptionGroup var target: TargetOptions

    @Argument(help: "up, down, left or right.")
    var direction: SwipeDirection

    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        try execution.run(target.steps(try screenChecked(.swipe(direction, on: selection.optionalQuery?.selector))))
    }
}

struct ScrollToCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scroll-to", abstract: "Swipe until an element shows.",
        discussion: """
            Swipes the --within-* element, or the app, until a snapshot shows the element with its centre inside \
            it. Fails after --max-swipes, or when a swipe changes nothing: the end of the content.
            """)

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    @Option(help: "The swipe's direction: up shows what is below.")
    var direction: SwipeDirection = .up

    @Option(help: "The most swipes.")
    var maxSwipes = 10

    @OptionGroup var execution: ExecutionOptions

    func validate() throws {
        guard maxSwipes >= 1 else { throw ValidationError("--max-swipes must be 1 or more") }
    }

    func run() throws {
        let command = Command.scrollTo(try selection.query().selector, direction: direction, maxSwipes: maxSwipes)
        try execution.run(target.steps(try screenChecked(command)))
    }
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

    @Option(
        name: .customLong("from-screenshot"), help: ArgumentHelp(TapAtCommand.screenshotHelp, valueName: "path"))
    var fromScreenshot: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let drag = Drag(
            from: Point(x: startX, y: startY), to: Point(x: endX, y: endY), space: space, pressSeconds: pressSeconds,
            velocity: velocity, holdSeconds: holdSeconds)
        let step = Step(.drag(drag), screenshot: fromScreenshot.map { absolute($0).path })
        try execution.run(target.plan([step]).steps)
    }
}

struct ScreenshotCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "screenshot", abstract: "Capture the screen.",
        discussion: """
            Writes the full PNG. --ref, --region, --max-size or --jpeg also write the screenshot cropped, scaled \
            or as JPEG next to it, and the report's last result names that file.
            """)

    @OptionGroup var target: TargetOptions

    @Option(help: "Crop to this element of the last tree, such as e12.")
    var ref: String?

    @Option(parsing: .upToNextOption, help: "Crop to x y width height in points.")
    var region: [Double] = []

    @Option(help: "The long edge in pixels.")
    var maxSize: Int?

    @Flag(help: "Write a JPEG instead of a PNG.")
    var jpeg = false

    @OptionGroup var execution: ExecutionOptions

    private var reshapes: Bool { ref != nil || !region.isEmpty || maxSize != nil || jpeg }

    func validate() throws {
        guard region.isEmpty || region.count == 4 else { throw ValidationError("--region takes x y width height") }
        if reshapes, execution.screenshot {
            throw ValidationError("--screenshot goes with none of --ref, --region, --max-size and --jpeg")
        }
        _ = try crop()
    }

    private func crop() throws -> ScreenshotCrop {
        do {
            return try ScreenshotCrop(
                ref: ref,
                region: region.count == 4
                    ? Frame(x: region[0], y: region[1], width: region[2], height: region[3]) : nil,
                longEdge: maxSize ?? 0, type: jpeg ? .jpeg : .png)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }

    func run() throws {
        guard reshapes else { return try execution.run(target.steps(.screenshot)) }
        let crop = try crop()
        var report = try execution.execute(target.plan(crop.commands.map { Step($0) }).steps)
        if report.succeeded {
            let (screenshot, image) = try crop.image(from: report)
            let extensionName = jpeg ? "jpg" : "png"
            let file = URL(fileURLWithPath: screenshot).deletingPathExtension()
            let written = file.deletingLastPathComponent().appending(
                path: "\(file.lastPathComponent)-cropped.\(extensionName)")
            try image.data.write(to: written)
            report.results[report.results.count - 1].output = .artifact(
                Artifact(fileExtension: extensionName, path: written.path))
        }
        try printJSON(report)
        if !report.succeeded { throw ExitCode.failure }
    }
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

struct HideKeyboardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "hide-keyboard", abstract: "Hide the software keyboard with its hide key.",
        discussion: "An iPhone keyboard has no hide key, and the command fails there with the keyboard's keys.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.hideKeyboard)) }
}

struct AccessibilityActionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "accessibility-action",
        abstract: "Perform an element's accessibility action, such as a row's Delete.",
        discussion: """
            The action is one of the element's accessibility custom actions, which tree --actions lists. \
            VoiceOver offers the same actions in its rotor. An element without an action of that name fails the \
            command, which lists the element's actions.
            """)

    @OptionGroup var target: TargetOptions

    @Argument(help: "The action's name, as tree --actions shows it, such as Delete.")
    var name: String

    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        try execution.run(target.steps(try screenChecked(.accessibilityAction(try selection.query(), name: name))))
    }
}

struct AdjustCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "adjust", abstract: "Scroll a picker wheel to a value, or move a slider to a position.",
        discussion: """
            Give --to for a pickerWheel or --position for a slider. The command fails when the element is \
            neither, or does not reach the value or position, and names what it reached. A date picker in wheel \
            style is one pickerWheel per column.
            """)

    @OptionGroup var target: TargetOptions

    @Option(name: .customLong("to"), help: "The text of the row the picker wheel scrolls to.")
    var value: String?

    @Option(help: "The slider's position, from 0 to 1.")
    var position: Double?

    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func validate() throws {
        guard (value == nil) != (position == nil) else {
            throw ValidationError("give --to for a picker wheel or --position for a slider")
        }
        if let position, !(0...1).contains(position) { throw ValidationError("--position must be from 0 to 1") }
    }

    func run() throws {
        let adjustment: Adjustment
        if let value {
            adjustment = .value(value)
        } else if let position {
            adjustment = .position(position)
        } else {
            preconditionFailure("validate requires --to or --position")
        }
        try execution.run(target.steps(try screenChecked(.adjust(try selection.query(), adjustment))))
    }
}

struct WaitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait", abstract: "Wait for an element to exist, or with --gone, to stop existing.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    @Flag(help: "Wait for the element to stop existing.")
    var gone = false

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        try execution.run(target.steps(gone ? .waitGone(try selection.query()) : .wait(try selection.query())))
    }
}

struct ExistsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "exists", abstract: "Report an element now: whether it exists, its attributes and frame.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions
    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.exists(try selection.query().selector))) }
}

struct PressCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "press", abstract: "Long-press an element.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    @Option(help: "Seconds to hold.")
    var seconds = 1.0

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run(target.steps(.press(try selection.query(), seconds: seconds))) }
}
