import CryptoKit

/// Fixed-width Montgomery arithmetic modulo an odd number, on little-endian 64-bit limbs.
nonisolated struct Modulus {
    let value: [UInt64]
    private let count: Int
    private let inverse: UInt64            // -value⁻¹ mod 2⁶⁴
    private var one: [UInt64] = []         // R mod value
    private var square: [UInt64] = []      // R² mod value

    init(_ bytes: [UInt8]) {
        count = (bytes.count + 7) / 8
        value = Self.limbs(bytes, count: count)
        var x: UInt64 = 1
        for _ in 0..<6 { x = x &* (2 &- value[0] &* x) }
        inverse = 0 &- x

        var power = [UInt64](repeating: 0, count: count)
        power[0] = 1
        for _ in 0..<(64 * count) { power = add(power, power) }
        one = power
        for _ in 0..<(64 * count) { power = add(power, power) }
        square = power
    }

    private static func limbs(_ bytes: [UInt8], count: Int) -> [UInt64] {
        var limbs = [UInt64](repeating: 0, count: count)
        for (i, byte) in bytes.reversed().enumerated() {
            limbs[i / 8] |= UInt64(byte) << UInt64(8 * (i % 8))
        }
        return limbs
    }

    /// Big-endian bytes to limbs, or nil unless 0 < number < modulus.
    func element(_ bytes: [UInt8]) -> [UInt64]? {
        guard bytes.count <= count * 8 else { return nil }
        let number = Self.limbs(bytes, count: count)
        guard number.contains(where: { $0 != 0 }), !isAtLeastModulus(number) else { return nil }
        return number
    }

    func bytes(_ number: [UInt64]) -> [UInt8] {
        number.reversed().flatMap { limb in
            stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: limb >> UInt64($0)) }
        }
    }

    func add(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var sum = a
        var carry: UInt64 = 0
        for i in 0..<count {
            let (s1, o1) = a[i].addingReportingOverflow(b[i])
            let (s2, o2) = s1.addingReportingOverflow(carry)
            sum[i] = s2
            carry = (o1 || o2) ? 1 : 0
        }
        if carry == 1 || isAtLeastModulus(sum) { subtractModulus(&sum) }
        return sum
    }

    func multiply(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        montgomery(montgomery(a, square), b)
    }

    /// Always multiplies, then keeps or drops the product, so timing does not follow the exponent.
    func power(_ base: [UInt64], _ exponent: [UInt8]) -> [UInt64] {
        let factor = montgomery(base, square)
        var result = one
        for byte in exponent {
            for shift in (0..<8).reversed() {
                result = montgomery(result, result)
                let product = montgomery(result, factor)
                let mask = 0 &- UInt64((byte >> UInt8(shift)) & 1)
                for i in 0..<count { result[i] = (product[i] & mask) | (result[i] & ~mask) }
            }
        }
        var unit = [UInt64](repeating: 0, count: count)
        unit[0] = 1
        return montgomery(result, unit)
    }

    private func isAtLeastModulus(_ a: [UInt64]) -> Bool {
        for i in (0..<count).reversed() where a[i] != value[i] { return a[i] > value[i] }
        return true
    }

    private func subtractModulus(_ a: inout [UInt64]) {
        var borrow: UInt64 = 0
        for i in 0..<count {
            let (d1, o1) = a[i].subtractingReportingOverflow(value[i])
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            a[i] = d2
            borrow = (o1 || o2) ? 1 : 0
        }
    }

    /// a · b · R⁻¹ mod value
    private func montgomery(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var t = [UInt64](repeating: 0, count: count + 2)
        for i in 0..<count {
            var carry: UInt64 = 0
            for j in 0..<count { t[j] = Self.multiplyAdd(a[j], b[i], t[j], &carry) }
            let (top, overflow) = t[count].addingReportingOverflow(carry)
            t[count] = top
            t[count + 1] = overflow ? 1 : 0

            let m = t[0] &* inverse
            carry = 0
            _ = Self.multiplyAdd(m, value[0], t[0], &carry)
            for j in 1..<count { t[j - 1] = Self.multiplyAdd(m, value[j], t[j], &carry) }
            let (last, lastOverflow) = t[count].addingReportingOverflow(carry)
            t[count - 1] = last
            t[count] = t[count + 1] &+ (lastOverflow ? 1 : 0)
        }
        var result = Array(t[0..<count])
        if t[count] != 0 || isAtLeastModulus(result) { subtractModulus(&result) }
        return result
    }

    /// Low half of x · y + z + carry; the high half becomes the new carry.
    @inline(__always)
    private static func multiplyAdd(_ x: UInt64, _ y: UInt64, _ z: UInt64, _ carry: inout UInt64) -> UInt64 {
        let (high, low) = x.multipliedFullWidth(by: y)
        let (s1, o1) = low.addingReportingOverflow(z)
        let (s2, o2) = s1.addingReportingOverflow(carry)
        carry = high &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
        return s2
    }
}

/// Server side of SRP-6a as HAP uses it: 3072-bit group, SHA-512, fixed user name "Pair-Setup".
/// It lets a phone prove that it knows the setup code without either side sending the code.
nonisolated struct SRPServer {
    let salt: [UInt8]
    let publicKey: [UInt8]
    private let verifier: [UInt64]
    private let secret: [UInt8]

    private static let generator: [UInt8] = [5]
    private static let group = Modulus(bytes(hex: """
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74
        020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437
        4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05
        98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB
        9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B
        E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718
        3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33
        A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7
        ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864
        D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2
        08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
        """))

    init(setupCode: String, salt: [UInt8] = .random(count: 16), secret: [UInt8] = .random(count: 32)) {
        let n = Self.group
        let g = n.element(Self.generator)!     // 0 < 5 < N
        let x = Self.hash(salt, Self.hash(Array("Pair-Setup:\(setupCode)".utf8)))
        let k = Self.hash(n.bytes(n.value), n.bytes(g))
        verifier = n.power(g, x)
        publicKey = n.bytes(n.add(n.multiply(n.element(k)!, verifier), n.power(g, secret)))
        self.salt = salt
        self.secret = secret
    }

    /// Checks the client's proof. Returns our own proof and the shared session key, or nil if the
    /// client used a wrong setup code.
    func verify(clientKey: [UInt8], proof: [UInt8]) -> (proof: [UInt8], sessionKey: [UInt8])? {
        let n = Self.group
        guard let a = n.element(clientKey) else { return nil }
        let u = Self.hash(n.bytes(a), publicKey)
        let shared = n.power(n.multiply(a, n.power(verifier, u)), secret)
        let sessionKey = Self.hash(n.bytes(shared))
        let groupHash = zip(Self.hash(n.bytes(n.value)), Self.hash(Self.generator)).map { $0 ^ $1 }
        let expected = Self.hash(groupHash, Self.hash(Array("Pair-Setup".utf8)), salt, clientKey, publicKey, sessionKey)
        guard expected.count == proof.count, zip(expected, proof).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return nil }
        return (Self.hash(clientKey, proof, sessionKey), sessionKey)
    }

    private static func hash(_ parts: [UInt8]...) -> [UInt8] {
        var hash = SHA512()
        for part in parts { hash.update(data: part) }
        return Array(hash.finalize())
    }

    private static func bytes(hex: String) -> [UInt8] {
        let digits = hex.compactMap(\.hexDigitValue)
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) }
    }
}

nonisolated extension [UInt8] {
    /// Cryptographically secure on Apple platforms.
    static func random(count: Int) -> [UInt8] {
        (0..<count).map { _ in .random(in: .min ... .max) }
    }
}
