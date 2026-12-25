import Foundation
import Observation

/// A lamp that is on the air right now, whether or not it belongs to this app.
struct NearbyLamp: Identifiable {
    var advertisement: LampAdvertisement
    var support: LampModel.Support
    var lastSeen: ContinuousClock.Instant

    var id: String { advertisement.address }
}

/// What adding a lamp is waiting for.
enum AddingStep: Equatable {
    case looking        // not on the air: no power, or connected to another app
    case powerCycle     // in range, but switched on too long ago
    case connecting
}

/// The user's lamps and the search for new ones.
@Observable
final class LampStore {
    private(set) var lamps: [Lamp]
    private(set) var nearby: [NearbyLamp] = []
    private(set) var radioState: RadioState

    /// Called with a lamp when that lamp changed, and with nil when lamps came or went.
    @ObservationIgnored var onChange: (Lamp?, Lamp.Change) -> Void = { _, _ in }
    @ObservationIgnored private(set) var nextAccessoryID: Int

    @ObservationIgnored let radio: any LampRadio
    @ObservationIgnored private var searchers = 0
    @ObservationIgnored private var isLookingForLostLamps = false

    init(saved: [SavedLamp], nextAccessoryID: Int, radio: any LampRadio) {
        self.radio = radio
        self.nextAccessoryID = nextAccessoryID
        radioState = radio.state
        lamps = saved.compactMap { saved in
            LampModel.all.first { $0.name == saved.model }.map { Lamp(saved, model: $0) }
        }
    }

    func start() {
        radio.onAdvertisement = { [weak self] in self?.found($0) }
        radio.onStateChange = { [weak self] in self?.radioChanged() }
        lamps.forEach(watch)
        radioChanged()
        Task {
            while true {
                try? await Task.sleep(for: .seconds(50))
                isLookingForLostLamps = lamps.contains { $0.searchTime > .seconds(60) }
                updateScanning()
                try? await Task.sleep(for: .seconds(10))
                isLookingForLostLamps = false
                updateScanning()
            }
        }
    }

    func lamp(_ address: String) -> Lamp? {
        lamps.first { $0.address == address }
    }

    func isAdded(_ address: String) -> Bool {
        lamp(address) != nil
    }

    // MARK: Searching

