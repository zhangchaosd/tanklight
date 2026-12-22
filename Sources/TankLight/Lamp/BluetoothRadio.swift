import CoreBluetooth

/// Reaches lamps with this Mac's Bluetooth.
final class BluetoothRadio: NSObject, LampRadio {
    private static let lampMarker = CBUUID(string: "FAFF")

    private(set) var state = RadioState.starting
    var onStateChange: () -> Void = {}
    var onAdvertisement: (LampAdvertisement) -> Void = { _ in }
    let fadeTime = Duration.seconds(10)         // on the safe side

    var isScanning = false {
        didSet { if isScanning != oldValue { updateScan() } }
    }

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var wires: [UUID: BluetoothWire] = [:]
    private var lastAdvertisement: [UUID: ContinuousClock.Instant] = [:]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func connect(
        to id: UUID, patiently: Bool, received: @escaping ([UInt8]) -> Void, closed: @escaping () -> Void
    ) async throws -> any LampWire {
        guard state == .ready else { throw LampError.bluetoothUnavailable }
        guard let peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else {
            throw LampError.notInRange
        }
        peripherals[id] = peripheral        // CoreBluetooth does not keep it alive
        let wire = BluetoothWire(peripheral: peripheral, central: central, received: received, closed: closed)
        wires[id] = wire
        do {
            try await wire.open(patiently: patiently)
            return wire
        } catch {
            if wires[id] === wire { wires[id] = nil }
            throw error
        }
    }

    private func updateScan() {
        guard state == .ready else { return }
        if isScanning {
            lastAdvertisement = [:]
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else {
            central.stopScan()
        }
    }
}

extension BluetoothRadio: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        state = switch central.state {
        case .poweredOn: .ready
        case .poweredOff: .off
        case .unauthorized: .denied
        case .unsupported: .unsupported
        default: .starting
        }
        Log.lamp.notice("Bluetooth is \(self.state.rawValue, privacy: .public)")
        if state != .ready {
            // The system drops connections without telling each peripheral.
            let lost = wires.values
            wires = [:]
            peripherals = [:]
            lost.forEach { $0.didDisconnect() }
        }
        updateScan()
        onStateChange()
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber
    ) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
              let advertisement = LampAdvertisement(
                peripheral: peripheral.identifier, name: name, data: Array(data), signal: rssi.intValue)
        else { return }
        // New models show up as unsupported; everything else on the air is not a lamp.
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if case .unknown = LampModel.support(forLampNamed: name), !services.contains(Self.lampMarker) { return }
        if let last = lastAdvertisement[peripheral.identifier], last.duration(to: .now) < .seconds(1) { return }
        lastAdvertisement[peripheral.identifier] = .now
        peripherals[peripheral.identifier] = peripheral
        onAdvertisement(advertisement)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        wires[peripheral.identifier]?.didConnect()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        wires.removeValue(forKey: peripheral.identifier)?.didDisconnect()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        wires.removeValue(forKey: peripheral.identifier)?.didDisconnect()
    }
}

/// Takes one peripheral from "connecting" to "ready to talk" and then carries the messages.
private final class BluetoothWire: NSObject, LampWire {
    private static let service = CBUUID(string: "FFFA")
    private static let toLamp = CBUUID(string: "FF02")
    private static let fromLamp = CBUUID(string: "FF01")

    private let peripheral: CBPeripheral
    private let central: CBCentralManager
    private let received: ([UInt8]) -> Void
    private let closed: () -> Void
    private var toLamp: CBCharacteristic?
    private var opening: CheckedContinuation<Void, any Error>?
    private var timer: Task<Void, any Error>?
    private var isOpen = false

    init(peripheral: CBPeripheral, central: CBCentralManager, received: @escaping ([UInt8]) -> Void, closed: @escaping () -> Void) {
        self.peripheral = peripheral
        self.central = central
        self.received = received
        self.closed = closed
    }

    /// CoreBluetooth itself never gives up connecting, which is what a patient caller wants.
    func open(patiently: Bool) async throws {
        if !patiently { startTimer() }
        defer { timer?.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                opening = continuation
                peripheral.delegate = self
                central.connect(peripheral)
            }
        } onCancel: {
            Task { await self.fail(.disconnected) }
        }
    }

    func send(_ bytes: [UInt8]) {
        guard isOpen, let toLamp else { return }
        peripheral.writeValue(Data(bytes), for: toLamp, type: .withoutResponse)
    }

    func close() {
        central.cancelPeripheralConnection(peripheral)
    }

    func didConnect() {
        startTimer()
        peripheral.discoverServices([Self.service])
    }

    func didDisconnect() {
        if opening != nil { return fail(.disconnected) }
        guard isOpen else { return }
        isOpen = false
        closed()
    }

    private func startTimer() {
        timer?.cancel()
        timer = Task {
            try await Task.sleep(for: .seconds(20))
            fail(.notInRange)
        }
    }

    private func fail(_ error: LampError) {
        guard let opening else { return }
        self.opening = nil
        central.cancelPeripheralConnection(peripheral)
        opening.resume(throwing: error)
    }
}

extension BluetoothWire: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return fail(.notALamp) }
        peripheral.discoverCharacteristics([Self.toLamp, Self.fromLamp], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        toLamp = service.characteristics?.first { $0.uuid == Self.toLamp }
        guard toLamp != nil, let fromLamp = service.characteristics?.first(where: { $0.uuid == Self.fromLamp }) else {
            return fail(.notALamp)
        }
        peripheral.setNotifyValue(true, for: fromLamp)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard error == nil, characteristic.isNotifying else { return fail(.notALamp) }
        guard let opening else { return }
        self.opening = nil
        isOpen = true
        opening.resume()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let value = characteristic.value { received(Array(value)) }
    }
}
