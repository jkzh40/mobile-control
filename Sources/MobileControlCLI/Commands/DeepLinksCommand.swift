import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

struct DeepLinksCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "deep-links", abstract: "Open each deep link of an app and report where it lands.",
        discussion: """
            For each URL of --urls, it terminates the app, opens the URL as the system does, waits for the screen \
            to settle and takes a screenshot. With the app in front, it reads the screen's titles and runs the \
            accessibility audit. It reports the apps that came forward, a crash, the titles, the audit's issues, \
            the log errors and findings, such as another app in front: a universal link opens in Safari when its \
            domain's association is not set up. It writes report.json and screens/NN.png into --output, and exits \
            1 when a link crashed the app or a step failed. --from-app prints a starting links file from a built \
            app's URL schemes and associated domains instead. A links file holds one URL per line, and # starts a \
            comment.
            """)

    @Argument(help: "The installed app's bundle identifier.")
    var bundleIdentifier: String?

    @Option(help: "The links file.")
    var urls: String?

    @Option(help: "A built .app whose links to print as a links file.")
    var fromApp: String?

    @Option(help: "The directory to write into.")
    var output = DeepLinkOptions.defaultOutput

    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags

    func validate() throws {
        switch (urls, fromApp) {
        case (nil, nil): throw ValidationError("give --urls, or --from-app")
        case (.some, .some): throw ValidationError("give --urls or --from-app, not both")
        case (.some, nil) where bundleIdentifier == nil:
            throw ValidationError("--urls needs the app's bundle identifier")
        default: break
        }
    }

    func run() throws {
        if let fromApp {
            let links = try AppLinks.read(absolute(fromApp))
            if let bundleIdentifier, bundleIdentifier != links.bundleIdentifier {
                throw ValidationError("\(fromApp) is \(links.bundleIdentifier), not \(bundleIdentifier)")
            }
            FileHandle.standardOutput.write(Data(links.linksFile.utf8))
            return
        }
        guard let urls, let bundleIdentifier else { preconditionFailure("validate requires both") }
        let options = DeepLinkOptions(
            bundleIdentifier: bundleIdentifier,
            urls: try LinksFile.urls(in: String(contentsOf: absolute(urls), encoding: .utf8)), output: absolute(output))
        let checker = DeepLinkChecker(
            automation: try destination.automation(), options: options, session: session.lingeringOptions())
        let report = try StopSignals.during { try checker.run() }
        try printJSON(report)
        if !report.succeeded { throw ExitCode.failure }
    }
}
