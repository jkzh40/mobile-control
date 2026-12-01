import Foundation
import MobileControlKit

/// The steps the Mac performs on the device itself, with devicectl or
/// simctl, without the runner or a session.
enum DeviceSteps {
    /// changing gets each app whose installation the command changes,
    /// before it does, so that a step that fails partway, such as a reset
    /// that uninstalled the app, still counts.
    static func perform(_ command: Command, on device: DiscoveredDevice, changing: (String) -> Void) throws {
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
        default:
            preconditionFailure("\(command.action) needs a session")
        }
    }
}
