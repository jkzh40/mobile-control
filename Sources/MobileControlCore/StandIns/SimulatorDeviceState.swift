import Foundation
import MobileControlKit

/// The phone and pad state stand-in's controller. Low Power Mode, the thermal
/// state and the battery are notify states in the simulator, which the
/// simulator's notifyutil sets as the daemon that owns each does on a phone.
/// Foundation reads the first two. An app reads the battery only with
/// StandIns/battery. A memory warning is the file that CoreSimulator names in
/// SIMULATOR_MEMORY_WARNINGS, touched, as Simulator.app's menu item does.
/// See docs/stand-ins.md.
enum SimulatorDeviceState {
    static let lowPowerMode = "com.apple.system.lowpowermode"
    static let thermalPressure = "com.apple.system.thermalpressurelevel"
    /// Read by IOKit's IOPSGetPercentRemaining, and by StandIns/battery.
    static let battery = "com.apple.system.powersources.percent"
    static let onDevice =
        "turn Low Power Mode on in Settings > Battery. A device has no route for the thermal state, memory warnings "
        + "or the battery level"

    /// The battery's bits as IOKit packs them, beside the percentage in the
    /// low byte.
    static let charging: UInt64 = 1 << 17
    static let valid: UInt64 = 1 << 19
    static let full: UInt64 = 1 << 21

    /// Applies change in the booted simulator and returns the state it holds
    /// afterwards.
    static func set(_ change: DeviceStateChange, on simulator: String) throws -> String {
        var states: [(key: String, value: UInt64)] = []
        if change.reset { states += [(lowPowerMode, 0), (thermalPressure, 0), (battery, 0)] }
        if let enabled = change.lowPowerMode { states.append((lowPowerMode, enabled ? 1 : 0)) }
        if let thermal = change.thermalState { states.append((thermalPressure, pressureLevel(thermal))) }
        if let level = change.batteryLevel {
            states.append((battery, packed(level: level, state: change.batteryState)))
        }
        let spawn = ["xcrun", "simctl", "spawn", simulator, "notifyutil"]
        if !states.isEmpty {
            try ProcessRunner.run(
                spawn + states.flatMap { ["-s", $0.key, String($0.value), "-p", $0.key] }, capture: true)
        }
        if change.memoryWarning { try sendMemoryWarning(on: simulator) }

        let output = try ProcessRunner.run(
            spawn + [lowPowerMode, thermalPressure, battery].flatMap { ["-g", $0] }, capture: true
        ).standardOutput
        let held = try readStates(output)
        // notifyd drops a state that no process in the simulator registers
        // for. attrapp saw a battery set before any app read it disappear.
        if let wanted = states.last(where: { $0.key == battery })?.value, held[battery] != wanted {
            throw MobileControlError.message(
                "the simulator kept no battery: \(battery) reads \(held[battery].map(String.init) ?? "nothing"). "
                    + "Launch the app with standIns [\"battery\"] first, then set it")
        }
        return describe(held) + (change.memoryWarning ? ", memory warning sent" : "")
    }

    /// The levels Foundation turns into ProcessInfo.ThermalState. A value
    /// wider than 32 bits stops an app at a trap.
    static func pressureLevel(_ state: DeviceStateChange.ThermalState) -> UInt64 {
        switch state {
        case .nominal: 0
        case .fair: 10
        case .serious: 20
        case .critical: 30
        }
    }

    static func packed(level: Int, state: StatusBarOverride.BatteryState?) -> UInt64 {
        let flags: UInt64 =
            switch state ?? (level == 100 ? .charged : .discharging) {
            case .charging: charging
            case .charged: full
            case .discharging: 0
            }
        return valid | flags | UInt64(level)
    }

    private static func sendMemoryWarning(on simulator: String) throws {
        let path = try ProcessRunner.run(
            ["xcrun", "simctl", "getenv", simulator, "SIMULATOR_MEMORY_WARNINGS"], capture: true
        ).standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: path) else {
            throw MobileControlError.message("the simulator has no memory warning file at \(path)")
        }
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    }

    /// notifyutil -g's lines, "<name> <value>", by name.
    static func readStates(_ output: String) throws -> [String: UInt64] {
        var states: [String: UInt64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let value = UInt64(parts[1]) else {
                throw MobileControlError.message("notifyutil printed \(line), not a name and a value")
            }
            states[String(parts[0])] = value
        }
        return states
    }

    static func describe(_ states: [String: UInt64]) -> String {
        let thermal: String =
            switch states[thermalPressure] ?? 0 {
            case 10: "fair"
            case 20: "serious"
            case 30, 40, 50: "critical"
            default: "nominal"
            }
        let packed = states[battery] ?? 0
        let batteryText: String
        if packed & valid == 0 {
            batteryText = "none"
        } else {
            let state = packed & full != 0 ? "charged" : packed & charging != 0 ? "charging" : "discharging"
            batteryText = "\(min(packed & 0xff, 100))% \(state)"
        }
        return "Low Power Mode \(states[lowPowerMode] ?? 0 == 0 ? "off" : "on"), thermal state \(thermal), "
            + "battery \(batteryText)"
    }
}
