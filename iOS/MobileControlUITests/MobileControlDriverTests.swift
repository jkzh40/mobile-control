import Foundation
import XCTest

@MainActor
final class MobileControlDriverTests: XCTestCase {
    private var results: [[String: Any]] = []
    private var corners: (CGPoint, CGPoint, CGPoint)?

    override func setUp() {
        continueAfterFailure = false
    }

    func testRunPlan() throws {
        let plan = try loadPlan()
        guard plan.version == 1 else {
            throw MobileControlTestError.unsupportedVersion(plan.version)
        }

        let app = XCUIApplication(bundleIdentifier: plan.bundleIdentifier)
        app.launchArguments = plan.launchArguments ?? []
        app.launchEnvironment = plan.launchEnvironment ?? [:]

        switch plan.initialState ?? "activate" {
        case "launch": app.launch()
        case "activate": app.activate()
        case "none": break
        default:
            throw MobileControlTestError.invalidCommand(
                "initialState must be launch, activate, or none"
            )
        }
        // After the launch: XCTest still waits for the app to finish launching.
        if plan.waitsForIdle == false { try MCEventSynthesis.disableIdleWaits() }

        defer { attachResults(plan: plan) }

        for (index, command) in plan.commands.enumerated() {
            let commandID = command.id ?? "command-\(index + 1)"
            let started = Date()
            do {
                var result = try execute(command, app: app)
                result["id"] = commandID
                result["action"] = command.action
                result["status"] = "ok"
                result["durationSeconds"] = Date().timeIntervalSince(started)
                results.append(result)
            } catch {
                results.append([
                    "id": commandID,
                    "action": command.action,
                    "status": "error",
                    "error": error.localizedDescription,
                    "durationSeconds": Date().timeIntervalSince(started),
                ])
                XCTFail("\(commandID): \(error.localizedDescription)")
                return
            }
        }
    }

    private func loadPlan() throws -> AutomationPlan {
        guard
            let encoded = ProcessInfo.processInfo.environment[
                "MOBILE_CONTROL_PLAN_BASE64"
            ],
            !encoded.isEmpty
        else {
            throw MobileControlTestError.missingPlan
        }
        guard let data = Data(base64Encoded: encoded) else {
            throw MobileControlTestError.invalidBase64
        }
        return try JSONDecoder().decode(AutomationPlan.self, from: data)
    }

