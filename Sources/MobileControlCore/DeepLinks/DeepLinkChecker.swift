import Foundation
import MobileControlKit

/// Which links a check opens, in which app, and where it writes.
public struct DeepLinkOptions: Sendable {
    public var bundleIdentifier: String
    public var urls: [URL]
    public var output: URL

    /// Relative to the working directory.
    public static let defaultOutput = "deep-links"

    public init(bundleIdentifier: String, urls: [URL], output: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.urls = urls
        self.output = output
    }
}

/// Where one link landed.
public struct DeepLinkResult: Encodable, Sendable {
    public var url: String
    /// The apps the system reported in front once the link opened, by name.
    public var front: [String]
    /// Whether the app was in front once the screen settled.
    public var appInFront: Bool
    public var crashed: Bool
    public var crash: CrashSummary?
    /// The navigation bars' titles of the screen the link landed on.
    public var titles: [String]?
    public var screenshot: String?
    /// What the link did that a person would call a bug or a missing setup,
    /// besides the audit and the log errors.
    public var findings: [String]?
    /// Apple's accessibility audit's issues, or its error.
    public var audit: [String]?
    /// The app's new log errors from the open to the audit, folded.
    public var logErrors: [LogLine]?
    /// The first step that failed, other than the audit.
    public var error: String?
}

public struct DeepLinkReport: Encodable, Sendable {
    public var device: String
    public var bundleIdentifier: String
    /// The report's file, which also holds links.
    public var report: String
    public var crashed: Int
    /// Links that left another app in front, without a crash or a failed step.
    public var otherApp: Int
    public var failed: Int
    public var auditLinks: Int
    public var logErrorLinks: Int
    public var links: [DeepLinkResult]

    init(device: String, bundleIdentifier: String, report: String, links: [DeepLinkResult]) {
        self.device = device
        self.bundleIdentifier = bundleIdentifier
        self.report = report
        crashed = links.filter(\.crashed).count
        otherApp = links.filter { !$0.appInFront && !$0.crashed && $0.error == nil }.count
        failed = links.filter { $0.error != nil }.count
        auditLinks = links.filter { $0.audit != nil }.count
        logErrorLinks = links.filter { $0.logErrors != nil }.count
        self.links = links
    }

    /// Whether a link crashed the app or a step failed. Findings, the
    /// audit and log errors report without failing.
    public var succeeded: Bool { crashed == 0 && failed == 0 }
}

/// Opens each link as the system does and reports where it lands:
/// 1. It terminates the app, so each link starts it cold and does not
///    depend on the screen an earlier link left.
/// 2. It opens the link, waits for the screen to settle, and takes a
///    screenshot.
/// 3. With the app in front, it reads the screen's titles from the tree and
///    runs the accessibility audit.
/// The steps' results carry the crash report and the log errors.
public final class DeepLinkChecker {
    private let automation: Automation
    private let options: DeepLinkOptions
    private let session: SessionOptions
    private let steps: URL
    private var sequence = 0

    /// The screen counts as settled after this long without a change, or
    /// after longest seconds of change. A cold launch animates for about a
    /// second, and a screen that loads its content changes after that.
    static let settle: ScreenWait = {
        var wait = ScreenWait()
        wait.quiet = 0.5
        wait.longest = 5
        return wait
    }()

    public init(automation: Automation, options: DeepLinkOptions, session: SessionOptions) {
        self.automation = automation
        self.options = options
        self.session = session
        steps = options.output.appending(path: "steps")
    }

    private var reportFile: URL { options.output.appending(path: "report.json") }

    public func run() throws -> DeepLinkReport {
        try OutputDirectory(
            url: options.output, marker: "report.json", subdirectories: ["steps", "screens"],
            owner: "a deep link check's"
        ).prepare()
        var links: [DeepLinkResult] = []
        for (index, url) in options.urls.enumerated() {
            let link = try open(url, number: index + 1)
            note("\(url.absoluteString): \(Self.summary(of: link))")
            links.append(link)
        }
        let report = DeepLinkReport(
            device: automation.device.identifier, bundleIdentifier: options.bundleIdentifier,
            report: reportFile.path, links: links)
        try JSONEncoder.prettyPrinted.encode(report).write(to: reportFile)
        return report
    }

    private static func summary(of link: DeepLinkResult) -> String {
        if link.crashed { return "crashed" }
        let front = link.front.joined(separator: ", ")
        let titles = (link.titles ?? []).joined(separator: ", ")
        return "\(front) in front" + (titles.isEmpty ? "" : ", \(titles)")
            + (link.findings.map { ", \($0.count) finding(s)" } ?? "")
    }

