import MobileControlKit
import XCTest

@testable import MobileControlCore

final class SimulatorDeviceStateTests: XCTestCase {
    /// Fails when Core packs the battery in other bits, or sets another notify
    /// name, than StandIns/battery/battery.m reads.
    func testTheLibraryReadsTheBatteryCoreSets() throws {
        let library = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "../../StandIns/battery/battery.m"), encoding: .utf8)
        XCTAssertTrue(library.contains("Key = \"\(SimulatorDeviceState.battery)\""))
        for (name, bit) in [
            ("Charging", SimulatorDeviceState.charging), ("Valid", SimulatorDeviceState.valid),
            ("Full", SimulatorDeviceState.full),
        ] {
            XCTAssertTrue(library.contains("\(name) = 1 << \(bit.trailingZeroBitCount)"), name)
        }
    }

    /// Fails when the report reads the battery or the thermal state other
    /// than the step packs them, so a step would describe a state it did not set.
    func testTheReportReadsWhatTheStepSets() throws {
        let output = """
            \(SimulatorDeviceState.lowPowerMode) 1
            \(SimulatorDeviceState.thermalPressure) \(SimulatorDeviceState.pressureLevel(.serious))
            \(SimulatorDeviceState.battery) \(SimulatorDeviceState.packed(level: 12, state: .charging))
            """
        XCTAssertEqual(
            SimulatorDeviceState.describe(try SimulatorDeviceState.readStates(output)),
            "Low Power Mode on, thermal state serious, battery 12% charging")
        XCTAssertEqual(
            SimulatorDeviceState.describe([
                SimulatorDeviceState.battery: SimulatorDeviceState.packed(level: 100, state: nil)
            ]),
            "Low Power Mode off, thermal state nominal, battery 100% charged")
    }
}
