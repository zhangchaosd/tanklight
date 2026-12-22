import CryptoKit
import Foundation

/// What must survive a restart for paired phones to keep recognising this bridge.
nonisolated struct HAPState: Codable, Equatable {
    struct Controller: Codable, Equatable {
        var id: String
        var publicKey: Data
        var isAdmin: Bool
    }

    static let category = 2          // bridge

    var deviceID: String             // "AA:BB:CC:DD:EE:FF"
    var signingKey: Data             // Ed25519 private key
    var setupCode: String            // "123-45-678"
    var setupID: String              // four characters that tie the QR code to this bridge
    var controllers: [Controller] = []
    var configNumber = 1             // grows whenever the accessory database changes shape
    var fingerprint: String?         // of the database that `configNumber` stands for
    var port: UInt16?

    var isPaired: Bool { !controllers.isEmpty }

    /// A fresh, unpaired identity.
    static func random() -> HAPState {
        HAPState(
            deviceID: [UInt8].random(count: 6).map { String(format: "%02X", $0) }.joined(separator: ":"),
            signingKey: Curve25519.Signing.PrivateKey().rawRepresentation,
            setupCode: randomSetupCode(),
            setupID: String((0..<4).map { _ in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".randomElement()! }))
    }

    private static func randomSetupCode() -> String {
        while true {
            let digits = (0..<8).map { _ in String(Int.random(in: 0...9)) }
            // HomeKit refuses codes such as 111-11-111 and 123-45-678.
            if Set(digits).count == 1 || ["12345678", "87654321"].contains(digits.joined()) { continue }
            return [digits[0..<3], digits[3..<5], digits[5..<8]].map { $0.joined() }.joined(separator: "-")
        }
    }

    /// The text behind the pairing QR code.
    var setupURI: String {
        let code = UInt64(setupCode.filter(\.isNumber)) ?? 0
        let reachableOverIP: UInt64 = 1 << 28
        let digits = String(UInt64(Self.category) << 31 | reachableOverIP | code, radix: 36, uppercase: true)
        return "X-HM://" + String(repeating: "0", count: 9 - digits.count) + digits + setupID
    }

    /// Lets a phone match the scanned QR code with this bridge on the network.
    var setupHash: String {
        Data(SHA512.hash(data: Data((setupID + deviceID).utf8)).prefix(4)).base64EncodedString()
    }
}