    private func open(_ url: URL, number: Int) throws -> DeepLinkResult {
        var link = DeepLinkResult(url: url.absoluteString, front: [], appInFront: false, crashed: false)
        let terminate = try play([Step(id: nextId("terminate"), .terminate)])
        if let failed = terminate.first(where: { $0.status == .failed }) {
            link.error = "\(failed.action): \(failed.error ?? "failed without an error")"
            return link
        }
        let results = try play([
            Step(id: nextId("openURL"), .openURL(url)), Step(id: nextId("waitScreen"), .waitScreen(Self.settle)),
            Step(id: nextId("screenshot"), .screenshot),
        ])
        try link.recordOpen(results) { try automation.unreportedCrash(of: options.bundleIdentifier, into: steps) }
        var shot = results.last { $0.action == "screenshot" && $0.status == .ok }
        if shot == nil, link.crashed {
            // The step after the crash fails, and holds no screenshot.
            shot = try play([Step(id: nextId("screenshot"), .screenshot)]).first
        }
        if case .artifact(let artifact)? = shot?.output, let path = artifact.path {
            let relative = String(format: "screens/%02d.png", number)
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: path), to: options.output.appending(path: relative))
            link.screenshot = relative
        }
        link.appInFront = !link.crashed && shot?.appState == .runningForeground
        var read: [StepResult] = []
        if link.appInFront {
            read = try play([Step(id: nextId("tree"), .tree(maxDepth: nil)), Step(id: nextId("audit"), .audit)])
            link.recordRead(read)
        } else if !link.crashed, link.error == nil {
            let front = link.front.isEmpty ? "no app" : link.front.joined(separator: " and ")
            link.findings = ["\(front) came forward, not \(options.bundleIdentifier)"]
        }
        link.logErrors = Crawler.folded((results + read).flatMap { $0.logErrors ?? [] })
        return link
    }

    /// The types of element that show content. A screen whose tree holds
    /// none, such as one with only its toolbar, shows nothing.
    static let contentTypes = CompactTree.interactiveTypes.union(["staticText", "image", "webView", "map"])

    static func showsAnything(_ tree: ElementNode) -> Bool {
        CompactTree.entries(tree).entries.contains { contentTypes.contains($0.type) }
    }

    /// The results of the steps after a target of the app, up to the first
    /// that fails.
    private func play(_ commands: [Step]) throws -> [StepResult] {
        let prologue = Step(id: nextId("target"), .target(bundleIdentifier: options.bundleIdentifier), isPrologue: true)
        let report = try automation.run(PlanRun(steps: [prologue] + commands), options: session, artifacts: steps)
        guard report.results.count > 1 else {
            throw MobileControlError.message(
                "cannot target \(options.bundleIdentifier): \(report.results.first?.error ?? "no result")")
        }
        return Array(report.results.dropFirst())
    }

    private func nextId(_ action: String) -> String {
        sequence += 1
        return String(format: "%04d-%@", sequence, action)
    }
}

/// Where a link landed, from its steps' results.
extension DeepLinkResult {
    /// Records the results of openURL, waitScreen and screenshot. A crash
    /// is not a step's error. unreportedCrash finds the report of a crash
    /// the runner did not see.
    mutating func recordOpen(_ results: [StepResult], unreportedCrash: () throws -> CrashSummary?) rethrows {
        if case .text(let front)? = results.first?.output {
            self.front = front.split(separator: "\n").map(String.init)
        }
        recordCrash(results)
        if !crashed, results.last?.appState == .notRunning, front == [Output.springBoardName] {
            // The app may have crashed before the open ended, while the runner had not seen it run.
            crash = try unreportedCrash()
            crashed = crash != nil
        }
        if !crashed, let failed = results.first(where: { $0.status == .failed }) {
            error = "\(failed.action): \(failed.error ?? "failed without an error")"
        }
    }

    /// Records the results of tree and audit. An app that crashes after the
    /// screen settles often does so during them.
    mutating func recordRead(_ results: [StepResult]) {
        recordCrash(results)
        if case .tree(let tree)? = results.first?.output {
            titles = ScreenFingerprint.titles(of: tree)
            if titles?.isEmpty == true { titles = nil }
            if !DeepLinkChecker.showsAnything(tree) { findings = ["the screen shows no text, image or control"] }
        } else if !crashed {
            error = error ?? "tree: \(results.first?.error ?? "no tree")"
        }
        if let audit = results.dropFirst().first, audit.status == .failed, audit.appExited != true {
            self.audit = Crawler.folded(audit.error ?? "the audit failed without an error")
        }
    }

    private mutating func recordCrash(_ results: [StepResult]) {
        guard results.contains(where: { $0.appExited == true }) else { return }
        crashed = true
        crash = crash ?? results.lazy.compactMap(\.crash).first
    }
}
