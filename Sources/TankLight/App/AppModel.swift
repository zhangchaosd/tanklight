import AppKit
import Observation
import ServiceManagement

/// Connects the lamps with HomeKit, keeps both on disk and holds the app's settings.
@Observable
final class AppModel {
    let homeKit: HAPServer
    let lamps: LampStore
    let windows = Windows()

    /// A sleeping Mac cannot answer HomeKit.
    var keepsMacAwake: Bool {
        didSet {
            updateActivity()
            save()
        }
    }

    private var loginItem = SMAppService.mainApp.status

    @ObservationIgnored private let storage: Storage
    @ObservationIgnored private var control: ControlServer?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    init(storage: Storage, radio: any LampRadio) throws {
        let saved = storage.load() ?? SavedState(homeKit: .random())
        self.storage = storage
        keepsMacAwake = saved.keepsMacAwake ?? false
        lamps = LampStore(saved: saved.lamps, nextAccessoryID: saved.nextAccessoryID, radio: radio)

        var didChange: () -> Void = {}
        homeKit = try HAPServer(state: saved.homeKit) { _ in didChange() }
        didChange = { [weak self] in self?.save() }
        lamps.onChange = { [weak self] in self?.changed($0, $1) }
        save()
    }

    func start() {
        updateActivity()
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

    func stop() {
        save()
        homeKit.stop()
    }

    func quit() {
        stop()
        NSApplication.shared.terminate(nil)
    }

    // MARK: Settings

    var opensAtLogin: Bool {
        get { loginItem == .enabled || loginItem == .requiresApproval }
        set {
            do {
                try setOpensAtLogin(newValue)
            } catch {
                Log.app.error("login item: \(error, privacy: .public)")
            }
        }
    }

    /// The user can switch login items off in System Settings, and only there on again.
    var isLoginItemBlocked: Bool { loginItem == .requiresApproval }

    func setOpensAtLogin(_ isEnabled: Bool) throws {
        defer { refreshLoginItem() }
        if isEnabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func refreshLoginItem() {
        loginItem = SMAppService.mainApp.status
    }

    /// Without an activity macOS would slow the app down, since it has no window most of the time.
    private func updateActivity() {
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = ProcessInfo.processInfo.beginActivity(
            options: keepsMacAwake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep,
            reason: "Serving lamps to HomeKit")
    }

    // MARK: Changes

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        storage.save(SavedState(
            homeKit: homeKit.state, lamps: lamps.lamps.map(\.saved), nextAccessoryID: lamps.nextAccessoryID,
            keepsMacAwake: keepsMacAwake))
    }

    private func changed(_ lamp: Lamp?, _ change: Lamp.Change) {
        switch (lamp, change) {
        case (let lamp?, .power):
            homeKit.valueChanged(.init(aid: lamp.accessoryID, iid: HAPAccessory.powerID))
        case (let lamp?, .brightness):
            homeKit.valueChanged(.init(aid: lamp.accessoryID, iid: HAPAccessory.brightnessID))
        case (nil, _), (_, .details):
            save()
            return publish()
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
