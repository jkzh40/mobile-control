import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

struct CrawlCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "crawl", abstract: "Walk an app's screens and write a map with findings and plans.",
        discussion: """
            Launches the app and walks its screens breadth first: it taps each button, link, cell, tab and menu \
            item the screen shows, and types into a field that a --var names by its identifier, label or \
            placeholder. On each screen it has not seen, it saves a screenshot, runs the accessibility audit and \
            keeps the app's log errors. It writes graph.json, screens/<id>.png and plans/<id>.json, a plan that \
            launches the app and reaches the screen, into --output. A crash's path goes into \
            plans/crash-<edge>.json. It never taps a label or identifier that the default deny pattern or --deny \
            matches. With --check-plans, it exits 1 when a plan does not reach its screen. Default deny pattern: \
            \(CrawlRules.defaultDeny)
            """)

    @Argument(help: "The installed app's bundle identifier.")
    var bundleIdentifier: String

    @Option(help: "A regular expression of labels and identifiers never to tap, besides the default ones.")
    var deny: String?

    @Option(help: "Stop once the crawl has found this many screens.")
    var maxScreens = CrawlOptions.defaultMaxScreens

    @Option(help: "Walk no further than this many actions from the first screen.")
    var maxDepth = CrawlOptions.defaultMaxDepth

    @Option(help: "Stop after this many seconds.")
    var seconds = CrawlOptions.defaultSeconds

    @Option(
        name: .customLong("var"),
        help: ArgumentHelp(
            "Text to type into the field whose identifier, label or placeholder is NAME.", valueName: "NAME=value"))
    var assignments: [String] = []

    @Option(help: "The directory to write into.")
    var output = CrawlOptions.defaultOutput

    @Flag(help: "Replay each screen's plan after the crawl, and check that it ends on the screen.")
    var checkPlans = false

    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags

    func validate() throws {
        if maxScreens < 1 { throw ValidationError("--max-screens must be at least 1") }
        if maxDepth < 0 { throw ValidationError("--max-depth must not be negative") }
        if seconds <= 0 { throw ValidationError("--seconds must be positive") }
        _ = try variables()
    }

    private func variables() throws -> [String: String] {
        var values: [String: String] = [:]
        for assignment in assignments {
            guard let equals = assignment.firstIndex(of: "="), equals != assignment.startIndex else {
                throw ValidationError("--var \(assignment) is not NAME=value")
            }
            values[String(assignment[..<equals])] = String(assignment[assignment.index(after: equals)...])
        }
        return values
    }

    func run() throws {
        let options = CrawlOptions(
            bundleIdentifier: bundleIdentifier, rules: try CrawlRules(deny: deny, variables: try variables()),
            maxScreens: maxScreens, maxDepth: maxDepth, seconds: seconds, output: absolute(output),
            checksPlans: checkPlans)
        let crawler = Crawler(
            automation: try destination.automation(), options: options, session: session.lingeringOptions())
        let report = try StopSignals.during { try crawler.run() }
        try printJSON(report)
        if report.plansReaching != report.plansChecked { throw ExitCode.failure }
    }
}
