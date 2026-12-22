import CryptoKit
import Foundation

nonisolated enum HAPCrypto {
    static func key(from secret: some ContiguousBytes, salt: String, info: String) -> SymmetricKey {
        HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), salt: Data(salt.utf8), info: Data(info.utf8), outputByteCount: 32)
    }

    static func seal(_ message: [UInt8], key: SymmetricKey, nonce: String) throws -> [UInt8] {
        try seal(message, key: key, nonce: Array(nonce.utf8), authenticating: [])
    }

    static func open(_ box: [UInt8], key: SymmetricKey, nonce: String) throws -> [UInt8] {
        try open(box, key: key, nonce: Array(nonce.utf8), authenticating: [])
    }

    fileprivate static func seal(
        _ message: [UInt8], key: SymmetricKey, nonce: [UInt8], authenticating header: [UInt8]
    ) throws -> [UInt8] {
        let box = try ChaChaPoly.seal(message, using: key, nonce: .init(data: [0, 0, 0, 0] + nonce), authenticating: header)
        return Array(box.ciphertext) + Array(box.tag)
    }

    fileprivate static func open(
        _ box: [UInt8], key: SymmetricKey, nonce: [UInt8], authenticating header: [UInt8]
    ) throws -> [UInt8] {
        let sealed = try ChaChaPoly.SealedBox(
            nonce: .init(data: [0, 0, 0, 0] + nonce), ciphertext: box.dropLast(16), tag: box.suffix(16))
        return Array(try ChaChaPoly.open(sealed, using: key, authenticating: header))
    }
}

nonisolated extension SymmetricKey {
    var bytes: [UInt8] { withUnsafeBytes(Array.init) }
}

/// The encrypted transport used after pair-verify: frames of up to 1024 bytes, each with a
/// two-byte length in front and its own authentication tag.
nonisolated struct SecureChannel {
    private let readKey, writeKey: SymmetricKey
    private var readCount: UInt64 = 0
    private var writeCount: UInt64 = 0
    private var pending: [UInt8] = []

    init(sharedSecret: some ContiguousBytes) {
        writeKey = HAPCrypto.key(from: sharedSecret, salt: "Control-Salt", info: "Control-Read-Encryption-Key")
        readKey = HAPCrypto.key(from: sharedSecret, salt: "Control-Salt", info: "Control-Write-Encryption-Key")
    }

    init(readKey: SymmetricKey, writeKey: SymmetricKey) {
        self.readKey = readKey
        self.writeKey = writeKey
    }

    mutating func seal(_ message: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        var rest = message[...]
        while !rest.isEmpty {
            let chunk = Array(rest.prefix(1024))
            rest = rest.dropFirst(chunk.count)
            let length = Self.littleEndian(UInt16(chunk.count))
            output += length
            output += try HAPCrypto.seal(chunk, key: writeKey, nonce: Self.littleEndian(writeCount), authenticating: length)
            writeCount += 1
        }
        return output
    }

    /// Adds received bytes and returns what can be decrypted so far.
    mutating func open(_ bytes: [UInt8]) throws -> [UInt8] {
        pending += bytes
        var output: [UInt8] = []
        var offset = 0
        while pending.count - offset >= 2 {
            let header = Array(pending[offset..<offset + 2])
            let end = offset + 2 + (Int(header[0]) | Int(header[1]) << 8) + 16
            guard pending.count >= end else { break }
            output += try HAPCrypto.open(
                Array(pending[offset + 2..<end]), key: readKey, nonce: Self.littleEndian(readCount), authenticating: header)
            readCount += 1
            offset = end
        }
        pending.removeFirst(offset)
        return output
    }

    private static func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian, Array.init)
    }
}
