import Foundation

/// One Bluetooth message to or from a lamp:
///
///     5A | total length | device type | command | 0 | 0 | body … | checksum
///
/// The checksum is the low byte of the sum of everything before it. Lamps accept this form and may
/// answer in a newer one with a longer header that starts with 6A.
nonisolated struct Frame: Equatable {
    enum Command: UInt8 {
        case syncTime = 4
        case initialize = 5
        case token = 6
        case tokenReply = 7
        case mainLight = 16
        case state = 20
        case queryState = 21
    }

    var command: Command
    var body: [UInt8]

    private static let lamp: UInt8 = 1

    var bytes: [UInt8] {
        var bytes = [0x5A, UInt8(body.count + 7), Self.lamp, command.rawValue, 0, 0] + body
        bytes.append(Self.checksum(bytes))
        return bytes
    }

    init(_ command: Command, _ body: [UInt8] = []) {
        self.command = command
        self.body = body
    }

    /// Nil for damaged messages and for commands this app does not use.
    init?(bytes: [UInt8]) {
        guard bytes.count >= 7, bytes[1] >= 7, bytes.count >= Int(bytes[1]) else { return nil }
        let message = bytes.prefix(Int(bytes[1]))
        guard Self.checksum(message.dropLast()) == message.last else { return nil }
        let header: Int, code: UInt8
        switch message[0] {
        case 0x5A:
            header = 6
            code = message[3]
        case 0x6A:
            header = 3 + Int(message[3])
            guard message[3] >= 4, message.count > header else { return nil }
            code = message[6]
        default:
            return nil
        }
        guard let command = Command(rawValue: code) else { return nil }
        self.init(command, Array(message.dropFirst(header).dropLast()))
    }

    private static func checksum(_ bytes: some Sequence<UInt8>) -> UInt8 {
        bytes.reduce(0, &+)
    }
}

nonisolated extension Frame {
    /// The vendor app sends this before it adds a lamp.
    static let initialize = Frame(.initialize)
    static let queryState = Frame(.queryState, [0])

    /// Makes `token` the lamp's password. Lamps only accept that shortly after power-on.
    static func setToken(_ token: UInt32) -> Frame { self.token(0, token) }

    /// Unlocks the connection.
    static func verifyToken(_ token: UInt32) -> Frame { self.token(1, token) }

    private static func token(_ kind: UInt8, _ token: UInt32) -> Frame {
        Frame(.token, [kind] + withUnsafeBytes(of: token.bigEndian, Array.init) + [106])
    }

    static func syncTime(_ date: Date, in zone: TimeZone = .current) -> Frame {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var offset = Int((Double(zone.secondsFromGMT(for: date)) / 3600).rounded())
        if offset > 12 { offset -= 24 }
        let fields = [now.year! - 2000, now.month!, now.day!, now.hour!, now.minute!, now.second!]
        return Frame(.syncTime, [0, 0, UInt8(abs(offset)) + (offset < 0 ? 128 : 0)] + fields.map { UInt8($0) })
    }

    /// Switches the main light by hand, which pauses a schedule stored in the lamp.
    /// `levels` are PWM values in the model's channel order. The lamp fades by itself when it goes
    /// from off to on or back.
    static func mainLight(isOn: Bool, levels: [UInt8]) -> Frame {
        let fade: [UInt8] = isOn ? [0xE8, 0x03] : [0, 0]        // 1000, little-endian
        let customMix: UInt8 = 12
        return Frame(.mainLight, [isOn ? 1 : 0, 1, 0, 0] + (isOn ? levels : [0, 0, 0, 0, 0]) + fade + [customMix, 0, 0, 0, 0])
    }
}

/// What a lamp answers to `queryState` and sends on its own after every change, no matter who made it.
nonisolated struct LampReport: Equatable, CustomStringConvertible {
    var isOn: Bool
    var followsSchedule: Bool       // the one stored in the lamp, until someone sets the light by hand
    var levels: [UInt8]

    var description: String { "\(isOn ? "on" : "off") \(levels)\(followsSchedule ? ", on schedule" : "")" }

    init?(_ frame: Frame) {
        guard frame.command == .state, frame.body.count >= 11 else { return nil }
        isOn = frame.body[3] == 1
        followsSchedule = frame.body[4] == 0
        levels = Array(frame.body[6..<11])
    }
}

/// What a lamp broadcasts while nothing is connected to it.
nonisolated struct LampAdvertisement: Equatable {
    var peripheral: UUID        // this Mac's own name for the lamp
    var name: String
    var address: String         // the lamp's hardware address, the same on every computer
    var signal: Int             // dBm
    /// True for ten minutes after power-on, the only time a lamp accepts a new owner.
    var isReadyToAdd: Bool

    /// `data` is the manufacturer data: 2 bytes id, 6 bytes time, flags, 1 byte, 6 bytes address.
    /// Some older lamps leave out the address.
    init?(peripheral: UUID, name: String, data: [UInt8], signal: Int) {
        guard data.count == 10 || data.count == 16 else { return nil }
        let flags = data[8]
        self.peripheral = peripheral
        self.name = name
        self.signal = signal
        address = data.count == 16
            ? data[10...].map { String(format: "%02X", $0) }.joined(separator: ":")
            : peripheral.uuidString
        isReadyToAdd = flags >= 0x80 ? flags & 1 == 0 : flags == 0
    }
}
