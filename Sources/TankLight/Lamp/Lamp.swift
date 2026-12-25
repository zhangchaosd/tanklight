import Foundation
import Observation

nonisolated struct SavedLamp: Codable, Equatable {
    var address: String
    var peripheral: UUID
    var model: String
    var name: String
    var token: UInt32           // the lamp's password, known only to this app
    var accessoryID: Int        // never reused, phones remember it
    var preset: String
    var isOn: Bool
    var brightness: Int
}

/// One lamp as the menu bar and HomeKit see it. Both change it through the same three setters, and
/// both hear about every change through `onChange`, so neither can get ahead of the other.
@Observable
final class Lamp: Identifiable {
    enum Link: Equatable {
        case searching      // not connected (yet)
        case connected
        case refused        // someone else has taken over the lamp; it must be added again
    }

    enum Change {
        case power, brightness, details
    }

    let address: String
    let model: LampModel
    let accessoryID: Int

    private(set) var name: String
    private(set) var preset: LampModel.Preset
    private(set) var isOn: Bool
    private(set) var brightness: Int        // 1...100, kept while the lamp is off
    private(set) var link = Link.searching {
        didSet { if link != .connected, oldValue == .connected { lostSince = .now } }
    }

    @ObservationIgnored var onChange: (Change) -> Void = { _ in }
    @ObservationIgnored private(set) var peripheral: UUID
    @ObservationIgnored private var token: UInt32
    @ObservationIgnored private var lostSince = ContinuousClock.now

    @ObservationIgnored private var connection: LampConnection?
    @ObservationIgnored private var session: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var delivery: Task<Void, Never>?
    @ObservationIgnored private var hasNews = false         // the lamp does not know our latest state yet
    @ObservationIgnored private var attempts = 0            // how often we sent it without seeing it arrive

    @ObservationIgnored private var lampIsOn = false        // as far as we know
    @ObservationIgnored private var fadeTime = Duration.zero
    @ObservationIgnored private var settled = ContinuousClock.now
    @ObservationIgnored private var laterLook: Task<Void, any Error>?

    init(_ saved: SavedLamp, model: LampModel) {
        address = saved.address
        peripheral = saved.peripheral
        token = saved.token
        accessoryID = saved.accessoryID
        name = saved.name
        preset = model.preset(named: saved.preset)
        isOn = saved.isOn
        brightness = min(max(saved.brightness, 1), 100)
        self.model = model
    }

    nonisolated var id: String { address }

    /// For the log, which is no place for the names that people give their lamps.
    private var label: String { "\(model.name) #\(accessoryID)" }

    var saved: SavedLamp {
        SavedLamp(
            address: address, peripheral: peripheral, model: model.name, name: name, token: token,
            accessoryID: accessoryID, preset: preset.name, isOn: isOn, brightness: brightness)
    }

    /// Since when the lamp has been out of reach.
    var searchTime: Duration {
        link == .searching ? lostSince.duration(to: .now) : .zero
    }

    /// Short interruptions are normal with Bluetooth, so HomeKit only hears about longer ones.
    var isReachable: Bool {
        switch link {
        case .connected: true
        case .searching: searchTime < .seconds(30)
        case .refused: false
        }
    }

    // MARK: Changes by the user, from the menu bar or from HomeKit

    func setPower(_ isOn: Bool) {
        if self.isOn != isOn {
            self.isOn = isOn
            onChange(.power)
        }
        deliver()
    }

    /// 0 switches the lamp off and keeps the last brightness for the next time.
    func setBrightness(_ value: Int) {
        guard value > 0 else { return setPower(false) }
        let value = min(value, 100)
        if brightness != value {
            brightness = value
            onChange(.brightness)
        }
        if isOn { deliver() }
    }

    /// The switch and the slider in the menu. As in the Home app, moving the slider switches a lamp on.
    var power: Bool {
        get { isOn }
        set { setPower(newValue) }
    }

    var level: Double {
        get { Double(brightness) }
        set {
            guard Int(newValue) != brightness || !isOn else { return }
            setBrightness(max(Int(newValue), 1))
            if !isOn { setPower(true) }
        }
    }

    var presetName: String {
        get { preset.name }
        set { setPreset(newValue) }
    }

    func setPreset(_ name: String) {
        preset = model.preset(named: name)
        onChange(.details)
        if isOn { deliver() }
    }

    func rename(_ name: String) {
        self.name = name
        onChange(.details)
    }

    private var levels: [UInt8] {
        model.levels(for: preset.mix(at: brightness))
    }

    /// Sends the current state soon. Changes that come in quick succession go out together, so that
    /// "on" and "60 %" from HomeKit become one message and the lamp fades straight to 60 %.
    func deliver() {
        hasNews = true
        attempts = 0
        startDelivery()
    }