    private func execute(
        _ command: AutomationCommand,
        app: XCUIApplication
    ) throws -> [String: Any] {
        switch command.action.lowercased() {
        case "launch":
            app.launch()
            return ["state": app.state.rawValue]

        case "activate":
            app.activate()
            return ["state": app.state.rawValue]

        case "terminate":
            app.terminate()
            return ["state": app.state.rawValue]

        case "wait", "waitforexistence":
            let element = try selectedElement(for: command, in: app)
            let timeout = command.timeout ?? 5
            guard element.waitForExistence(timeout: timeout) else {
                throw MobileControlTestError.elementNotFound(describe(command.selector))
            }
            return attributes(of: element)

        case "waitfornonexistence":
            let element = try selectedElement(for: command, in: app)
            let timeout = command.timeout ?? 5
            guard element.waitForNonExistence(timeout: timeout) else {
                throw MobileControlTestError.invalidCommand(
                    "element still exists after \(timeout) seconds"
                )
            }
            return ["exists": false]

        case "exists":
            let element = try selectedElement(for: command, in: app)
            return attributes(of: element)

        case "tap":
            let element = try requireElement(for: command, in: app)
            element.tap()
            return attributes(of: element)

        case "doubletap":
            let element = try requireElement(for: command, in: app)
            element.doubleTap()
            return attributes(of: element)

        case "press":
            let element = try requireElement(for: command, in: app)
            element.press(forDuration: command.duration ?? 1)
            return attributes(of: element)

        case "type", "typetext":
            guard let text = command.text else {
                throw MobileControlTestError.invalidCommand("type requires text")
            }
            let element = try requireElement(for: command, in: app)
            element.tap()
            element.typeText(text)
            return attributes(of: element)

        case "swipe":
            let element =
                command.selector == nil
                ? app
                : try requireElement(for: command, in: app)
            switch command.direction?.lowercased() {
            case "up": element.swipeUp()
            case "down": element.swipeDown()
            case "left": element.swipeLeft()
            case "right": element.swipeRight()
            default:
                throw MobileControlTestError.invalidCommand(
                    "swipe requires direction: up, down, left, or right"
                )
            }
            return [:]

        case "coordinatetap":
            guard let x = command.x, let y = command.y else {
                throw MobileControlTestError.invalidCommand("coordinateTap requires x and y")
            }
            let resolved = try resolveCoordinate(
                in: app,
                x: x,
                y: y,
                space: command.coordinateSpace,
                legacyNormalized: command.normalized
            )
            resolved.coordinate.tap()
            return resolved.metadata

        case "coordinateswipe", "coordinatesdrag":
            guard let startX = command.x, let startY = command.y,
                let endX = command.endX, let endY = command.endY
            else {
                throw MobileControlTestError.invalidCommand(
                    "coordinateSwipe requires x, y, endX, and endY"
                )
            }
            let start = try resolveCoordinate(
                in: app,
                x: startX,
                y: startY,
                space: command.coordinateSpace,
                legacyNormalized: command.normalized
            )
            let end = try resolveCoordinate(
                in: app,
                x: endX,
                y: endY,
                space: command.coordinateSpace,
                legacyNormalized: command.normalized
            )
            let velocityName = command.velocity?.lowercased() ?? "fast"
            let pressDuration = command.duration ?? 0.05
            let holdDuration = command.holdDuration ?? 0
            start.coordinate.press(
                forDuration: pressDuration,
                thenDragTo: end.coordinate,
                withVelocity: try gestureVelocity(named: velocityName),
                thenHoldForDuration: holdDuration
            )
            return [
                "coordinateSpace": start.metadata["coordinateSpace"] ?? "points",
                "start": start.metadata,
                "end": end.metadata,
                "velocity": velocityName,
                "pressDuration": pressDuration,
                "holdDuration": holdDuration,
            ]

        case "gesture":
            return try synthesizeGesture(command, in: app)

        case "pause":
            guard let duration = command.duration, duration >= 0 else {
                throw MobileControlTestError.invalidCommand("pause requires a duration in seconds")
            }
            Thread.sleep(forTimeInterval: duration)
            return ["duration": duration]

        case "home":
            XCUIDevice.shared.press(.home)
            return [:]

        case "screenshot":
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = command.name ?? "mobile-control-screenshot"
            attachment.lifetime = .keepAlways
            add(attachment)
            return ["attachment": attachment.name ?? "mobile-control-screenshot"]

        case "description", "debugdescription":
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = command.name ?? "mobile-control-debug-description.txt"
            attachment.lifetime = .keepAlways
            add(attachment)
            return [
                "attachment": attachment.name ?? "mobile-control-debug-description.txt"
            ]

        case "tree", "snapshot":
            let snapshot = try app.snapshot()
            return ["tree": serialize(snapshot, depth: 0, maxDepth: command.maxDepth)]

        case "audit":
            try app.performAccessibilityAudit()
            return [:]

        default:
            throw MobileControlTestError.invalidCommand(
                "unsupported action: \(command.action)"
            )
        }
    }

    private func selectedElement(
        for command: AutomationCommand,
        in app: XCUIApplication
    ) throws -> XCUIElement {
        guard let selector = command.selector else {
            throw MobileControlTestError.missingSelector(command.action)
        }

        let type = try XCUIElement.ElementType.named(selector.type)
        var query = app.descendants(matching: type)
        if let identifier = selector.identifier {
            query = query.matching(identifier: identifier)
        }
        if let label = selector.label {
            query = query.matching(NSPredicate(format: "label == %@", label))
        }
        if let value = selector.value {
            query = query.matching(NSPredicate(format: "value == %@", value))
        }
        return selector.index.map { query.element(boundBy: $0) } ?? query.firstMatch
    }

    private func resolveCoordinate(
        in app: XCUIApplication,
        x: Double,
        y: Double,
        space requestedSpace: String?,
        legacyNormalized: Bool?
    ) throws -> (coordinate: XCUICoordinate, metadata: [String: Any]) {
        guard x.isFinite, y.isFinite else {
            throw MobileControlTestError.invalidCommand("coordinates must be finite numbers")
        }

        let space =
            requestedSpace?.lowercased()
            ?? ((legacyNormalized ?? false) ? "normalized" : "points")
        let coordinate: XCUICoordinate
        var metadata: [String: Any] = [
            "coordinateSpace": space,
            "inputX": x,
            "inputY": y,
        ]

        switch space {
        case "point", "points":
            let frame = app.frame
            guard x >= 0, y >= 0, x <= frame.width, y <= frame.height else {
                throw MobileControlTestError.invalidCommand(
                    "point coordinate (\(x), \(y)) is outside \(frame.width)x\(frame.height)"
                )
            }
            coordinate = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: y))
            metadata["coordinateSpace"] = "points"
            metadata["screenPointWidth"] = frame.width
            metadata["screenPointHeight"] = frame.height

