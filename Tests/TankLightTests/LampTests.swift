import Foundation
import Testing
@testable import TankLight

/// The expected bytes come from an earlier implementation that has been controlling real lamps.
struct FrameTests {
    @Test func `builds the messages lamps understand`() throws {
        #expect(hex(Frame.initialize.bytes) == "5a070105000067")
        #expect(hex(Frame.queryState.bytes) == "5a08011500000078")
        #expect(hex(Frame.setToken(1_700_000_000).bytes) == "5a0d01060000006553f1006a81")
        #expect(hex(Frame.verifyToken(1_700_000_000).bytes) == "5a0d01060000016553f1006a82")
        #expect(hex(Frame.mainLight(isOn: true, levels: [1, 2, 3, 4, 5]).bytes) == "5a1701100000010100000102030405e8030c000000008a")
        #expect(hex(Frame.mainLight(isOn: false, levels: [1, 2, 3, 4, 5]).bytes) == "5a17011000000001000000000000000000" + "0c000000008f")
    }

    @Test(arguments: [("Asia/Shanghai", "5a10010400000000081a0101073b3b10"), ("America/New_York", "5a1001040000000085190c1f123b3bc0")])
    func `sets the clock in local time`(zone: String, expected: String) throws {
        let zone = try #require(TimeZone(identifier: zone))
        #expect(hex(Frame.syncTime(Date(timeIntervalSince1970: 1_767_225_599), in: zone).bytes) == expected)
    }

    @Test func `reads both header forms`() throws {
        let state: [UInt8] = [0, 0, 0, 1, 1, 0, 37, 116, 89, 53, 110, 0, 0]
        let short = try #require(Frame(bytes: Frame(.state, state).bytes))
        #expect(LampReport(short) == LampReport(Frame(.state, state)))
        #expect(LampReport(short)?.isOn == true)
        #expect(LampReport(short)?.followsSchedule == false)
        #expect(LampReport(short)?.levels == [37, 116, 89, 53, 110])

        var long: [UInt8] = [0x6A, 0, 1, 7, 0, 9, 20, 0, 0, 0] + state
        long[1] = UInt8(long.count + 1)
        long.append(long.reduce(0, &+))
        #expect(Frame(bytes: long) == Frame(.state, state))
    }

    @Test func `ignores damaged and foreign messages`() {
        let good = Frame.queryState.bytes
        for index in good.indices {
            var bad = good
            bad[index] ^= 0x10
            #expect(Frame(bytes: bad) == nil)
            #expect(Frame(bytes: Array(good[..<index])) == nil)
        }
        for length in 0..<40 {
            for _ in 0..<50 { _ = Frame(bytes: [UInt8].random(count: length)) }       // must not crash
            for start: UInt8 in [0x5A, 0x6A] where length > 0 {
                for claimed in 0...UInt8(length + 1) {
                    for header in 0...UInt8(12) {
                        var bytes = [start, claimed, 1, header] + [UInt8](repeating: 20, count: length)
                        if claimed >= 1, Int(claimed) <= bytes.count { bytes[Int(claimed) - 1] = bytes[..<(Int(claimed) - 1)].reduce(0, &+) }
                        _ = Frame(bytes: bytes)
                    }
                }
            }
        }
    }
}

struct LampAdvertisementTests {
    private func advertisement(flags: UInt8, count: Int = 16) -> LampAdvertisement? {
        let data: [UInt8] = [0, 1, 26, 1, 2, 3, 4, 5, flags, 1, 0x02, 0, 0, 0, 0xAB, 0xCD]
        return LampAdvertisement(peripheral: UUID(), name: "NL-5S-530-S41", data: Array(data.prefix(count)), signal: -50)
    }

    @Test func `knows when a lamp was just switched on`() {
        #expect([0x80, 0x82, 0x00].map { advertisement(flags: $0)?.isReadyToAdd } == [true, true, true])
        #expect([0x81, 0x83, 0x01].map { advertisement(flags: $0)?.isReadyToAdd } == [false, false, false])
        #expect(advertisement(flags: 0x82)?.address == "02:00:00:00:AB:CD")
        #expect(advertisement(flags: 0x82, count: 9) == nil)
        #expect(advertisement(flags: 0x00, count: 10)?.isReadyToAdd == true)
    }
}

