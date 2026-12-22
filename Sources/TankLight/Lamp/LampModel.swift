import Foundation

/// PWM values from 0 to 255 for the colour channels, plus the fan that belongs to that much light.
nonisolated struct Mix: Equatable {
    var red, white, green, blue, fan: UInt8

    static let off = Mix(red: 0, white: 0, green: 0, blue: 0, fan: 0)
}

/// Control parameters of one lamp model. They come from the vendor's own tables, including how fast
/// the fan must run at every brightness, so a lamp never gets a value the vendor would not send.
nonisolated struct LampModel {
    struct Preset {
        struct Step {
            var position: Double        // 1 is the brightest step
            var mix: Mix
        }

        var name: String
        var steps: [Step]
    }

    enum Support {
        case supported(LampModel)
        case olderGeneration(String)
        case unknown
    }

    var name: String
    var channelOrder: [KeyPath<Mix, UInt8> & Sendable]
    var presets: [Preset]

    /// The balanced full-spectrum mix where a model has one.
    var defaultPreset: Preset {
        presets.first { $0.name == "自然/自然" } ?? presets.first { $0.name.hasSuffix("/正白") } ?? presets[0]
    }

    func preset(named name: String?) -> Preset {
        presets.first { $0.name == name } ?? defaultPreset
    }

    /// The values in the order this model expects them in a message.
    func levels(for mix: Mix) -> [UInt8] {
        channelOrder.map { mix[keyPath: $0] }
    }
}

nonisolated extension LampModel.Preset {
    /// The mix for a brightness from 1 to 100. Colours are interpolated between the vendor's steps;
    /// the fan always runs at the speed of the brighter one.
    func mix(at brightness: Int) -> Mix {
        let position = Double(min(max(brightness, 1), 100)) / 100
        guard let upper = steps.first(where: { $0.position >= position - 1e-9 }) else { return steps[steps.count - 1].mix }
        let lower = steps.last { $0.position < position - 1e-9 } ?? .init(position: 0, mix: .off)
        let fraction = (position - lower.position) / (upper.position - lower.position)

        func blend(_ channel: KeyPath<Mix, UInt8>) -> UInt8 {
            let from = Double(lower.mix[keyPath: channel]), to = Double(upper.mix[keyPath: channel])
            let value = UInt8((from + (to - from) * fraction).rounded())
            return to > 0 ? max(value, 1) : value
        }
        return Mix(red: blend(\.red), white: blend(\.white), green: blend(\.green), blue: blend(\.blue), fan: upper.mix.fan)
    }

    /// The brightness that belongs to the levels a lamp reports. `current` wins when it fits, because
    /// neighbouring values can round to the same mix.
    func brightness(of levels: [UInt8], in model: LampModel, current: Int) -> Int {
        let candidates = [current] + Array(1...100)
        if let exact = candidates.first(where: { model.levels(for: mix(at: $0)) == levels }) { return exact }

        // Some other app chose these colours, so take the brightness with as much light.
        func light(_ levels: [UInt8]) -> Int {
            zip(model.channelOrder, levels).reduce(0) { $1.0 == \.fan ? $0 : $0 + Int($1.1) }
        }
        let wanted = light(levels)
        let distances = candidates.map { abs(light(model.levels(for: mix(at: $0))) - wanted) }
        return candidates[distances.firstIndex(of: distances.min()!)!]
    }
}

nonisolated extension LampModel {
    private struct Table: Decodable {
        struct Model: Decodable {
            struct Preset: Decodable {
                var name: String
                var table: Int

                init(from decoder: any Decoder) throws {
                    var pair = try decoder.unkeyedContainer()
                    name = try pair.decode(String.self)
                    table = try pair.decode(Int.self)
                }
            }

            var name: String
            var order: String
            var presets: [Preset]
        }

        var tables: [[Int]]
        var models: [Model]
        var older: [String]
    }

    private static let table = try! JSONDecoder().decode(Table.self, from: Data(modelDataJSON.utf8))

    static let all: [LampModel] = table.models.map { model in
        LampModel(
            name: model.name,
            channelOrder: model.order.map { letter in
                switch letter {
                case "R": \.red
                case "W": \.white
                case "G": \.green
                case "B": \.blue
                default: \.fan
                }
            },
            presets: model.presets.map { Preset(name: $0.name, rows: table.tables[$0.table]) })
    }

    /// Finds the model a lamp's Bluetooth name stands for. The longest match wins, because some
    /// names are the beginning of others.
    static func support(forLampNamed name: String) -> Support {
        func longest(_ names: [String]) -> String? {
            names.filter(name.contains).max { $0.count < $1.count }
        }
        let model = longest(all.map(\.name)), older = longest(table.older)
        if let model, model.count >= older?.count ?? 0 { return .supported(all.first { $0.name == model }!) }
        return older.map(Support.olderGeneration) ?? .unknown
    }
}

nonisolated private extension LampModel.Preset {
    /// `rows` holds [step, R, W, G, B, fan] for every step, from dark to bright.
    init(name: String, rows: [Int]) {
        let columns = 6, last = Double(rows[rows.count - columns])
        self.name = name
        steps = stride(from: 0, to: rows.count, by: columns).map { i in
            Step(position: Double(rows[i]) / last, mix: Mix(
                red: UInt8(rows[i + 1]), white: UInt8(rows[i + 2]), green: UInt8(rows[i + 3]),
                blue: UInt8(rows[i + 4]), fan: UInt8(rows[i + 5])))
        }
    }
}