    /// Keeps `nearby` up to date until the calling task is cancelled.
    func search() async {
        searchers += 1
        updateScanning()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            nearby.removeAll { $0.lastSeen.duration(to: .now) > .seconds(6) }
        }
        searchers -= 1
        if searchers == 0 { nearby = [] }
        updateScanning()
    }

    /// Lamps reconnect without scanning unless macOS has given them a new identifier, so a short scan
    /// once a minute is enough for those that stay away.
    private func updateScanning() {
        radio.isScanning = searchers > 0 || isLookingForLostLamps
    }

    private func found(_ advertisement: LampAdvertisement) {
        if let lamp = lamp(advertisement.address), lamp.link == .searching {
            Task { await lamp.moved(to: advertisement.peripheral, over: radio) }
        }
        guard searchers > 0 else { return }
        let entry = NearbyLamp(
            advertisement: advertisement, support: LampModel.support(forLampNamed: advertisement.name), lastSeen: .now)
        if let index = nearby.firstIndex(where: { $0.id == entry.id }) {
            nearby[index] = entry
        } else {
            nearby.append(entry)
        }
        // A lamp moves to the top when it is switched on, which shows which one it is.
        nearby.sort {
            ($0.advertisement.isReadyToAdd ? 0 : 1, $0.advertisement.name, $0.id)
                < ($1.advertisement.isReadyToAdd ? 0 : 1, $1.advertisement.name, $1.id)
        }
    }

    private func radioChanged() {
        radioState = radio.state
        if radio.state == .ready { lamps.forEach { $0.retrySoon() } }
        updateScanning()
    }

    // MARK: Adding and removing

    /// Adds a lamp as soon as it has been switched off and on again. It does not matter whether the
    /// lamp is new or belongs to someone's app account; nothing is sent over the internet.
    func add(
        _ address: String, name: String? = nil, timeout: Duration = .seconds(600), progress: (AddingStep) -> Void = { _ in }
    ) async throws -> Lamp {
        let search = Task { await self.search() }
        defer { search.cancel() }
        // A lamp that this app is connected to does not show up on the air.
        let previous = lamp(address)
        await previous?.stop()
        do {
            return try await claimWhenReady(address, name: name, timeout: timeout, progress: progress)
        } catch {
            previous?.start(over: radio)
            throw error
        }
    }

    private func claimWhenReady(
        _ address: String, name: String?, timeout: Duration, progress: (AddingStep) -> Void
    ) async throws -> Lamp {
        let deadline = ContinuousClock.now + timeout
        while true {
            let found = nearby.first { $0.id == address }
            let obstacle: LampError
            switch found?.support {
            case .none:
                progress(.looking)
                obstacle = .notInRange
            case .olderGeneration, .unknown:
                throw LampError.unsupported
            case .supported where found?.advertisement.isReadyToAdd == false:
                progress(.powerCycle)
                obstacle = .notReadyToAdd
            case .supported:
                progress(.connecting)
                do {
                    return try await claim(address, name: name)
                } catch let error as LampError {
                    Log.lamp.error("could not add a lamp: \(error, privacy: .public)")
                    obstacle = error        // Bluetooth is not perfect, so try again
                }
            }
            guard ContinuousClock.now < deadline else { throw obstacle }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private func claim(_ address: String, name: String?) async throws -> Lamp {
        guard radio.state == .ready else { throw LampError.bluetoothUnavailable }
        guard let found = nearby.first(where: { $0.id == address }) else { throw LampError.notInRange }
        guard case .supported(let model) = found.support else { throw LampError.unsupported }
        guard found.advertisement.isReadyToAdd else { throw LampError.notReadyToAdd }

        let token = UInt32.random(in: 1_000_000_000...1_999_999_999)
        let report = try await LampConnection.use(found.advertisement.peripheral, over: radio) { connection in
            try await connection.claim(with: token)
            return try await connection.state()
        }

        let previous = lamp(address)?.saved
        var saved = previous ?? newcomer(address, model: model, showing: report)
        saved.peripheral = found.advertisement.peripheral
        saved.token = token
        saved.isOn = report.isOn
        if let name { saved.name = name }

        let lamp = Lamp(saved, model: model)
        if previous == nil { nextAccessoryID += 1 }
        lamps.removeAll { $0.address == address }
        lamps.append(lamp)
        Log.lamp.notice("added \(model.name, privacy: .public)")
        watch(lamp)
        // Adding resets a lamp to its factory colours, and some then follow a schedule of the factory.
        // This ends that and brings back the colours we know.
        lamp.deliver()
        onChange(nil, .details)
        return lamp
    }

    /// A lamp that is new here keeps what it shows, its factory colours.
    private func newcomer(_ address: String, model: LampModel, showing report: LampReport) -> SavedLamp {
        let preset = model.presets.first { $0.steps.contains { model.levels(for: $0.mix) == report.levels } }
            ?? model.defaultPreset
        return SavedLamp(
            address: address, peripheral: UUID(), model: model.name, name: defaultName(), token: 0,
            accessoryID: nextAccessoryID, preset: preset.name, isOn: report.isOn,
            brightness: report.isOn ? preset.brightness(of: report.levels, in: model, current: 100) : 100)
    }

    /// Forgets a lamp. It keeps shining as it is and can be added again, here or in the vendor app.
    func remove(_ lamp: Lamp) async {
        lamps.removeAll { $0.id == lamp.id }
        onChange(nil, .details)
        await lamp.stop()
    }

    private func watch(_ lamp: Lamp) {
        lamp.onChange = { [weak self, weak lamp] change in self?.onChange(lamp, change) }
        lamp.start(over: radio)
    }

    private func defaultName() -> String {
        let base = String(localized: "水族灯")
        let taken = Set(lamps.map(\.name))
        return taken.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }! : base
    }
}
