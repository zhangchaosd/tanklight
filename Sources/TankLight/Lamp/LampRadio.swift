import Foundation

/// The way to reach lamps: this Mac's Bluetooth, or made-up lamps for tests.
protocol LampRadio: AnyObject {
    var state: RadioState { get }
    var onStateChange: () -> Void { get set }

    /// While true, `onAdvertisement` is called for every lamp in range, about once a second each.
    var isScanning: Bool { get set }
    var onAdvertisement: (LampAdvertisement) -> Void { get set }

    /// How long a lamp may take to fade in or out.
    var fadeTime: Duration { get }

    /// Returns once messages can be exchanged. A patient caller waits as long as it takes for the lamp
    /// to come into range. `received` gets every message, `closed` is called once when the connection
    /// has ended for whatever reason.
    func connect(
        to peripheral: UUID, patiently: Bool, received: @escaping ([UInt8]) -> Void, closed: @escaping () -> Void
    ) async throws -> any LampWire
}

/// An open connection.
protocol LampWire: AnyObject {
    func send(_ bytes: [UInt8])
    func close()
}

nonisolated enum RadioState: String {
    case starting, ready, off, denied, unsupported
}

nonisolated enum LampError: Error, Equatable {
    case bluetoothUnavailable
    case notInRange
    case noReply
    case disconnected
    case tokenRejected
    case notReadyToAdd
    case notALamp
    case unsupported
}
