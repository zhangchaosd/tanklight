import Foundation

/// Lamps that only exist in memory. They follow the rules of the real firmware closely enough to
/// exercise the whole app, from adding a lamp to HomeKit, without hardware.
final class SimulatedRadio: LampRadio {
    private(set) var state = RadioState.starting
    var onStateChange: () -> Void = {}
    var isScanning = false
    let fadeTime = Duration.seconds(2)
    var onAdvertisement: (LampAdvertisement) -> Void = { _ in }

    private(set) var lamps: [SimulatedLamp]

    /// `models` is a list such as "NL-5S-530-S41,NL-6S-6140-P32*"; the star marks a lamp that was
    /// switched on just now. `known` are the lamps the app already owns; a real lamp would remember.
    init(models: String, known: [SavedLamp]) {
        lamps = models.split(separator: ",").enumerated().map { index, model in
            let lamp = SimulatedLamp(name: String(model.filter { $0 != "*" }), number: UInt8(index + 1), isFresh: model.hasSuffix("*"))
            known.first { $0.peripheral == lamp.peripheral }.map(lamp.restore)
            return lamp
        }
        Task {
            state = .ready
            onStateChange()
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard isScanning else { continue }
                for lamp in lamps { lamp.advertisement.map(onAdvertisement) }
            }
        }
    }

    func connect(
        to peripheral: UUID, patiently: Bool, received: @escaping ([UInt8]) -> Void, closed: @escaping () -> Void
    ) async throws -> any LampWire {
        guard let lamp = lamps.first(where: { $0.peripheral == peripheral }) else { throw LampError.notInRange }
        repeat {
            try await Task.sleep(for: .milliseconds(200))
        } while patiently && !(lamp.hasPower && lamp.wire == nil)
        guard lamp.hasPower, lamp.wire == nil else { throw LampError.notInRange }
        let wire = SimulatedWire(lamp: lamp, received: received, closed: closed)
        lamp.wire = wire
        lamp.isUnlocked = false
        return wire
    }
}

final class SimulatedWire: LampWire {
    fileprivate let received: ([UInt8]) -> Void
    private let lamp: SimulatedLamp
    private let closed: () -> Void

    fileprivate init(lamp: SimulatedLamp, received: @escaping ([UInt8]) -> Void, closed: @escaping () -> Void) {
        self.lamp = lamp
        self.received = received
        self.closed = closed
    }

    func send(_ bytes: [UInt8]) {
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            if lamp.wire === self { lamp.handle(bytes) }
        }
    }

    func close() {
        guard lamp.wire === self else { return }
        lamp.wire = nil
        closed()
    }
}

final class SimulatedLamp {
    let peripheral: UUID
    let name: String
    let address: [UInt8]

    fileprivate(set) var hasPower = true
    fileprivate(set) var isOn = true {
        didSet { if isOn != oldValue { switched = .now } }
    }
    fileprivate(set) var levels: [UInt8]
    private(set) var followsSchedule = true
    private var switched = ContinuousClock.now - .seconds(60)
    fileprivate var wire: SimulatedWire?
    fileprivate var isUnlocked = false
    private var token: UInt32 = 1_700_000_000               // set by some other app
    private var poweredOn: ContinuousClock.Instant

    /// Ignores this many of the next light commands, like a lost radio message.
    var messagesToLose = 0
    private(set) var lightCommands = 0

    fileprivate init(name: String, number: UInt8, isFresh: Bool) {
        self.name = name
        poweredOn = .now - .seconds(isFresh ? 0 : 3600)
        address = [0x02, 0, 0, 0, 0, number]
        peripheral = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, number))
        levels = Self.levels(of: name, at: 50)
    }

    private static func levels(of name: String, at brightness: Int) -> [UInt8] {
        guard case .supported(let model) = LampModel.support(forLampNamed: name) else { return [0, 0, 0, 0, 0] }
        return model.levels(for: model.presets[1].mix(at: brightness))
    }

    fileprivate func restore(_ saved: SavedLamp) {
        guard case .supported(let model) = LampModel.support(forLampNamed: name) else { return }
        token = saved.token
        isOn = saved.isOn
        levels = model.levels(for: model.preset(named: saved.preset).mix(at: saved.brightness))
    }

    /// The models measured so far, NL-5S-530-S41 and NL-6S-6140-P32, report the levels they are heading
    /// for as soon as they start to fade. These lamps report those of the moment, which is harder to
    /// deal with.
    private var reportedLevels: [UInt8] {
        guard isOn else { return [0, 0, 0, 0, 0] }
        let progress = min(switched.duration(to: .now) / .seconds(1.5), 1)
        return levels.map { UInt8(Double($0) * progress) }
    }

    private var isFresh: Bool { poweredOn.duration(to: .now) < .seconds(600) }

    fileprivate var advertisement: LampAdvertisement? {
        guard hasPower, wire == nil else { return nil }
        let data = [0, 1, 26, 1, 2, 3, 4, 5, isFresh ? 0x82 : 0x83, 1] + address
        return LampAdvertisement(peripheral: peripheral, name: name, data: data, signal: -55)
    }

    /// Pulls the plug for two seconds.
    func powerCycle() {
        hasPower = false
        wire?.close()
        Task {
            try? await Task.sleep(for: .seconds(2))
            hasPower = true
            poweredOn = .now
        }
    }

    func dropConnection() {
        wire?.close()
    }

    /// Someone adds the lamp to another app.
    func changeOwner() {
        token = .random(in: 1...1000)
        wire?.close()
    }

    /// Another program on this Mac shares the connection and tries a password that is wrong.
    func tryWrongPassword() {
        isUnlocked = false
        reply(.tokenReply, [1, 1, 90])
    }

    /// A change that did not come from this app, such as the lamp's own schedule.
    func change(isOn: Bool, levels: [UInt8]? = nil) {
        self.isOn = isOn
        if let levels { self.levels = levels }
        if isUnlocked { report(kind: 2) }
    }

    fileprivate func handle(_ bytes: [UInt8]) {
        guard let frame = Frame(bytes: bytes) else { return }
        switch frame.command {
        case .initialize:
            isOn = true
            levels = Self.levels(of: name, at: 90)
        case .token:
            let kind = frame.body[0]
            let value = frame.body[1...4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if kind == 0 {
                if isFresh { token = value }
                reply(.tokenReply, [0, isFresh ? 0 : 1])
            } else {
                isUnlocked = value == token
                reply(.tokenReply, [1, isUnlocked ? 0 : 1, 90])
            }
        case .mainLight where isUnlocked:
            lightCommands += 1
            if messagesToLose > 0 {
                messagesToLose -= 1
                return
            }
            isOn = frame.body[0] == 1
            followsSchedule = false
            if isOn { levels = Array(frame.body[4..<9]) }
            report(kind: 1)
        case .queryState:                   // a locked lamp still answers questions
            report(kind: 0)
        default:
            break
        }
    }

    private func report(kind: UInt8) {
        reply(.state, [kind, 0, 0, isOn ? 1 : 0, followsSchedule ? 0 : 1, 0] + reportedLevels + [0, 0])
    }

    private func reply(_ command: Frame.Command, _ body: [UInt8]) {
        wire?.received(Frame(command, body).bytes)
    }
}
