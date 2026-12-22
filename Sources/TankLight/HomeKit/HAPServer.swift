import CryptoKit
import dnssd
import Foundation
import Network
import Observation

/// A HomeKit bridge: advertises itself on the local network, keeps the list of paired controllers
/// and serves the accessories to them.
@Observable
final class HAPServer {
    enum NetworkState: Equatable {
        case stopped
        case starting               // also while the user has not answered the permission dialog
        case advertised(port: UInt16)
        case denied                 // no permission to use the local network
        case failed(String)         // is tried again
    }

    private(set) var state: HAPState {
        didSet { if state != oldValue { save(state) } }
    }
    private(set) var network = NetworkState.stopped

    @ObservationIgnored private(set) var accessories: [HAPAccessory] = []
    @ObservationIgnored var failedSetups = 0
    @ObservationIgnored let signingKey: Curve25519.Signing.PrivateKey

    @ObservationIgnored private let save: (HAPState) -> Void
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var sessions: [ObjectIdentifier: HAPSession] = [:]
    @ObservationIgnored private var writer: HAPSession?

    private static let sessionLimit = 64

    init(state: HAPState, save: @escaping (HAPState) -> Void) throws {
        self.state = state
        self.save = save
        signingKey = try .init(rawRepresentation: state.signingKey)
    }

    var name: String {
        "TankLight " + state.deviceID.filter { $0 != ":" }.suffix(4)
    }

    var connectionCount: Int {
        sessions.values.count { $0.controllerID != nil }
    }

    // MARK: Accessories

    /// Replaces the accessories behind the bridge. Controllers fetch the list again when its shape changed.
    func publish(_ bridged: [HAPAccessory]) {
        accessories = [.bridge(name: name, serialNumber: state.deviceID)] + bridged
        let shape = accessories.map { $0.json(includingValue: { !$0.kind.isLive && $0.kind != .name }) }
        let data = try! JSONSerialization.data(withJSONObject: shape, options: .sortedKeys)
        let fingerprint = Data(SHA256.hash(data: data)).base64EncodedString()
        if fingerprint != state.fingerprint {
            var next = state
            if next.fingerprint != nil { next.configNumber = next.configNumber % 65535 + 1 }
            next.fingerprint = fingerprint
            state = next
        }
        advertise()
    }

    func accessory(_ aid: Int) -> HAPAccessory? {
        accessories.first { $0.aid == aid }
    }

    /// Pushes a new value to every subscribed controller except the one that is writing it.
    func valueChanged(_ id: CharacteristicID) {
        for session in sessions.values where session !== writer { session.valueChanged(id) }
    }

    func performWrite(from session: HAPSession, _ write: () -> Void) {
        writer = session
        write()
        writer = nil
    }

    // MARK: Controllers

    func add(_ controller: HAPState.Controller) {
        state.controllers.removeAll { $0.id == controller.id }
        state.controllers.append(controller)
        Log.homeKit.notice("paired with controller \(self.state.controllers.count, privacy: .public)")
        advertise()
    }

    func removeController(_ id: String) {
        state.controllers.removeAll { $0.id == id }
        // Without an admin nobody could manage the bridge any more, so start over.
        if !state.controllers.contains(where: \.isAdmin) { state.controllers = [] }
        Log.homeKit.notice("removed a controller, \(self.state.controllers.count, privacy: .public) left")
        closeOrphanedSessions()
        advertise()
    }

    /// Forgets all controllers, for example when the bridge was removed from a phone that is gone.
    func resetPairings() {
        state.controllers = []
        failedSetups = 0
        closeOrphanedSessions()
        advertise()
    }

    private func closeOrphanedSessions() {
        let known = Set(state.controllers.map(\.id))
        for session in sessions.values {
            if let id = session.controllerID, !known.contains(id) { session.close() }
        }
    }

    // MARK: Network

    func start() {
        guard listener == nil else { return }
        if network == .stopped { network = .starting }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        tcp.keepaliveInterval = 15
        tcp.keepaliveCount = 4
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let port = state.port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        guard let listener = try? NWListener(using: parameters, on: port) else { return retry(after: nil) }
        self.listener = listener

        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.listenerChanged(to: state) }
        }
        listener.serviceRegistrationUpdateHandler = { [weak self] change in
            MainActor.assumeIsolated {
                guard let self, case .add = change, let port = self.listener?.port?.rawValue else { return }
                self.network = .advertised(port: port)
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        advertise()
        listener.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for session in sessions.values { session.close() }
        sessions = [:]
        network = .stopped
    }

    private func listenerChanged(to newState: NWListener.State) {
        switch newState {
        case .ready:
            if let port = listener?.port?.rawValue, port != state.port { state.port = port }
        case .waiting(let error), .failed(let error):
            Log.homeKit.error("listener: \(error, privacy: .public)")
            if case .posix = error { state.port = nil }        // may be taken by another program
            retry(after: error)
        default:
            break
        }
    }

    /// Replaces the listener after a while. Controllers that are connected already stay connected.
    private func retry(after error: NWError?) {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        let isDenied = if case .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) = error { true } else { false }
        network = isDenied ? .denied : .failed(error?.localizedDescription ?? "no listener")
        Task {
            try? await Task.sleep(for: .seconds(5))
            if network != .stopped { start() }
        }
    }

    private func advertise() {
        listener?.service = NWListener.Service(name: name, type: "_hap._tcp", txtRecord: NWTXTRecord([
            "c#": String(state.configNumber),
            "ci": String(HAPState.category),
            "ff": "0",
            "id": state.deviceID,
            "md": "TankLight Bridge",
            "pv": "1.1",
            "s#": "1",
            "sf": state.isPaired ? "0" : "1",
            "sh": state.setupHash,
        ]))
    }

    private func accept(_ connection: NWConnection) {
        guard sessions.count < Self.sessionLimit else { return connection.cancel() }
        let session = HAPSession(server: self) { bytes in
            connection.send(content: Data(bytes), completion: .idempotent)
        } disconnect: {
            // Lets replies that are still on their way out arrive first.
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
        let key = ObjectIdentifier(session)
        sessions[key] = session
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed: connection.cancel()
                case .cancelled: self?.sessions[key] = nil
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(on: connection, for: session)
    }

    private func receive(on connection: NWConnection, for session: HAPSession) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                if let data, !data.isEmpty { session.receive(Array(data)) }
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self?.receive(on: connection, for: session)
                }
            }
        }
    }
}
