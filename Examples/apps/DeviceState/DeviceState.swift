import SwiftUI

/// Shows the phone and pad state as an app reads it: Low Power Mode, the
/// thermal state, the memory warnings received and the battery. Each change
/// that a notification announces also prints a line, which a launch with
/// console records. The labels show what ProcessInfo reads.
@main
struct DeviceStateApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

private struct ContentView: View {
    @State private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var memoryWarnings = 0
    @State private var batteryLevel = UIDevice.current.batteryLevel
    @State private var batteryState = UIDevice.current.batteryState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Low Power Mode: \(lowPowerMode ? "on" : "off")").accessibilityIdentifier("lowPowerMode")
            Text("Thermal state: \(Self.name(thermalState))").accessibilityIdentifier("thermalState")
            Text("Memory warnings: \(memoryWarnings)").accessibilityIdentifier("memoryWarnings")
            Text("Battery: \(Self.describe(batteryLevel, batteryState))").accessibilityIdentifier("battery")
        }
        .font(.title2)
        .padding(32)
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            print("Low Power Mode: \(lowPowerMode ? "on" : "off")")
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalState = ProcessInfo.processInfo.thermalState
            print("Thermal state: \(Self.name(thermalState))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) {
            _ in
            memoryWarnings += 1
            print("Memory warning \(memoryWarnings)")
        }
        // The labels show the state even when a notification does not arrive.
        // The console shows which notifications did.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            thermalState = ProcessInfo.processInfo.thermalState
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            readBattery()
        }
    }

    private func readBattery() {
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
        print("Battery: \(Self.describe(batteryLevel, batteryState))")
    }

    private static func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private static func describe(_ level: Float, _ state: UIDevice.BatteryState) -> String {
        let percent = level < 0 ? "unknown" : "\(Int((level * 100).rounded()))%"
        let names: [UIDevice.BatteryState: String] = [.unplugged: "unplugged", .charging: "charging", .full: "full"]
        return "\(percent), \(names[state] ?? "unknown")"
    }
}