    private func startDelivery() {
        guard delivery == nil else { return }
        delivery = Task {
            try? await Task.sleep(for: .milliseconds(50))
            while hasNews, let connection {
                if attempts > 0 { await unlockAgain() }
                hasNews = false
                attempts += 1
                if isOn != lampIsOn { settle() }
                lampIsOn = isOn
                Log.lamp.info("\(self.label, privacy: .public): set \(self.isOn ? "on" : "off", privacy: .public) \(self.levels, privacy: .public)")
                connection.send(.mainLight(isOn: isOn, levels: levels))
                try? await Task.sleep(for: .milliseconds(150))
                // A lamp reports after every message that it got. Ask once things are quiet, in case
                // one was lost.
                if !hasNews {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !hasNews { await refresh() }
                }
            }
            delivery = nil
        }
    }

    /// A lamp that ignored a message may have locked itself. That happens when another program on this
    /// Mac, which shares the connection, tries a wrong password. Questions are still answered then.
    private func unlockAgain() async {
        guard let connection, !connection.isBusy else { return }
        if (try? await connection.unlock(with: token)) == nil { connection.close() }
    }

    /// Lamps fade when they are switched on or off. Until that is over, the levels they report may be
    /// halfway: they are no reason to send a message again, which would cut the fade short, and none
    /// to change the brightness we show. So have another look afterwards.
    private func settle() {
        settled = .now + fadeTime
        laterLook?.cancel()
        laterLook = Task {
            try await Task.sleep(until: settled)
            await refresh()
        }
    }

    private var isSettling: Bool { ContinuousClock.now < settled }

    // MARK: Connection

    func start(over radio: any LampRadio) {
        guard session == nil else { return }
        fadeTime = radio.fadeTime
        session = Task {
            var delay = Duration.seconds(1)
            while !Task.isCancelled {
                do {
                    try await stayConnected(over: radio)
                    delay = .seconds(1)
                } catch {
                    let isRefused = error as? LampError == .tokenRejected
                    link = isRefused ? .refused : .searching
                    delay = isRefused ? .seconds(300) : min(delay * 2, .seconds(30))
                    Log.lamp.info("\(self.label, privacy: .public): \(error, privacy: .public)")
                }
                guard !Task.isCancelled else { break }
                let pause = Task { [delay] in _ = try? await Task.sleep(for: delay) }
                self.pause = pause
                await pause.value
            }
        }
    }

    func stop() async {
        session?.cancel()
        pause?.cancel()
        laterLook?.cancel()
        connection?.close()
        await session?.value
        session = nil
    }

    /// Bluetooth came back: no need to wait for the next attempt.
    func retrySoon() {
        if link != .refused { pause?.cancel() }
    }

    /// macOS can give a lamp a new identifier, for example after a reset of its Bluetooth settings.
    func moved(to peripheral: UUID, over radio: any LampRadio) async {
        guard peripheral != self.peripheral else { return }
        self.peripheral = peripheral
        onChange(.details)
        guard session != nil else { return }
        await stop()
        start(over: radio)
    }

    private func stayConnected(over radio: any LampRadio) async throws {
        let connection = try await LampConnection.open(peripheral, patiently: true, over: radio)
        defer { connection.close() }
        try await connection.unlock(with: token)
        let report = try await connection.state()
        try Task.checkCancellation()
        connection.onReport = { [weak self] in self?.received($0) }
        self.connection = connection
        let wasReachable = isReachable
        link = .connected
        Log.lamp.notice("\(self.label, privacy: .public): connected, \(report.description, privacy: .public)")

        lampIsOn = report.isOn
        settle()                            // it may have got power just now
        if hasNews || attempts > 0, wasReachable {
            hasNews = true
            startDelivery()                 // finish what the interruption held up
        } else {
            hasNews = false
            attempts = 0
            adopt(report)
        }
        let heartbeat = Task {
            while true {
                try await Task.sleep(for: .seconds(60))
                await refresh()
            }
        }
        await connection.closed()
        heartbeat.cancel()
        self.connection = nil
        link = .searching
        Log.lamp.notice("\(self.label, privacy: .public): disconnected")
    }

    /// Asks the lamp for its state; `received` gets the answer. A lamp that no longer answers is
    /// reconnected.
    private func refresh() async {
        guard let connection, !connection.isBusy else { return }
        if (try? await connection.state()) == nil { connection.close() }
    }

    private func received(_ report: LampReport) {
        Log.lamp.info("\(self.label, privacy: .public): reports \(report.description, privacy: .public)")
        guard !hasNews else { return }
        lampIsOn = report.isOn
        if report.isOn == isOn, !isOn || report.levels == levels {
            attempts = 0
        } else if report.isOn == isOn, isSettling {
            // probably on its way there
        } else if (1...2).contains(attempts) {
            hasNews = true                  // our message got lost
            startDelivery()
        } else if attempts == 0 || !isSettling {
            attempts = 0
            adopt(report)                   // changed by a button, a schedule or a power cut
        }
    }

    private func adopt(_ report: LampReport) {
        if report.isOn != isOn {
            isOn = report.isOn
            onChange(.power)
            settle()
        }
        guard isOn, !isSettling else { return }
        let level = preset.brightness(of: report.levels, in: model, current: brightness)
        if level != brightness {
            brightness = level
            onChange(.brightness)
        }
    }
}
