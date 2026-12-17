import Foundation
import CoreBluetooth


/// Android's `BluetoothLeScanner` half of `VehicleHandshakeActivity`.
///
/// Same filtering rules: an unfiltered scan lists everything; a normal scan
/// keeps only plausible vehicles (known serial prefix or `0W…`) and drops the
/// `NBNavi*` navigation endpoint. Scanning stops after 8 seconds, like the
/// Android `finishScanRunnable`.
final class VehicleScanner: NSObject {
    struct Hit: Identifiable, Hashable {
        let id: UUID
        let name: String
        let rssi: Int

        var modelLabel: String? { VehicleModelCatalog.scanLabel(name) }
        var isVehicleCandidate: Bool { VehicleModelCatalog.isVehicleCandidate(name) }
    }

    var onHits: (([Hit]) -> Void)?
    var onState: ((CBManagerState) -> Void)?
    var onFinished: ((Bool) -> Void)?   // unfiltered flag

    private var central: CBCentralManager!
    private let queue = DispatchQueue(label: "ninebot.debug.scanner")
    private var hits: [UUID: Hit] = [:]
    private var scanning = false
    private var unfiltered = false
    private var stopWork: DispatchWorkItem?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    func start(unfiltered: Bool) {
        queue.async {
            guard self.central.state == .poweredOn else {
                self.onState?(self.central.state)
                return
            }
            guard !self.scanning else { return }
            self.scanning = true
            self.unfiltered = unfiltered
            self.hits.removeAll()
            self.publish()
            self.central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
            let work = DispatchWorkItem { self.finish() }
            self.stopWork?.cancel()
            self.stopWork = work
            self.queue.asyncAfter(deadline: .now() + 8, execute: work)
        }
    }

    func stop() {
        queue.async { self.finish() }
    }

    private func finish() {
        guard scanning else { return }
        scanning = false
        stopWork?.cancel()
        stopWork = nil
        central.stopScan()
        publish()
        onFinished?(unfiltered)
    }

    private func publish() {
        var values = Array(hits.values)
        if !unfiltered {
            values = values.filter { $0.isVehicleCandidate }
        }
        values.sort { $0.rssi > $1.rssi }
        let list = values
        DispatchQueue.main.async { self.onHits?(list) }
    }
}

extension VehicleScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DispatchQueue.main.async { self.onState?(central.state) }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (advertised?.isEmpty == false ? advertised : peripheral.name) ?? ""
        guard !name.isEmpty else { return }
        hits[peripheral.identifier] = Hit(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        publish()
    }
}
