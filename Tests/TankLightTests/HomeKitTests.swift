import CryptoKit
import Foundation
import Testing
@testable import TankLight

struct TLVTests {
    @Test func `long values travel in fragments and come back whole`() throws {
        let key = [UInt8](repeating: 7, count: 600)
        let bytes = TLV().adding(.state, [3]).adding(.publicKey, key).adding(.salt, [1, 2]).bytes
        #expect(bytes.count == 3 + 600 + 3 * 2 + 4)
        let decoded = try #require(TLV(decoding: bytes))
        #expect(decoded.byte(.state) == 3)
        #expect(decoded[.publicKey] == key)
        #expect(decoded[.salt] == [1, 2])
        #expect(decoded[.proof] == nil)
    }

    @Test(arguments: [[6], [6, 2, 1], [6, 1, 1, 3]] as [[UInt8]])
    func `rejects cut off messages`(bytes: [UInt8]) {
        #expect(TLV(decoding: bytes) == nil)
    }
}

/// The expected values come from an independent implementation (Python's big integers).
struct SRPTests {
    let server = SRPServer(setupCode: "482-15-936", salt: Array(0..<16), secret: [UInt8](repeating: 7, count: 32))
    let proof = bytes(hex: """
        72cde2734481991e83414255b672b176b8773e3da66586e37c00d78ba9dcecc5cb34a9d4d31ac1fceeeede978b9b43b2d2d8f476b772e1cf723af4111310fd59
        """)

    /// 5 to the power of the client's secret, 32 bytes of 9.
    var clientKey: [UInt8] {
        let group = Modulus(Self.prime)
        return group.bytes(group.power(group.element([5])!, [UInt8](repeating: 9, count: 32)))
    }

    static let prime: [UInt8] = bytes(hex: """
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B
        302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6
        49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D
        670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718
        3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7D
        B3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C
        BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
        """)

    @Test func `matches an independent implementation`() throws {
        #expect(hex(SHA256.hash(data: clientKey)) == "c071a7ecb55f66d7e3e1d665e7b986931d12e2f8cd34c10cf8bf2dc79958c5de")
        #expect(hex(SHA256.hash(data: server.publicKey)) == "6068f71a858227f9213455c9ed649bf4ee8b5acc6e58630a06850b6f227ff828")
        let result = try #require(server.verify(clientKey: clientKey, proof: proof))
        #expect(hex(result.proof) == "735a828ccad7e71776cd36cae7a963610aaacea871cd8f850d21fda3231e886a87b2ad9e9a731e99d08bc421a3699b7bd79cd92ebf839e28fd364e01c3efaa60")
        #expect(hex(result.sessionKey) == "474a786b131d0dfb880f35ef4abcf37c215e8ec303a9d9847348c24961b8ae89337e7c7e2d80d490b71772f9fe339a306214243d94bc718f859fb6ae00a9810c")
    }

    @Test func `refuses wrong codes and trick keys`() {
        let other = SRPServer(setupCode: "482-15-937", salt: Array(0..<16), secret: [UInt8](repeating: 7, count: 32))
        #expect(other.verify(clientKey: clientKey, proof: proof) == nil)
        #expect(server.verify(clientKey: clientKey, proof: Array(proof.dropLast())) == nil)
        // 0 and multiples of the prime would make the session key known to everyone.
        #expect(server.verify(clientKey: [UInt8](repeating: 0, count: 384), proof: proof) == nil)
        #expect(server.verify(clientKey: Self.prime, proof: proof) == nil)
        #expect(server.verify(clientKey: [], proof: proof) == nil)
        #expect(server.verify(clientKey: [UInt8](repeating: 1, count: 1000), proof: proof) == nil)
    }
}

struct SecureChannelTests {
    let a = SymmetricKey(size: .bits256), b = SymmetricKey(size: .bits256)

    @Test func `carries long messages in pieces of any size`() throws {
        var lamp = SecureChannel(readKey: a, writeKey: b), phone = SecureChannel(readKey: b, writeKey: a)
        let message = [UInt8].random(count: 3000)
        let sealed = try phone.seal(message)
        #expect(sealed.count == 3000 + 3 * 18)
        var opened: [UInt8] = []
        for byte in sealed { opened += try lamp.open([byte]) }
        #expect(opened == message)
        #expect(try phone.open(lamp.seal([1, 2, 3])) == [1, 2, 3])
    }

    @Test func `notices changed and repeated messages`() throws {
        var lamp = SecureChannel(readKey: a, writeKey: b), phone = SecureChannel(readKey: b, writeKey: a)
        let sealed = try phone.seal([1, 2, 3])
        var changed = sealed
        changed[3] ^= 1
        var victim = lamp
        #expect(throws: (any Error).self) { try victim.open(changed) }
        #expect(try lamp.open(sealed) == [1, 2, 3])
        #expect(throws: (any Error).self) { try lamp.open(sealed) }
    }
}

struct HTTPParserTests {
    static let put = "PUT /characteristics HTTP/1.1\r\nHost: x\r\ncontent-LENGTH: 4\r\n\r\nbody"
    static let get = "GET /characteristics?id=2.11,2.12&ev=1 HTTP/1.1\r\nHost: x\r\n\r\n"

    @Test func `finds requests wherever the network cut them`() throws {
        var parser = HTTPParser()
        var requests: [HTTPRequest] = []
        for byte in (Self.put + Self.get).utf8 {
            parser.append([byte])
            while let request = try parser.next() { requests.append(request) }
        }
        #expect(requests == [
            HTTPRequest(method: "PUT", path: "/characteristics", body: Array("body".utf8)),
            HTTPRequest(method: "GET", path: "/characteristics", query: ["id": "2.11,2.12", "ev": "1"]),
        ])
    }

    @Test(arguments: [
        "nonsense\r\n\r\n", "GET / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "GET / HTTP/1.1\r\nContent-Length: x\r\n\r\n",
        "GET / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n", String(repeating: "x", count: 70_000),
    ])
    func `rejects what cannot be a request`(text: String) {
        var parser = HTTPParser()
        parser.append(Array(text.utf8))
        #expect(throws: HTTPParser.Failure.self) { try parser.next() }
    }
}

struct HAPStateTests {
    @Test func `the QR text matches the reference implementation`() {
        var state = HAPState.random()
        state.setupCode = "482-15-936"
        state.setupID = "T3ST"
        #expect(state.setupURI == "X-HM://00249MZR4T3ST")
    }

    @Test func `new identities are valid and differ`() {
        let states = (0..<200).map { _ in HAPState.random() }
        #expect(Set(states.map(\.deviceID)).count == 200)
        for state in states {
            #expect(state.setupCode.wholeMatch(of: /\d{3}-\d{2}-\d{3}/) != nil)
            #expect(state.setupURI.count == 20)
            #expect(!state.isPaired)
        }
    }
}

func bytes(hex: String) -> [UInt8] {
    let digits = hex.compactMap(\.hexDigitValue)
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
}

func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}