        case "pixel", "pixels":
            let screenshot = XCUIScreen.main.screenshot()
            guard let image = screenshot.image.cgImage else {
                throw MobileControlTestError.invalidCommand(
                    "could not determine screenshot pixel dimensions"
                )
            }
            let width = Double(image.width)
            let height = Double(image.height)
            guard x >= 0, y >= 0, x <= width, y <= height else {
                throw MobileControlTestError.invalidCommand(
                    "pixel coordinate (\(x), \(y)) is outside \(width)x\(height)"
                )
            }
            coordinate = app.coordinate(
                withNormalizedOffset: CGVector(dx: x / width, dy: y / height)
            )
            metadata["coordinateSpace"] = "pixels"
            metadata["screenshotPixelWidth"] = width
            metadata["screenshotPixelHeight"] = height

        case "normalized":
            guard x >= 0, y >= 0, x <= 1, y <= 1 else {
                throw MobileControlTestError.invalidCommand(
                    "normalized coordinates must be between 0 and 1"
                )
            }
            coordinate = app.coordinate(
                withNormalizedOffset: CGVector(dx: x, dy: y)
            )

        default:
            throw MobileControlTestError.invalidCommand(
                "coordinate space must be points, pixels, or normalized"
            )
        }

        metadata["screenX"] = coordinate.screenPoint.x
        metadata["screenY"] = coordinate.screenPoint.y
        return (coordinate, metadata)
    }

    /// Plays the command's touches as one synthesized event, in points or
    /// normalized coordinates of the app's frame.
    private func synthesizeGesture(_ command: AutomationCommand, in app: XCUIApplication) throws -> [String: Any] {
        guard let touches = command.touches, !touches.isEmpty else {
            throw MobileControlTestError.invalidCommand("gesture requires touches: a list of finger paths")
        }
        let frame = app.frame
        let space = command.coordinateSpace?.lowercased() ?? "points"
        let unit: CGSize
        switch space {
        case "point", "points": unit = CGSize(width: 1 / frame.width, height: 1 / frame.height)
        case "normalized": unit = CGSize(width: 1, height: 1)
        default:
            throw MobileControlTestError.invalidCommand("gesture coordinates must be points or normalized")
        }
        let (origin, right, down) = screenCorners(of: app)
        let paths = touches.map { path in
            Self.holdingStill(
                path.map { sample in
                    let nx = sample.x * unit.width
                    let ny = sample.y * unit.height
                    return MCTouchSample(
                        point: CGPoint(
                            x: origin.x + (right.x - origin.x) * nx + (down.x - origin.x) * ny,
                            y: origin.y + (right.y - origin.y) * nx + (down.y - origin.y) * ny),
                        offset: sample.t)
                })
        }
        try MCEventSynthesis.synthesizeTouchPaths(paths, name: command.name ?? "gesture", application: app)
        return [
            "coordinateSpace": space,
            "fingers": touches.count,
            "gestureSeconds": touches.compactMap { $0.last?.t }.max() ?? 0,
            "frame": frameDictionary(frame),
        ]
    }

    /// XCTest drops the time a finger rests without moving, so a finger that
    /// rests before it lifts lifts at its last speed and flings. Moving it a
    /// quarter screen point back and forth at 60 Hz keeps the rest, at 15
    /// points a second.
    static func holdingStill(_ path: [MCTouchSample]) -> [MCTouchSample] {
        let interval = 1.0 / 60
        var output: [MCTouchSample] = []
        for (index, sample) in path.enumerated() {
            if index > 0, path[index - 1].point == sample.point {
                var t = path[index - 1].offset + interval
                var nudge: CGFloat = 0.25
                while t < sample.offset {
                    output.append(
                        MCTouchSample(point: CGPoint(x: sample.point.x + nudge, y: sample.point.y), offset: t))
                    nudge = -nudge
                    t += interval
                }
            }
            output.append(sample)
        }
        return output
    }

    /// The screen points of the app's top-left, top-right and bottom-left
    /// corners. Synthesized events take screen points, which do not turn with
    /// the interface: in landscape the app's x runs along the screen's y. Each
    /// query takes a snapshot of the app, about 0.1 s on a device, so a plan
    /// asks once and assumes it does not rotate.
    private func screenCorners(of app: XCUIApplication) -> (CGPoint, CGPoint, CGPoint) {
        if let corners { return corners }
        let screen = { (dx: CGFloat, dy: CGFloat) in
            app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).screenPoint
        }
        let found = (screen(0, 0), screen(1, 0), screen(0, 1))
        corners = found
        return found
    }

    private func gestureVelocity(named name: String?) throws -> XCUIGestureVelocity {
        switch name?.lowercased() ?? "fast" {
        case "slow":
            return .slow
        case "default", "standard":
            return .default
        case "fast":
            return .fast
        default:
            throw MobileControlTestError.invalidCommand(
                "gesture velocity must be slow, default, or fast"
            )
        }
    }

    private func requireElement(
        for command: AutomationCommand,
        in app: XCUIApplication
    ) throws -> XCUIElement {
        let element = try selectedElement(for: command, in: app)
        let timeout = command.timeout ?? 5
        guard element.waitForExistence(timeout: timeout) else {
            throw MobileControlTestError.elementNotFound(describe(command.selector))
        }
        return element
    }

    private func attributes(of element: XCUIElement) -> [String: Any] {
        var output: [String: Any] = [
            "exists": element.exists,
            "hittable": element.isHittable,
        ]
        guard element.exists else { return output }
        output["type"] = element.elementType.displayName
        output["identifier"] = element.identifier
        output["label"] = element.label
        output["title"] = element.title
        output["value"] = jsonValue(element.value)
        output["enabled"] = element.isEnabled
        output["selected"] = element.isSelected
        output["frame"] = frameDictionary(element.frame)
        return output
    }

    private func serialize(
        _ snapshot: any XCUIElementSnapshot,
        depth: Int,
        maxDepth: Int?
    ) -> [String: Any] {
        var output: [String: Any] = [
            "type": snapshot.elementType.displayName,
            "identifier": snapshot.identifier,
            "label": snapshot.label,
            "title": snapshot.title,
            "value": jsonValue(snapshot.value),
            "placeholder": snapshot.placeholderValue ?? NSNull(),
            "enabled": snapshot.isEnabled,
            "selected": snapshot.isSelected,
            "frame": frameDictionary(snapshot.frame),
        ]
        if maxDepth == nil || depth < maxDepth! {
            output["children"] = snapshot.children.map {
                serialize($0, depth: depth + 1, maxDepth: maxDepth)
            }
        }
        return output
    }

    private func frameDictionary(_ frame: CGRect) -> [String: CGFloat] {
        [
            "x": frame.origin.x,
            "y": frame.origin.y,
            "width": frame.size.width,
            "height": frame.size.height,
        ]
    }

    private func jsonValue(_ value: Any?) -> Any {
        guard let value else { return NSNull() }
        if JSONSerialization.isValidJSONObject([value]) { return value }
        return String(describing: value)
    }

    private func describe(_ selector: ElementSelector?) -> String {
        guard let selector else { return "<no selector>" }
        var parts: [String] = []
        if let type = selector.type { parts.append("type=\(type)") }
        if let identifier = selector.identifier { parts.append("identifier=\(identifier)") }
        if let label = selector.label { parts.append("label=\(label)") }
        if let value = selector.value { parts.append("value=\(value)") }
        if let index = selector.index { parts.append("index=\(index)") }
        return parts.joined(separator: ", ")
    }

    private func attachResults(plan: AutomationPlan) {
        let payload: [String: Any] = [
            "version": 1,
            "bundleIdentifier": plan.bundleIdentifier,
            "results": results,
        ]
        guard JSONSerialization.isValidJSONObject(payload),
            let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys]
            ),
            let string = String(data: data, encoding: .utf8)
        else {
            XCTFail("could not serialize mobile-control results")
            return
        }
        let attachment = XCTAttachment(string: string)
        attachment.name = "mobile-control-results.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("MOBILE_CONTROL_RESULTS_BEGIN\n\(string)\nMOBILE_CONTROL_RESULTS_END")
    }
}
