import Foundation
import MobileControlKit

/// Simulates a device's location with devicectl, which does it for devices
/// and simulators alike and needs no session. A route goes on moving after
/// devicectl returns, while later steps run.
enum LocationSimulation {
    static func perform(_ command: Command, on device: String) throws {
        let base = ["xcrun", "devicectl", "device", "simulate", "location"]
        switch command {
        case .location(let coordinate):
            // The = keeps a negative number from reading as an option.
            try ProcessRunner.run(
                base + [
                    "coordinate", "--device", device, "--latitude=\(coordinate.latitude)",
                    "--longitude=\(coordinate.longitude)", "--quiet",
                ], capture: true)
        case .locationRoute(let route):
            let file = FileManager.default.temporaryDirectory.appending(path: "mobile-control-route-\(UUID()).json")
            defer { try? FileManager.default.removeItem(at: file) }
            try JSONEncoder().encode(RouteFile(route)).write(to: file)
            try ProcessRunner.run(
                base + ["route", "--device", device, "--route-file", file.path, "--quiet"], capture: true)
        case .clearLocation:
            try ProcessRunner.run(base + ["clear", "--device", device, "--quiet"], capture: true)
        default:
            preconditionFailure("\(command.action) is not a location command")
        }
    }

    /// devicectl's route file.
    private struct RouteFile: Encodable {
        let mode: String
        let interval: Double?
        let distance: Double?
        let speed: Double
        let waypoints: [Coordinate]

        init(_ route: LocationRoute) {
            switch route.updates {
            case .interval(let seconds): (mode, interval, distance) = ("interval", seconds, nil)
            case .distance(let meters): (mode, interval, distance) = ("distance", nil, meters)
            }
            speed = route.speed
            waypoints = route.waypoints
        }
    }
}
