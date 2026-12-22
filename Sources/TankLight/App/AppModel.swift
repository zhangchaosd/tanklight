import AppKit
import Observation

/// Connects the lamps with HomeKit and keeps both on disk.
@Observable
final class AppModel {
    enum WindowID: String {
        case pairing, addLamp
    }

    let homeKit: HAPServer
    let lamps: LampStore

    /// Set by the command line to bring up a window; the menu bar item opens it.
    var requestedWindow: WindowID?

    @ObservationIgnored private let storage: Storage
    @ObservationIgnored private var control: ControlServer?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    init(storage: Storage, radio: any LampRadio) throws {
        try storage.prepare()
        let saved = storage.load() ?? SavedState(homeKit: .random())
        self.storage = storage
        lamps = LampStore(saved: saved.lamps, nextAccessoryID: saved.nextAccessoryID, radio: radio)

        var didChange: () -> Void = {}
        homeKit = try HAPServer(state: saved.homeKit) { _ in didChange() }
        didChange = { [weak self] in self?.save() }
        lamps.onChange = { [weak self] in self?.changed($0, $1) }
        save()
    }

    func start() {
        publish()
        homeKit.start()
        lamps.start()
        do {
            control = try ControlServer(socket: storage.controlSocket) { [weak self] arguments, progress in
                guard let self else { return ["ok": false] }
                return await Commands(model: self).run(arguments, progress: progress)
            }
        } catch {
            Log.app.error("no control socket: \(error, privacy: .public)")
        }
    }

    func quit() {
        save()
        homeKit.stop()
        NSApplication.shared.terminate(nil)
    }

    /// Writes what is still pending; call before the app quits.
    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        storage.save(SavedState(homeKit: homeKit.state, lamps: lamps.lamps.map(\.saved), nextAccessoryID: lamps.nextAccessoryID))
    }

    private func changed(_ lamp: Lamp?, _ change: Lamp.Change) {
        guard let lamp else {
            save()
            publish()
            return
        }
        switch change {
        case .power: homeKit.valueChanged(.init(aid: lamp.accessoryID, iid: HAPAccessory.powerID))
        case .brightness: homeKit.valueChanged(.init(aid: lamp.accessoryID, iid: HAPAccessory.brightnessID))
        case .details: return save()
        }
        // Dragging a slider causes many changes; one write at the end is enough.
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { save() }
        }
    }

    private func publish() {
        homeKit.publish(lamps.lamps.map(HAPAccessory.light(for:)))
    }
}

private extension HAPAccessory {
    static let powerID = 11
    static let brightnessID = 12

    static func light(for lamp: Lamp) -> HAPAccessory {
        HAPAccessory(
            aid: lamp.accessoryID,
            services: [
                information(name: homeKitName(lamp.name), model: lamp.model.name, serialNumber: lamp.address, identify: {}),
                HAPService(iid: 10, kind: .lightbulb, characteristics: [
                    HAPCharacteristic(iid: powerID, kind: .on, read: { .bool(lamp.isOn) }, write: { value in
                        if case .bool(let isOn) = value { lamp.setPower(isOn) }
                    }),
                    HAPCharacteristic(iid: brightnessID, kind: .brightness, read: { .int(lamp.brightness) }, write: { value in
                        if case .int(let level) = value { lamp.setBrightness(level) }
                    }),
                ]),
            ],
            isReachable: { lamp.isReachable })
    }

    /// HomeKit may refuse names with emoji or punctuation, or that do not start with a letter or digit.
    static func homeKitName(_ name: String) -> String {
        let allowed = name.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "'" }
        let trimmed = allowed.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return trimmed.isEmpty ? "Light" : trimmed
    }
}
