import Foundation

/// The commands behind the command line tool. Answers are JSON so that scripts and AI assistants
/// can act on them; `nextStep` always names the one thing that is still missing.
struct Commands {
    struct Failure: Error {
        var message: String
        var hint: String?

        init(_ message: String, hint: String? = nil) {
            self.message = message
            self.hint = hint
        }
    }

    let model: AppModel

    func run(_ arguments: [String], progress: (String) -> Void) async -> [String: Any] {
        do {
            var answer = try await execute(arguments, progress: progress)
            answer["ok"] = true
            return answer
        } catch let failure as Failure {
            return ["ok": false, "error": failure.message].merging(failure.hint.map { ["hint": $0] } ?? [:]) { $1 }
        } catch {
            return ["ok": false, "error": String(describing: error)]
        }
    }

    private func execute(_ arguments: [String], progress: (String) -> Void) async throws -> [String: Any] {
        var words = arguments, options: [String: String] = [:]
        while let index = words.firstIndex(where: { $0.hasPrefix("--") }) {
            let name = String(words.remove(at: index).dropFirst(2))
            let takesValue = ["name", "wait"].contains(name)
            guard !takesValue || index < words.count else { throw Failure("--\(name) needs a value") }
            options[name] = takesValue ? words.remove(at: index) : ""
        }
        func word(_ index: Int, _ what: String) throws -> String {
            guard index < words.count else { throw Failure("missing \(what)", hint: "run 'help' for the commands") }
            return words[index]
        }

        switch words.first {
        case "status":
            return status()

        case "scan":
            try requireBluetooth()
            let search = Task { await model.lamps.search() }
            defer { search.cancel() }
            try await Task.sleep(for: .seconds(words.count > 1 ? Double(words[1]) ?? 8 : 8))
            let nearby = model.lamps.nearby.sorted { $0.advertisement.signal > $1.advertisement.signal }
            return [
                "nearby": nearby.map(describe),
                "added": model.lamps.lamps.map(describe),
                "nextStep": nearby.contains { model.lamps.lamp($0.id) == nil }
                    ? "Run 'add <id>' for each lamp the user wants to add."
                    : Self.invisibleLampHint,
            ]

        case "add":
            let wait = Double(options["wait"] ?? "") ?? 180
            let lamp = try await add(try word(1, "lamp id"), name: options["name"], wait: wait, progress: progress)
            return ["lamp": describe(lamp), "nextStep": nextStep]

        case "remove":
            let lamp = try lamp(try word(1, "lamp"))
            await model.lamps.remove(lamp)
            return ["removed": lamp.id]

        case "set":
            let target = try word(1, "lamp"), value = try word(2, "on, off or 1-100")
            let lamps = target == "all" ? model.lamps.lamps : [try lamp(target)]
            for lamp in lamps where !lamp.isReachable { throw Failure("\(lamp.name) is not connected", hint: Self.invisibleLampHint) }
            for lamp in lamps {
                switch (value, Int(value)) {
                case ("on", _): lamp.setPower(true)
                case ("off", _): lamp.setPower(false)
                case (_, .some(let level)) where (0...100).contains(level):
                    lamp.setBrightness(level)
                    if level > 0 { lamp.setPower(true) }
                default: throw Failure("'\(value)' is not on, off or a number from 1 to 100")
                }
            }
            return ["lamps": lamps.map(describe)]

        case "preset":
            let lamp = try lamp(try word(1, "lamp"))
            let names = lamp.model.presets.map(\.name)
            if words.count > 2 {
                guard names.contains(words[2]) else { throw Failure("unknown preset", hint: names.joined(separator: ", ")) }
                lamp.setPreset(words[2])
            }
            return ["preset": lamp.preset.name, "available": names]

        case "rename":
            let lamp = try lamp(try word(1, "lamp"))
            lamp.rename(try word(2, "name"))
            return ["lamp": describe(lamp)]

        case "pair":
            model.windows.show(.pairing, for: model)
            return [
                "paired": model.homeKit.state.isPaired,
                "setupCode": model.homeKit.state.setupCode,
                "setupURI": model.homeKit.state.setupURI,
                "nextStep": model.homeKit.state.isPaired
                    ? "Already paired. Further phones get access through sharing in the Home app."
                    : "Ask the user to open Home on the iPhone, tap + > Add Accessory and scan the QR code on this Mac's screen.",
            ]

        case "unpair":
            guard options["yes"] != nil else {
                throw Failure("this disconnects all phones and hubs", hint: "add --yes if the user agrees; rooms and automations in Home are lost")
            }
            model.homeKit.resetPairings()
            return ["nextStep": nextStep]

        case "login":
            guard let isEnabled = ["on": true, "off": false][try word(1, "on or off")] else { throw Failure("expected on or off") }
            try model.setOpensAtLogin(isEnabled)
            return [
                "opensAtLogin": model.opensAtLogin && !model.isLoginItemBlocked,
                "nextStep": model.isLoginItemBlocked
                    ? "Ask the user to allow TankLight in System Settings > General > Login Items & Extensions." : nextStep,
            ]

        case "awake":
            guard let isEnabled = ["on": true, "off": false][try word(1, "on or off")] else { throw Failure("expected on or off") }
            model.keepsMacAwake = isEnabled
            return ["keepsMacAwake": isEnabled]

        case "quit":
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                model.quit()
            }
            return [:]

        case "simulate":
            return try simulate(try word(1, "event"), try lampNumber(try word(2, "lamp number")), count: words.count > 3 ? Int(words[3]) ?? 1 : 1)

        default:
            throw Failure("unknown command '\(words.first ?? "")'", hint: "run 'help' for the commands")
        }
    }

    // MARK: Adding

    private func add(_ id: String, name: String?, wait: Double, progress: (String) -> Void) async throws -> Lamp {
        try requireBluetooth()
        var last: AddingStep?
        do {
            return try await model.lamps.add(id.uppercased(), name: name, timeout: .seconds(wait)) { step in
                guard step != last else { return }
                last = step
                switch step {
                case .looking: progress("looking for the lamp. \(Self.invisibleLampHint)")
                case .powerCycle: progress("the lamp is in range. Ask the user to unplug it, wait ten seconds and plug it in again.")
                case .connecting: progress("adding the lamp")
                }
            }
        } catch LampError.notInRange {
            throw Failure("the lamp was not found", hint: Self.invisibleLampHint)
        } catch LampError.notReadyToAdd {
            throw Failure(
                "the lamp was not switched off and on in time",
                hint: "A lamp only accepts a new owner during the first ten minutes after power-on.")
        } catch LampError.unsupported {
            throw Failure("this lamp model is not supported", hint: "'scan' shows the reason")
        }
    }

    private static let invisibleLampHint =
        "A lamp is only visible while it has power and nothing else is connected to it: close the vendor's app on every phone."

    private func requireBluetooth() throws {
        if model.lamps.radioState != .ready { throw Failure("Bluetooth is not ready", hint: nextStep) }
    }

    // MARK: Descriptions

    private func status() -> [String: Any] {
        let network: String = switch model.homeKit.network {
        case .stopped, .starting: "starting"
        case .advertised: "visible"
        case .denied: "denied"
        case .failed(let reason): "failed, trying again: \(reason)"
        }
        return [
            "version": AppInfo.version,
            "bluetooth": model.lamps.radioState.rawValue,
            "lamps": model.lamps.lamps.map(describe),
            "homeKit": [
                "network": network,
                "paired": model.homeKit.state.isPaired,
                "pairedDevices": model.homeKit.state.controllers.count,
                "connectedDevices": model.homeKit.connectionCount,
            ],
            "opensAtLogin": model.opensAtLogin && !model.isLoginItemBlocked,
            "keepsMacAwake": model.keepsMacAwake,
            "nextStep": nextStep,
        ]
    }

    private var nextStep: String {
        switch model.lamps.radioState {
        case .starting: return "Ask the user to allow Bluetooth in the dialog on this Mac, then run 'status' again."
        case .denied: return "Ask the user to switch on TankLight in System Settings > Privacy & Security > Bluetooth."
        case .off: return "Ask the user to switch on Bluetooth on this Mac."
        case .unsupported: return "This Mac has no Bluetooth LE, so it cannot reach the lamps."
        case .ready: break
        }
        switch model.homeKit.network {
        case .advertised:
            break
        case .denied:
            return "Ask the user to switch on TankLight in System Settings > Privacy & Security > Local Network."
        case .stopped, .starting, .failed:
            return "Phones cannot find this Mac yet. If a dialog on this Mac asks about local networks, ask the user to allow it. Then run 'status' again."
        }
        if model.lamps.lamps.isEmpty { return "Run 'scan' to find lamps, then 'add <id>'." }
        if let refused = model.lamps.lamps.first(where: { $0.link == .refused }) {
            return "\(refused.name) was taken over by another app. Run 'add \(refused.id)' to take it back."
        }
        if !model.homeKit.state.isPaired { return "Run 'pair' and let the user scan the QR code with the Home app." }
        if let lost = model.lamps.lamps.first(where: { !$0.isReachable }) {
            return "\(lost.name) is not connected. \(Self.invisibleLampHint)"
        }
        return "Everything is set up. Optional: 'login on' opens the app at login, 'awake on' stops this Mac from sleeping (a sleeping Mac cannot control the lamps)."
    }

    private func describe(_ lamp: Lamp) -> [String: Any] {
        let connection: String = switch lamp.link {
        case .connected: "connected"
        case .searching: "searching"
        case .refused: "refused"
        }
        return [
            "id": lamp.id, "name": lamp.name, "model": lamp.model.name, "connection": connection,
            "on": lamp.isOn, "brightness": lamp.brightness, "preset": lamp.preset.name,
        ]
    }

    private func describe(_ nearby: NearbyLamp) -> [String: Any] {
        let support = switch nearby.support {
        case .supported: "supported"
        case .olderGeneration: "older generation, not supported"
        case .unknown: "unknown model"
        }
        return [
            "id": nearby.id, "model": nearby.advertisement.name, "signal": nearby.advertisement.signal, "support": support,
            "readyToAdd": nearby.advertisement.isReadyToAdd, "alreadyAdded": model.lamps.lamp(nearby.id) != nil,
        ]
    }

    private func lamp(_ text: String) throws -> Lamp {
        let matches = model.lamps.lamps.filter { $0.id == text.uppercased() || $0.name == text }
        guard matches.count == 1 else {
            throw Failure(matches.isEmpty ? "no lamp '\(text)'" : "several lamps are called '\(text)'", hint: "use an id from 'status'")
        }
        return matches[0]
    }

    // MARK: Simulated lamps

    private func lampNumber(_ text: String) throws -> SimulatedLamp {
        guard let radio = model.lamps.radio as? SimulatedRadio, let number = Int(text), radio.lamps.indices.contains(number - 1) else {
            throw Failure("only available with simulated lamps")
        }
        return radio.lamps[number - 1]
    }

    private func simulate(_ event: String, _ lamp: SimulatedLamp, count: Int) throws -> [String: Any] {
        switch event {
        case "power-cycle": lamp.powerCycle()
        case "disconnect": lamp.dropConnection()
        case "take-over": lamp.changeOwner()
        case "wrong-password": lamp.tryWrongPassword()
        case "off": lamp.change(isOn: false)
        case "on": lamp.change(isOn: true)
        case "lose": lamp.messagesToLose = count
        case "show": break
        default: throw Failure("power-cycle, disconnect, take-over, on, off, lose or show")
        }
        return ["on": lamp.isOn, "levels": lamp.levels.map(Int.init)]
    }
}
