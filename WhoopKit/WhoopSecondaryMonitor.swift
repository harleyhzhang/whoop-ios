@preconcurrency import CoreBluetooth
import Foundation
import Observation

/// Read-only check on a second WHOOP: connects, reads battery and heart rate,
/// and records nothing. Runs on its own central so the main strap's link and
/// background sync are untouched, and disconnects when stopped.
@MainActor
@Observable
final class WhoopSecondaryMonitor: NSObject {
    enum Phase: Equatable { case off, searching, connected, notFound }

    private(set) var phase = Phase.off
    private(set) var name: String?
    private(set) var batteryLevel: Int?
    private(set) var heartRate: Int?
    private(set) var signal: Int?
    private(set) var firmwareVersion: String?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var excluded: UUID?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var poll: Task<Void, Never>?

    private let whoopService = CBUUID(string: "FD4B0001-CCE1-4033-93CE-002D5875F58A")
    private let batteryService = CBUUID(string: "180F")
    private let batteryLevelUUID = CBUUID(string: "2A19")
    private let heartRateService = CBUUID(string: "180D")
    private let heartRateUUID = CBUUID(string: "2A37")
    private let deviceInfoService = CBUUID(string: "180A")
    private let firmwareUUID = CBUUID(string: "2A26")

    /// `excluding` is the main strap, which this never touches.
    func start(excluding mainStrap: UUID?) {
        stop()
        excluded = mainStrap
        phase = .searching
        if let central { search(central) } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.phase == .searching else { return }
            self.central?.stopScan()
            self.phase = .notFound
        }
    }

    func stop() {
        timeout?.cancel()
        poll?.cancel()
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        phase = .off
        name = nil
        batteryLevel = nil
        heartRate = nil
        signal = nil
        firmwareVersion = nil
    }

    private func search(_ central: CBCentralManager) {
        guard central.state == .poweredOn, phase == .searching else { return }
        if let other = central.retrieveConnectedPeripherals(withServices: [whoopService])
            .first(where: { $0.identifier != excluded })
        {
            connect(other)
        } else {
            central.scanForPeripherals(withServices: nil)
        }
    }

    private func connect(_ candidate: CBPeripheral) {
        guard peripheral == nil else { return }
        central?.stopScan()
        peripheral = candidate
        name = candidate.name
        candidate.delegate = self
        central?.connect(candidate)
    }
}

extension WhoopSecondaryMonitor: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        search(central)
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard peripheral.identifier != excluded else { return }
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard
            WhoopBluetoothPolicy.matchesAdvertisement(
                serviceUUIDs: Set(services.map { $0.uuidString.uppercased() }),
                advertisedName: advertisedName, peripheralName: peripheral.name,
                whoopServiceUUID: whoopService.uuidString)
        else { return }
        signal = RSSI.intValue
        connect(peripheral)
        name = advertisedName ?? peripheral.name
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        timeout?.cancel()
        phase = .connected
        peripheral.discoverServices([batteryService, heartRateService, deviceInfoService])
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                peripheral.readRSSI()
                try? await Task.sleep(for: .seconds(5))
            }
            _ = self
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        self.peripheral = nil
        phase = .notFound
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        guard peripheral == self.peripheral else { return }
        poll?.cancel()
        self.peripheral = nil
        phase = .notFound
    }
}

extension WhoopSecondaryMonitor: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics([batteryLevelUUID, heartRateUUID, firmwareUUID], for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.properties.contains(.read) { peripheral.readValue(for: characteristic) }
            if characteristic.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard error == nil, let data = characteristic.value else { return }
        switch characteristic.uuid {
        case batteryLevelUUID:
            if let level = data.first, level <= 100 { batteryLevel = Int(level) }
        case heartRateUUID:
            if let reading = WhoopDecodedRealtime.decodeStandardHeartRate(data) {
                heartRate = reading.heartRate
            }
        case firmwareUUID:
            let version = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            if !version.isEmpty { firmwareVersion = version }
        default: break
        }
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if error == nil { signal = RSSI.intValue }
    }
}
