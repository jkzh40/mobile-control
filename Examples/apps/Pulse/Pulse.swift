// Adapted from everlof/attrapp at 56adc6d, bluetooth/app/App.
//
// MIT License
//
// Copyright (c) 2026 David Everlöf
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import CoreBluetooth
import SwiftUI

/// A heart-rate monitor written as such apps are, with CoreBluetooth's
/// central role, a restore identifier and the `bluetooth-central` background
/// mode. It scans for the Heart Rate service and lists each strap it finds.
/// A tap on a strap connects to it, subscribes to its heart rate and reads
/// where it sits and its battery.
@main
struct PulseApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

private enum GATT {
    static let heartRate = CBUUID(string: "180D")
    static let battery = CBUUID(string: "180F")
    static let measurement = CBUUID(string: "2A37")
    static let sensorLocation = CBUUID(string: "2A38")
    static let controlPoint = CBUUID(string: "2A39")
    static let batteryLevel = CBUUID(string: "2A19")
}

/// A Heart Rate Measurement holds a byte of flags, then the rate in one
/// byte, or in two little-endian bytes when bit 0 is set.
private func measuredRate(_ data: Data) -> Int? {
    let bytes = [UInt8](data)
    guard let flags = bytes.first else { return nil }
    if flags & 0x01 == 0 { return bytes.count >= 2 ? Int(bytes[1]) : nil }
    return bytes.count >= 3 ? Int(bytes[1]) | Int(bytes[2]) << 8 : nil
}

private func sensorLocation(_ data: Data) -> String {
    let names = ["Other", "Chest", "Wrist", "Finger", "Hand", "Ear lobe", "Foot"]
    guard let byte = data.first, Int(byte) < names.count else { return "Unknown" }
    return names[Int(byte)]
}

private struct FoundStrap: Identifiable {
    let peripheral: CBPeripheral
    let name: String
    let rssi: Int
    var id: UUID { peripheral.identifier }
}

private final class HeartRateMonitor: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var bluetooth = "starting"
    @Published private(set) var found: [FoundStrap] = []
    @Published private(set) var connected: String?
    @Published private(set) var beatsPerMinute: Int?
    @Published private(set) var location: String?
    @Published private(set) var battery: Int?
    @Published private(set) var resetStatus: String?
    @Published private(set) var controlPoint: CBCharacteristic?

    private var central: CBCentralManager!
    private var strap: CBPeripheral?

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self, queue: nil,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "dev.local.mobilecontrol.pulse"])
    }

    func connect(_ found: FoundStrap) {
        guard strap == nil else { return }
        strap = found.peripheral
        central.stopScan()
        central.connect(found.peripheral)
    }

    func resetEnergy() {
        guard let strap, let controlPoint else { return }
        resetStatus = "Resetting"
        strap.writeValue(Data([0x01]), for: controlPoint, type: .withResponse)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {}

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bluetooth = "on"
            central.scanForPeripherals(withServices: [GATT.heartRate])
        case .poweredOff:
            bluetooth = "off"
            forgetStrap()
            found = []
        case .unauthorized: bluetooth = "not allowed"
        case .unsupported: bluetooth = "not supported"
        case .resetting: bluetooth = "resetting"
        default: bluetooth = "starting"
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi: NSNumber
    ) {
        guard !found.contains(where: { $0.id == peripheral.identifier }) else { return }
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "A strap"
        found.append(FoundStrap(peripheral: peripheral, name: name, rssi: rssi.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connected = peripheral.name ?? "A strap"
        peripheral.delegate = self
        peripheral.discoverServices([GATT.heartRate, GATT.battery])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        strap = nil
        central.scanForPeripherals(withServices: [GATT.heartRate])
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        forgetStrap()
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [GATT.heartRate])
        }
    }

    private func forgetStrap() {
        strap = nil
        controlPoint = nil
        connected = nil
        beatsPerMinute = nil
        location = nil
        battery = nil
        resetStatus = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case GATT.measurement: peripheral.setNotifyValue(true, for: characteristic)
            case GATT.sensorLocation, GATT.batteryLevel: peripheral.readValue(for: characteristic)
            case GATT.controlPoint: controlPoint = characteristic
            default: break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        switch characteristic.uuid {
        case GATT.measurement: beatsPerMinute = measuredRate(value)
        case GATT.sensorLocation: location = sensorLocation(value)
        case GATT.batteryLevel: battery = value.first.map(Int.init)
        default: break
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == GATT.controlPoint {
            resetStatus = error == nil ? "Energy reset" : "Reset failed"
        }
    }
}

private struct ContentView: View {
    @StateObject private var monitor = HeartRateMonitor()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Bluetooth: \(monitor.bluetooth)").accessibilityIdentifier("bluetooth")
                    Text("Connected to: \(monitor.connected ?? "nothing")").accessibilityIdentifier("connected")
                    Text("Heart rate: \(monitor.beatsPerMinute.map { "\($0) bpm" } ?? "none")")
                        .font(.largeTitle.bold())
                        .accessibilityIdentifier("heartRate")
                    Text("Sensor on: \(monitor.location ?? "unknown")").accessibilityIdentifier("location")
                    Text("Battery: \(monitor.battery.map { "\($0)%" } ?? "unknown")").accessibilityIdentifier("battery")
                }
                Section {
                    Button("Reset energy expended") { monitor.resetEnergy() }
                        .disabled(monitor.controlPoint == nil)
                    if let status = monitor.resetStatus {
                        Text(status).accessibilityIdentifier("resetStatus")
                    }
                }
                Section("Found") {
                    if monitor.found.isEmpty {
                        Text("Looking for heart-rate straps").foregroundStyle(.secondary)
                    }
                    ForEach(monitor.found) { strap in
                        Button("\(strap.name), \(strap.rssi) dBm") { monitor.connect(strap) }
                    }
                }
            }
            .navigationTitle("Pulse")
        }
    }
}