nonisolated struct LampModelTests {
    static let presets = LampModel.all.flatMap { model in model.presets.map { (model, $0) } }

    /// Many models share a table; one of each is enough for the slow checks.
    static let distinct = Dictionary(grouping: presets) { model, preset in
        "\(preset.steps.map { model.levels(for: $0.mix) })"
    }.values.map { $0[0] }

    @Test func `the tables are complete`() {
        #expect(LampModel.all.count == 89)
        #expect(Self.presets.count == 947)
        #expect(LampModel.all.allSatisfy { $0.channelOrder.count == 5 && !$0.presets.isEmpty })
    }

    /// The one property that protects the hardware.
    @Test func `the fan is never slower than the vendor's at the same brightness`() {
        for (model, preset) in Self.presets {
            var previous = Mix.off
            for brightness in 1...100 {
                let mix = preset.mix(at: brightness)
                let required = preset.steps.first { $0.position * 100 >= Double(brightness) - 1e-6 }!.mix
                #expect(mix.fan == required.fan && mix.fan >= previous.fan, "\(model.name) \(preset.name) \(brightness)")
                for channel in [\Mix.red, \.white, \.green, \.blue] {
                    #expect(mix[keyPath: channel] <= max(required[keyPath: channel], previous[keyPath: channel]))
                }
                previous = mix
            }
            #expect(preset.mix(at: 100) == preset.steps.last!.mix)
            #expect(preset.mix(at: 500) == preset.steps.last!.mix)
        }
    }

    @Test(arguments: 0..<8) func `every brightness can be read back from the lamp`(part: Int) {
        for (index, (model, preset)) in Self.distinct.enumerated() where index % 8 == part {
            for brightness in 1...100 {
                let levels = model.levels(for: preset.mix(at: brightness))
                #expect(preset.brightness(of: levels, in: model, current: brightness) == brightness)
                let read = preset.brightness(of: levels, in: model, current: 50)
                #expect(model.levels(for: preset.mix(at: read)) == levels, "\(model.name) \(preset.name) \(brightness) → \(read)")
            }
        }
    }

    @Test func `foreign colours are matched by their light`() throws {
        let model = try #require(LampModel.all.first { $0.name == "NL-6S-6140-P32" })
        let other = model.levels(for: model.preset(named: "自然/自然").mix(at: 50))
        let read = model.preset(named: "AT6/正白").brightness(of: other, in: model, current: 100)
        #expect((40...60).contains(read))
        #expect(model.defaultPreset.brightness(of: [0, 0, 0, 0, 0], in: model, current: 100) == 1)
    }

    @Test func `finds models by the name a lamp broadcasts`() {
        func found(_ name: String) -> String {
            switch LampModel.support(forLampNamed: name) {
            case .supported(let model): model.name
            case .olderGeneration(let name): "older \(name)"
            case .unknown: "unknown"
            }
        }
        for model in LampModel.all { #expect(found(model.name) == model.name) }
        #expect(found("NL-5S-530-S41-AB12") == "NL-5S-530-S41")
        #expect(found("N530S-AT5-Z03") == "older N530S-AT5-Z03")
        #expect(found("iPhone") == "unknown")
        #expect(found("") == "unknown")
    }
}

/// How one lamp behaves over time, with made-up lamps.
struct LampBehaviourTests {
    let store: LampStore
    let radio: SimulatedRadio

    init() async throws {
        radio = SimulatedRadio(models: "NL-5S-530-S41*", known: [])
        store = LampStore(saved: [], nextAccessoryID: 2, radio: radio)
        store.start()
    }

    private func add() async throws -> Lamp {
        let before = radio.lamps[0].lightCommands
        let lamp = try await store.add("02:00:00:00:00:01", timeout: .seconds(10))
        try await until { lamp.link == .connected && radio.lamps[0].lightCommands > before }
        return lamp
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(condition())
    }

    @Test(.timeLimit(.minutes(1))) func `quick changes become one message`() async throws {
        let lamp = try await add()
        let before = radio.lamps[0].lightCommands
        lamp.setPower(false)
        lamp.setBrightness(20)
        lamp.setPower(true)
        lamp.setBrightness(80)
        try await until { radio.lamps[0].lightCommands > before }
        try await Task.sleep(for: .milliseconds(600))
        #expect(radio.lamps[0].lightCommands == before + 1)
        #expect(radio.lamps[0].levels == lamp.model.levels(for: lamp.preset.mix(at: 80)))
    }

    @Test(.timeLimit(.minutes(1))) func `off keeps the brightness, and 0 percent means off`() async throws {
        let lamp = try await add()
        lamp.setBrightness(70)
        lamp.setBrightness(0)
        #expect(!lamp.isOn && lamp.brightness == 70)
        lamp.setBrightness(40)
        #expect(!lamp.isOn && lamp.brightness == 40)
        lamp.setPower(true)
        try await until { radio.lamps[0].isOn && radio.lamps[0].levels == lamp.model.levels(for: lamp.preset.mix(at: 40)) }
    }

    @Test(.timeLimit(.minutes(1))) func `a fade is neither cut short nor mistaken for another brightness`() async throws {
        let lamp = try await add()
        lamp.setBrightness(70)
        lamp.setPower(false)
        try await until { !radio.lamps[0].isOn }
        let before = radio.lamps[0].lightCommands
        var changes: [Lamp.Change] = []
        lamp.onChange = { changes.append($0) }
        lamp.setPower(true)
        try await Task.sleep(for: .seconds(3))
        #expect(radio.lamps[0].isOn && radio.lamps[0].lightCommands == before + 1)
        #expect(changes == [.power] && lamp.brightness == 70)

        // Once it is over, differences count again.
        radio.lamps[0].change(isOn: true, levels: lamp.model.levels(for: lamp.preset.mix(at: 30)))
        try await until { lamp.brightness == 30 }
    }

    @Test(.timeLimit(.minutes(1))) func `a lamp that someone else took over says so`() async throws {
        let lamp = try await add()
        lamp.setPreset("自然/自然")
        lamp.setBrightness(30)
        radio.lamps[0].changeOwner()
        try await until { lamp.link == .refused }
        #expect(!lamp.isReachable)
        radio.lamps[0].powerCycle()
        try await Task.sleep(for: .milliseconds(2500))
        let again = try await add()
        #expect(again.accessoryID == lamp.accessoryID && store.lamps.count == 1)

        // Adding resets the lamp, but its settings here come back.
        #expect(again.preset.name == "自然/自然" && again.brightness == 30)
        try await until { radio.lamps[0].levels == again.model.levels(for: again.preset.mix(at: 30)) }
    }

    @Test(.timeLimit(.minutes(1))) func `a new lamp keeps its factory colours, but not its schedule`() async throws {
        #expect(radio.lamps[0].followsSchedule)
        let lamp = try await add()
        #expect(lamp.preset.name == "AT5/正白" && lamp.brightness == 90 && lamp.isOn)
        #expect(radio.lamps[0].levels == lamp.model.levels(for: lamp.preset.mix(at: 90)))
        #expect(!radio.lamps[0].followsSchedule)
    }

    @Test(.timeLimit(.minutes(1))) func `a wrong password from another program does not lock us out`() async throws {
        let lamp = try await add()
        radio.lamps[0].tryWrongPassword()
        lamp.setBrightness(40)
        try await until { radio.lamps[0].levels == lamp.model.levels(for: lamp.preset.mix(at: 40)) }
        try await Task.sleep(for: .milliseconds(600))
        #expect(lamp.link == .connected && lamp.brightness == 40)
    }

    @Test(.timeLimit(.minutes(1))) func `changes at the lamp are adopted, not fought`() async throws {
        let lamp = try await add()
        var changes: [Lamp.Change] = []
        lamp.onChange = { changes.append($0) }
        radio.lamps[0].change(isOn: true, levels: lamp.model.levels(for: lamp.preset.mix(at: 60)))
        try await until { lamp.brightness == 60 }
        radio.lamps[0].change(isOn: false)
        try await until { !lamp.isOn }
        #expect(changes == [.brightness, .power])
        #expect(lamp.brightness == 60)
    }
}
