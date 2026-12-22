import Foundation

nonisolated enum HAPValue: Equatable {
    case bool(Bool), int(Int), string(String)

    var json: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .string(let value): value
        }
    }
}

nonisolated enum HAPStatus: Int {
    case success = 0
    case insufficientPrivileges = -70401
    case unreachable = -70402
    case readOnly = -70404
    case writeOnly = -70405
    case notificationsUnsupported = -70406
    case notFound = -70409
    case invalidValue = -70410
}

struct HAPCharacteristic {
    /// The raw value is the short form of Apple's characteristic UUID.
    enum Kind: String {
        case brightness = "8"
        case identify = "14"
        case manufacturer = "20"
        case model = "21"
        case name = "23"
        case on = "25"
        case serialNumber = "30"
        case version = "37"
        case firmwareRevision = "52"

        /// Changes while the app runs, so controllers may subscribe to it.
        var isLive: Bool { self == .on || self == .brightness }

        func value(from json: Any?) -> HAPValue? {
            switch self {
            case .on, .identify: (json as? Bool).map(HAPValue.bool)
            case .brightness: (json as? Int).flatMap { (0...100).contains($0) ? .int($0) : nil }
            default: nil
            }
        }
    }

    let iid: Int
    let kind: Kind
    var read: (() -> HAPValue)?
    var write: ((HAPValue) -> Void)?

    static func constant(_ iid: Int, _ kind: Kind, _ value: String) -> HAPCharacteristic {
        HAPCharacteristic(iid: iid, kind: kind, read: { .string(value) })
    }

    var permissions: [String] {
        (read == nil ? [] : ["pr"]) + (write == nil ? [] : ["pw"]) + (kind.isLive ? ["ev"] : [])
    }

    var metadata: [String: Any] {
        switch kind {
        case .on, .identify: ["format": "bool"]
        case .brightness: ["format": "int", "unit": "percentage", "minValue": 0, "maxValue": 100, "minStep": 1]
        default: ["format": "string"]
        }
    }

    func json(includingValue: Bool) -> [String: Any] {
        var object = metadata
        object["iid"] = iid
        object["type"] = kind.rawValue
        object["perms"] = permissions
        if includingValue, let read { object["value"] = read().json }
        return object
    }
}

struct HAPService {
    /// The raw value is the short form of Apple's service UUID.
    enum Kind: String {
        case accessoryInformation = "3E"
        case lightbulb = "43"
        case protocolInformation = "A2"
    }

    let iid: Int
    let kind: Kind
    let characteristics: [HAPCharacteristic]
}

struct HAPAccessory {
    let aid: Int
    let services: [HAPService]
    var isReachable: () -> Bool = { true }

    func characteristic(_ iid: Int) -> HAPCharacteristic? {
        services.lazy.flatMap(\.characteristics).first { $0.iid == iid }
    }

    func json(includingValue: (HAPCharacteristic) -> Bool) -> [String: Any] {
        ["aid": aid, "services": services.map { service in
            ["iid": service.iid, "type": service.kind.rawValue,
             "characteristics": service.characteristics.map { $0.json(includingValue: includingValue($0)) }]
        }]
    }

    /// Instance IDs must never be reused for something else: phones store them.
    static func information(name: String, model: String, serialNumber: String, identify: @escaping () -> Void) -> HAPService {
        HAPService(iid: 1, kind: .accessoryInformation, characteristics: [
            HAPCharacteristic(iid: 2, kind: .identify, write: { _ in identify() }),
            .constant(3, .manufacturer, "TankLight"),
            .constant(4, .model, model),
            .constant(5, .name, name),
            .constant(6, .serialNumber, serialNumber),
            .constant(7, .firmwareRevision, AppInfo.version),
        ])
    }

    static func bridge(name: String, serialNumber: String) -> HAPAccessory {
        HAPAccessory(aid: 1, services: [
            information(name: name, model: "TankLight Bridge", serialNumber: serialNumber, identify: {}),
            HAPService(iid: 8, kind: .protocolInformation, characteristics: [.constant(9, .version, "1.1.0")]),
        ])
    }
}

nonisolated struct CharacteristicID: Hashable {
    var aid: Int
    var iid: Int
}
