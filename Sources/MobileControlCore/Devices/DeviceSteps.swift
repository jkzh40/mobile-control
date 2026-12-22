import Foundation
import MobileControlKit

/// The steps the Mac performs on the device itself, with devicectl or
/// simctl, without the runner or a session.
enum DeviceSteps {
    /// changing gets each app whose installation the command changes,
    /// before it does, so that a step that fails partway, such as a reset
    /// that uninstalled the app, still counts.
    static func perform(_ command: Command, on device: DiscoveredDevice, changing: (String) -> Void) throws
        -> Output?
    {
        switch command {
        case .location, .locationRoute, .clearLocation:
            try LocationSimulation.perform(command, on: device.identifier)
        case .install(let path):
            changing(try AppInstallation.bundleIdentifier(at: path))
            try AppInstallation.install(path, on: device)
        case .uninstall(let bundleIdentifier):
            changing(bundleIdentifier)
            try AppInstallation.uninstall(bundleIdentifier, on: device)
        case .resetApp(let bundleIdentifier, let path):
            changing(bundleIdentifier)
            try AppInstallation.reset(bundleIdentifier, from: path, on: device)
        case .permission(let change):
            try simulatorOnly(command, on: device, instead: "answer the app's prompt with an alert step")
            try ProcessRunner.run(
                ["xcrun", "simctl", "privacy", device.identifier, change.access.rawValue, change.service.rawValue]
                    + (change.bundleIdentifier.map { [$0] } ?? []), capture: true)
        case .push(let bundleIdentifier, let push):
            try simulatorOnly(command, on: device, instead: "send a notification through APNs")
            let base = ["xcrun", "simctl", "push", device.identifier, bundleIdentifier]
            switch push {
            case .path(let path): try ProcessRunner.run(base + [path], capture: true)
            case .payload(let payload):
                try ProcessRunner.run(base + ["-"], input: try JSONEncoder().encode(payload), capture: true)
            }
        case .statusBar(let override):
            try simulatorOnly(command, on: device, instead: "the status bar shows the device's state")
            try ProcessRunner.run(
                ["xcrun", "simctl", "status_bar", device.identifier]
                    + (override.map { ["override"] + $0.arguments } ?? ["clear"]), capture: true)
        case .clipboard(let text?):
            try simulatorOnly(command, on: device, instead: "type the text into a field")
            try ProcessRunner.run(
                ["xcrun", "simctl", "pbcopy", device.identifier], input: Data(text.utf8), capture: true)
        case .clipboard(nil):
            try simulatorOnly(command, on: device, instead: "paste into a field and read its value")
            return .text(
                try ProcessRunner.run(["xcrun", "simctl", "pbpaste", device.identifier], capture: true)
                    .standardOutput)
        case .biometric(let event):
            try simulatorOnly(command, on: device, instead: "enroll and authenticate by hand")
            try ProcessRunner.run(
                ["xcrun", "simctl", "spawn", device.identifier, "notifyutil"] + event.notifyArguments, capture: true)
        case .resetKeychain:
            try simulatorOnly(command, on: device, instead: "delete the items in the app or reinstall it")
            try ProcessRunner.run(["xcrun", "simctl", "keychain", device.identifier, "reset"], capture: true)
        case .addMedia(let paths):
            try simulatorOnly(command, on: device, instead: "copy the files to the device's library by hand")
            // simctl reports a missing file as a stack trace that does not name it.
            if let missing = paths.first(where: { !FileManager.default.fileExists(atPath: $0) }) {
                throw MobileControlError.message("addMedia: no file at \(missing)")
            }
            try ProcessRunner.run(["xcrun", "simctl", "addmedia", device.identifier] + paths, capture: true)
        case .contentSize(let size):
            try simulatorOnly(command, on: device, instead: "set Larger Text in Settings")
            try ProcessRunner.run(
                ["xcrun", "simctl", "ui", device.identifier, "content_size", size.rawValue], capture: true)
        case .increaseContrast(let enabled):
            try simulatorOnly(command, on: device, instead: "set Increase Contrast in Settings")
            try ProcessRunner.run(
                ["xcrun", "simctl", "ui", device.identifier, "increase_contrast", enabled ? "enabled" : "disabled"],
                capture: true)
        case .networkRecording(let enabled):
            try simulatorOnly(command, on: device, instead: NetworkRecording.onDevice)
            try NetworkRecording.record(enabled, on: device.identifier)
        case .har(let bundleIdentifier):
            try simulatorOnly(command, on: device, instead: NetworkRecording.onDevice)
            return .artifact(
                Artifact(fileExtension: "har", data: try NetworkRecording.archive(bundleIdentifier, on: device)))
        case .clock(let change):
            try simulatorOnly(command, on: device, instead: SimulatorClock.onDevice)
            return .text(try SimulatorClock.set(change, on: device.identifier))
        case .deviceState(let change):
            try simulatorOnly(command, on: device, instead: SimulatorDeviceState.onDevice)
            return .text(try SimulatorDeviceState.set(change, on: device.identifier))
        default:
            preconditionFailure("\(command.action) needs a session")
        }
        return nil
    }

    private static func simulatorOnly(_ command: Command, on device: DiscoveredDevice, instead: String) throws {
        guard device.kind == .simulator else {
            throw MobileControlError.message("\(command.action) runs on a simulator only. On a device, \(instead)")
        }
    }
}

extension BiometricEvent {
    /// The Darwin notifications that the Simulator's Face ID and Touch ID
    /// menus post. A match or a failure goes to both sensors, Face ID's
    /// pearl and Touch ID's fingerTouch, since only the device's own listens.
    var notifyArguments: [String] {
        let enrollment = "com.apple.BiometricKit.enrollmentChanged"
        let sensors = ["pearl", "fingerTouch"]
        switch self {
        case .enroll: return ["-s", enrollment, "1", "-p", enrollment]
        case .unenroll: return ["-s", enrollment, "0", "-p", enrollment]
        case .match: return sensors.flatMap { ["-p", "com.apple.BiometricKit_Sim.\($0).match"] }
        case .fail: return sensors.flatMap { ["-p", "com.apple.BiometricKit_Sim.\($0).nomatch"] }
        }
    }
}

extension StatusBarOverride {
    /// simctl status_bar override's flags.
    var arguments: [String] {
        let flags: [(String, String?)] = [
            ("--time", time), ("--batteryLevel", batteryLevel.map(String.init)),
            ("--batteryState", batteryState?.rawValue), ("--wifiBars", wifiBars.map(String.init)),
            ("--cellularBars", cellularBars.map(String.init)), ("--operatorName", operatorName),
        ]
        return flags.flatMap { flag, value in value.map { [flag, $0] } ?? [] }
    }
}
