import Foundation
import MobileControlKit
import XCTest

/// Acts on the system rather than an app: hardware buttons, URLs, Siri, the
/// appearance, and the surfaces over the apps. A surface's gesture is laid
/// out on the upright screen and played in screen points, so it reaches the
/// same edge in every interface orientation, whichever app is in front.
@MainActor
struct SystemNavigator {
    let screen: ScreenCapture

    func press(_ button: DeviceButton) throws {
        // Home works on every device: XCTest presses it on those without one.
        guard let xcui = button.xcui, button == .home || XCUIDevice.shared.hasHardwareButton(xcui) else {
            throw RunnerError("this device has no \(button.rawValue) button")
        }
        XCUIDevice.shared.press(xcui)
    }

    func open(_ url: URL) { XCUIDevice.shared.system.open(url) }

    func ask(_ text: String) { XCUIDevice.shared.siriService.activate(voiceRecognitionText: text) }

    func set(_ appearance: Appearance) {
        XCUIDevice.shared.appearance =
            switch appearance {
            case .light: .light
            case .dark: .dark
            }
    }

    func show(_ surface: SystemSurface) throws {
        switch surface {
        case .notificationCenter:
            try swipe(from: (0.08, 0), to: (0.08, 0.6), seconds: 0.3)
        case .controlCenter:
            try swipe(from: (0.97, 0), to: (0.97, 0.5), seconds: 0.3)
        case .appSwitcher:
            // Up from the bottom edge, then a rest before the lift: a lift on
            // the move goes Home instead.
            try swipe(from: (0.5, 1), to: (0.5, 0.6), seconds: 0.35, hold: Self.switcherRest)
        case .spotlight:
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: Self.homeSettle)
            try swipe(from: (0.5, 0.3), to: (0.5, 0.6), seconds: 0.3)
        }
    }

    /// Opens the app switcher and swipes each of the app's cards up, then
    /// goes Home, on a failure too. A card's identifier starts with
    /// card:<bundle identifier>:, and an app with several windows has a card
    /// for each.
    func forceClose(_ bundleIdentifier: String, _ app: XCUIApplication) throws {
        try show(.appSwitcher)
        defer {
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: Self.homeSettle)
        }
        let cards = Self.springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "card:\(bundleIdentifier):"))
        guard cards.firstMatch.waitForExistence(timeout: Self.switcherOpen) else {
            throw RunnerError("the app switcher shows no card of \(bundleIdentifier) on screen")
        }
        for _ in 0..<cards.count { cards.firstMatch.swipeUp() }
        guard cards.firstMatch.waitForNonExistence(timeout: Self.cardLeave) else {
            throw RunnerError("a card of \(bundleIdentifier) stays in the app switcher after its swipe")
        }
        guard app.wait(for: .notRunning, timeout: Self.processEnd) else {
            throw RunnerError(
                "\(bundleIdentifier) still runs \(Self.processEnd) s after its cards left the app switcher")
        }
    }

    /// Taps the button labelled label on the first alert that shows within
    /// timeout: SpringBoard's, such as a permission prompt, or app's. Returns
    /// the alert as it was before the tap.
    func answerAlert(_ label: String, timeout: Double, in app: XCUIApplication?) throws -> ElementSnapshot {
        let owners = [Self.springboard] + [app].compactMap { $0 }.filter { $0.state == .runningForeground }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let alert = owners.lazy.map({ $0.alerts.firstMatch }).first(where: \.exists) {
                let alertSnapshot = ElementFinder.snapshot(of: alert)
                let button = alert.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
                guard button.exists else {
                    throw RunnerError(
                        "the alert \"\(alert.label)\" has no button \"\(label)\": it has \(Self.buttonLabels(of: alert))"
                    )
                }
                button.tap()
                return alertSnapshot
            }
            guard Date() < deadline else { throw RunnerError("no alert within \(timeout) s") }
            Thread.sleep(forTimeInterval: Self.alertPoll)
        }
    }

    /// SpringBoard's alert, such as a permission prompt, when one shows.
    func springBoardAlert() -> XCUIElement? {
        let alert = Self.springboard.alerts.firstMatch
        return alert.exists ? alert : nil
    }

    static func buttonLabels(of alert: XCUIElement) -> String {
        alert.buttons.allElementsBoundByIndex.map { "\"\($0.label)\"" }.joined(separator: ", ")
    }

    static var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// The wait between looks for an alert, each a query of each owner.
    static let alertPoll: TimeInterval = 0.2

    /// How long the finger rests before it lifts to open the app switcher.
    static let switcherRest: TimeInterval = 0.6
    /// The app switcher shows its cards within this time of the lift.
    static let switcherOpen: TimeInterval = 3
    /// A swiped card leaves the app switcher within this time.
    static let cardLeave: TimeInterval = 2
    /// The app's process ends within this time of its last card leaving. On
    /// an iPad Pro, a sample app got applicationWillTerminate 20 ms after it
    /// entered the background.
    static let processEnd: TimeInterval = 5
    /// Home's animation runs this long; a swipe during it is lost.
    static let homeSettle: TimeInterval = 0.8

    /// A one-finger swipe between two points of the upright screen, from 0 to
    /// 1 on each axis, at 60 samples a second.
    private func swipe(
        from start: (Double, Double), to end: (Double, Double), seconds: Double, hold: Double = 0
    ) throws {
        let raw = try MCScreenCapture.interfaceOrientation().intValue
        let orientation = try ScreenOrientation(reported: raw)
        let steps = max(2, Int(seconds * 60))
        var samples = (0...steps).map { index in
            let f = Double(index) / Double(steps)
            return MCTouchSample(
                point: screen.screenPoint(
                    upright: (start.0 + (end.0 - start.0) * f, start.1 + (end.1 - start.1) * f),
                    orientation: orientation),
                offset: seconds * f)
        }
        if hold > 0, let last = samples.last {
            samples.append(MCTouchSample(point: last.point, offset: seconds + hold))
        }
        try MCEventSynthesis.synthesizeTouchPaths(
            [TouchSynthesizer.holdingStill(samples)], name: "system swipe", interfaceOrientation: raw)
    }
}

extension DeviceButton {
    /// Nil for a button the platform lacks: the Simulator SDK has no volume buttons.
    var xcui: XCUIDevice.Button? {
        switch self {
        case .home: .home
        case .action: .action
        case .camera: .camera
        case .volumeUp, .volumeDown:
            #if targetEnvironment(simulator)
            nil
            #else
            self == .volumeUp ? .volumeUp : .volumeDown
            #endif
        }
    }
}
