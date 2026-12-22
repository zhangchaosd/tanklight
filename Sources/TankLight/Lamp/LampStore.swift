import Foundation
import Observation

/// A lamp that is on the air right now, whether or not it belongs to this app.
struct NearbyLamp: Identifiable {
    var advertisement: LampAdvertisement
    var support: LampModel.Support
    var lastSeen: ContinuousClock.Instant

    var id: String { advertisement.address }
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
                try? await Task.sleep(for: .seconds(10))
                updateScanning()
            }
        }
    }

    func lamp(_ address: String) -> Lamp? {
        lamps.first { $0.address == address }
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

    /// Besides the user's searches, scanning helps to find a lamp again that lost its connection.
    private func updateScanning() {
        radio.isScanning = searchers > 0 || lamps.contains { $0.link == .searching }
    }

    private func found(_ advertisement: LampAdvertisement) {
        lamp(advertisement.address)?.retrySoon(at: advertisement.peripheral)
        guard searchers > 0 else { return }
        let entry = NearbyLamp(
            advertisement: advertisement, support: LampModel.support(forLampNamed: advertisement.name), lastSeen: .now)
        if let index = nearby.firstIndex(where: { $0.id == entry.id }) {
            nearby[index] = entry
        } else {
            nearby.append(entry)
        }
    }

    private func radioChanged() {
        radioState = radio.state
        if radio.state == .ready { lamps.forEach { $0.retrySoon() } }
        updateScanning()
    }

    // MARK: Adding and removing

    /// Takes over a lamp that was just switched on. It does not matter whether the lamp is new or
    /// belongs to someone's app account; nothing is sent over the internet.
    func add(_ address: String, name: String? = nil) async throws -> Lamp {
        guard radio.state == .ready else { throw LampError.bluetoothUnavailable }
        guard let found = nearby.first(where: { $0.id == address }) else { throw LampError.notInRange }
        guard case .supported(let model) = found.support else { throw LampError.notALamp }
        guard found.advertisement.isReadyToAdd else { throw LampError.notReadyToAdd }

        let previous = lamp(address)
        await previous?.stop()

        let token = UInt32.random(in: 1_000_000_000...1_999_999_999)
        let report: LampReport
        do {
            let connection = try await LampConnection.open(found.advertisement.peripheral, over: radio)
            defer { connection.close() }
            try await connection.claim(with: token)
            report = try await connection.state()
        } catch {
            previous?.start(over: radio)
            throw error
        }

        // Keep the colours the lamp shows right now if they are one of the known presets.
        let preset = model.presets.first { $0.steps.contains { model.levels(for: $0.mix) == report.levels } }
            ?? model.defaultPreset
        let lamp = Lamp(
            SavedLamp(
                address: address,
                peripheral: found.advertisement.peripheral,
                model: model.name,
                name: name ?? previous?.name ?? defaultName(),
                token: token,
                accessoryID: previous?.accessoryID ?? nextAccessoryID,
                preset: previous?.preset.name ?? preset.name,
                isOn: report.isOn,
                brightness: report.isOn ? preset.brightness(of: report.levels, in: model, current: 100) : previous?.brightness ?? 100),
            model: model)
        if previous == nil { nextAccessoryID += 1 }
        lamps.removeAll { $0.address == address }
        lamps.append(lamp)
        Log.lamp.notice("added \(model.name, privacy: .public)")
        watch(lamp)
        onChange(nil, .details)
        return lamp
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
