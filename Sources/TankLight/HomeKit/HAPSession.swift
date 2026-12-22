import CryptoKit
import Foundation

/// One controller connection. Bytes from the socket go into `receive`, replies come out of `send`.
final class HAPSession {
    private enum Setup {
        case idle
        case started(SRPServer)
        case proven(sessionKey: [UInt8])
    }

    private struct Verification {
        let sharedSecret: SharedSecret
        let key: SymmetricKey
        let controllerKey, bridgeKey: [UInt8]
    }

    private(set) var controllerID: String?

    private let server: HAPServer
    private let transmit: ([UInt8]) -> Void
    private let disconnect: () -> Void

    private var parser = HTTPParser()
    private var channel: SecureChannel?
    private var setup = Setup.idle
    private var verification: Verification?
    private var subscriptions: Set<CharacteristicID> = []
    private var changed: Set<CharacteristicID> = []
    private var preparedWrite: (pid: Int, deadline: ContinuousClock.Instant)?

    init(server: HAPServer, transmit: @escaping ([UInt8]) -> Void, disconnect: @escaping () -> Void) {
        self.server = server
        self.transmit = transmit
        self.disconnect = disconnect
    }

    func close() {
        disconnect()
    }

    func receive(_ bytes: [UInt8]) {
        do {
            parser.append(try channel?.open(bytes) ?? bytes)
            while let request = try parser.next() {
                handle(request)
            }
        } catch {
            Log.homeKit.error("closing connection: \(error, privacy: .public)")
            close()
        }
    }

    private func send(_ message: HTTPMessage) {
        do {
            transmit(try channel?.seal(message.bytes) ?? message.bytes)
        } catch {
            close()
        }
    }

    private func handle(_ request: HTTPRequest) {
        switch (request.method, request.path) {
        case ("POST", "/pair-setup"):
            pairSetup(request)
        case ("POST", "/pair-verify"):
            pairVerify(request)
        case ("POST", "/identify"):
            send(server.state.isPaired ? .json(400, ["status": HAPStatus.insufficientPrivileges.rawValue]) : .noContent)
        case _ where controllerID == nil:
            send(.json(470, ["status": HAPStatus.insufficientPrivileges.rawValue]))
        case ("POST", "/pairings"):
            managePairings(request)
        case ("GET", "/accessories"):
            send(.json(200, ["accessories": server.accessories.map { $0.json(includingValue: { _ in true }) }]))
        case ("GET", "/characteristics"):
            send(read(request))
        case ("PUT", "/characteristics"):
            send(write(request))
        case ("PUT", "/prepare"):
            send(prepare(request))
        default:
            send(.json(404, ["status": HAPStatus.notFound.rawValue]))
        }
    }

    // MARK: Pair setup (the first contact, proves knowledge of the setup code)

    private func pairSetup(_ request: HTTPRequest) {
        let input = TLV(decoding: request.body)
        let state = input?.byte(.state) ?? 0

        func fail(_ failure: TLV.Failure) {
            setup = .idle
            send(.pairing(TLV().adding(.state, [state + 1]).adding(.error, [failure.rawValue])))
        }

        guard !server.state.isPaired else { return fail(.unavailable) }
        guard server.failedSetups < 100 else { return fail(.maxTries) }

        switch (state, setup) {
        case (1, _):
            let srp = SRPServer(setupCode: server.state.setupCode)
            setup = .started(srp)
            send(.pairing(TLV().adding(.state, [2]).adding(.salt, srp.salt).adding(.publicKey, srp.publicKey)))

        case (3, .started(let srp)):
            guard let key = input?[.publicKey], let proof = input?[.proof],
                  let result = srp.verify(clientKey: key, proof: proof)
            else {
                server.failedSetups += 1
                Log.homeKit.notice("pairing failed: wrong setup code")
                return fail(.authentication)
            }
            setup = .proven(sessionKey: result.sessionKey)
            send(.pairing(TLV().adding(.state, [4]).adding(.proof, result.proof)))

        case (5, .proven(let sessionKey)):
            guard let reply = try? exchangeKeys(input, sessionKey: sessionKey) else { return fail(.authentication) }
            setup = .idle
            send(.pairing(TLV().adding(.state, [6]).adding(.encryptedData, reply)))

        default:
            fail(.unknown)
        }
    }

    /// Stores the phone's long-term key and returns ours, both signed.
    private func exchangeKeys(_ input: TLV?, sessionKey: [UInt8]) throws -> [UInt8] {
        let key = HAPCrypto.key(from: sessionKey, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
        let plaintext = try HAPCrypto.open(input?[.encryptedData] ?? [], key: key, nonce: "PS-Msg05")
        guard let message = TLV(decoding: plaintext), let id = message.string(.identifier),
              let publicKey = message[.publicKey], let signature = message[.signature]
        else { throw HAPError.malformedMessage }

        let controllerProof = HAPCrypto.key(
            from: sessionKey, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info")
        let signed = controllerProof.bytes + Array(id.utf8) + publicKey
        guard try Curve25519.Signing.PublicKey(rawRepresentation: publicKey).isValidSignature(signature, for: signed)
        else { throw HAPError.badSignature }

        let bridgeProof = HAPCrypto.key(
            from: sessionKey, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info")
        let ourKey = Array(server.signingKey.publicKey.rawRepresentation)
        let ourID = Array(server.state.deviceID.utf8)
        let reply = TLV()
            .adding(.identifier, ourID)
            .adding(.publicKey, ourKey)
            .adding(.signature, try server.signingKey.signature(for: bridgeProof.bytes + ourID + ourKey))
        let sealed = try HAPCrypto.seal(reply.bytes, key: key, nonce: "PS-Msg06")
        server.add(.init(id: id, publicKey: Data(publicKey), isAdmin: true))
        return sealed
    }

    // MARK: Pair verify (start of every later connection, sets up encryption)

    private func pairVerify(_ request: HTTPRequest) {
        let input = TLV(decoding: request.body)
        let state = input?.byte(.state) ?? 0

        func fail(_ failure: TLV.Failure) {
            verification = nil
            send(.pairing(TLV().adding(.state, [state + 1]).adding(.error, [failure.rawValue])))
        }

        switch (state, verification) {
        case (1, _):
            guard let reply = try? startVerification(input) else { return fail(.authentication) }
            send(.pairing(reply))

        case (3, .some(let verification)):
            guard let id = try? finishVerification(input, verification) else { return fail(.authentication) }
            send(.pairing(TLV().adding(.state, [4])))        // the last message in the clear
            channel = SecureChannel(sharedSecret: verification.sharedSecret)
            controllerID = id
            self.verification = nil

        default:
            fail(.unknown)
        }
    }

    private func startVerification(_ input: TLV?) throws -> TLV {
        guard let controllerKey = input?[.publicKey] else { throw HAPError.malformedMessage }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let bridgeKey = Array(ephemeral.publicKey.rawRepresentation)
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: controllerKey))
        let key = HAPCrypto.key(from: secret, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
        verification = Verification(sharedSecret: secret, key: key, controllerKey: controllerKey, bridgeKey: bridgeKey)

        let ourID = Array(server.state.deviceID.utf8)
        let proof = TLV()
            .adding(.identifier, ourID)
            .adding(.signature, try server.signingKey.signature(for: bridgeKey + ourID + controllerKey))
        return TLV()
            .adding(.state, [2])
            .adding(.publicKey, bridgeKey)
            .adding(.encryptedData, try HAPCrypto.seal(proof.bytes, key: key, nonce: "PV-Msg02"))
    }

    private func finishVerification(_ input: TLV?, _ verification: Verification) throws -> String {
        let plaintext = try HAPCrypto.open(input?[.encryptedData] ?? [], key: verification.key, nonce: "PV-Msg03")
        guard let message = TLV(decoding: plaintext), let id = message.string(.identifier), let signature = message[.signature]
        else { throw HAPError.malformedMessage }
        guard let controller = server.state.controllers.first(where: { $0.id == id }) else { throw HAPError.unknownController }
        let signed = verification.controllerKey + Array(id.utf8) + verification.bridgeKey
        guard try Curve25519.Signing.PublicKey(rawRepresentation: controller.publicKey).isValidSignature(signature, for: signed)
        else { throw HAPError.badSignature }
        return id
    }

    // MARK: Pairings (sharing the home with other people and hubs)

    private func managePairings(_ request: HTTPRequest) {
        let done = TLV().adding(.state, [2])
        func fail(_ failure: TLV.Failure) {
            send(.pairing(done.adding(.error, [failure.rawValue])))
        }

        guard server.state.controllers.contains(where: { $0.id == controllerID && $0.isAdmin }) else { return fail(.authentication) }
        guard let input = TLV(decoding: request.body) else { return fail(.unknown) }

        switch input.byte(.method) {
        case 3:     // add
            guard let id = input.string(.identifier), let key = input[.publicKey], let permissions = input.byte(.permissions)
            else { return fail(.unknown) }
            let known = server.state.controllers.first { $0.id == id }
            guard known == nil || known?.publicKey == Data(key) else { return fail(.unknown) }
            server.add(.init(id: id, publicKey: Data(key), isAdmin: permissions == 1))
            send(.pairing(done))

        case 4:     // remove
            guard let id = input.string(.identifier) else { return fail(.unknown) }
            send(.pairing(done))
            server.removeController(id)

        case 5:     // list
            var list = done
            for (index, controller) in server.state.controllers.enumerated() {
                if index > 0 { list = list.adding(.separator, []) }
                list = list
                    .adding(.identifier, controller.id.utf8)
                    .adding(.publicKey, controller.publicKey)
                    .adding(.permissions, [controller.isAdmin ? 1 : 0])
            }
            send(.pairing(list))

        default:
            fail(.unknown)
        }
    }

    // MARK: Characteristics

    private func read(_ request: HTTPRequest) -> HTTPMessage {
        let ids = (request.query["id"] ?? "").split(separator: ",").map { pair in
            pair.split(separator: ".").compactMap { Int($0) }
        }
        guard !ids.isEmpty, ids.allSatisfy({ $0.count == 2 }) else {
            return .json(400, ["status": HAPStatus.invalidValue.rawValue])
        }
        func wants(_ option: String) -> Bool { ["1", "true"].contains(request.query[option]) }

        var hasFailure = false
        var results = ids.map { pair -> [String: Any] in
            let id = CharacteristicID(aid: pair[0], iid: pair[1])
            var result: [String: Any] = ["aid": id.aid, "iid": id.iid]
            let accessory = server.accessory(id.aid)
            guard let characteristic = accessory?.characteristic(id.iid) else {
                hasFailure = true
                result["status"] = HAPStatus.notFound.rawValue
                return result
            }
            if wants("meta") { result.merge(characteristic.metadata) { $1 } }
            if wants("perms") { result["perms"] = characteristic.permissions }
            if wants("type") { result["type"] = characteristic.kind.rawValue }
            if wants("ev") { result["ev"] = subscriptions.contains(id) }
            if characteristic.kind.isLive, accessory?.isReachable() == false {
                hasFailure = true
                result["status"] = HAPStatus.unreachable.rawValue
            } else if let read = characteristic.read {
                result["value"] = read().json
            } else {
                hasFailure = true
                result["status"] = HAPStatus.writeOnly.rawValue
            }
            return result
        }
        if hasFailure {
            for i in results.indices where results[i]["status"] == nil { results[i]["status"] = HAPStatus.success.rawValue }
        }
        return .json(hasFailure ? 207 : 200, ["characteristics": results])
    }

    private func write(_ request: HTTPRequest) -> HTTPMessage {
        guard let object = json(request), let entries = object["characteristics"] as? [[String: Any]] else {
            return .json(400, ["status": HAPStatus.invalidValue.rawValue])
        }
        var isExpired = false
        if let pid = object["pid"] as? Int {
            isExpired = preparedWrite.map { $0.pid != pid || $0.deadline < .now } ?? true
            preparedWrite = nil
        }

        var hasFailure = false
        let results = entries.map { entry -> [String: Any] in
            let id = CharacteristicID(aid: entry["aid"] as? Int ?? 0, iid: entry["iid"] as? Int ?? 0)
            let status = isExpired ? .invalidValue : apply(entry, to: id)
            if status != .success { hasFailure = true }
            return ["aid": id.aid, "iid": id.iid, "status": status.rawValue]
        }
        return hasFailure ? .json(207, ["characteristics": results]) : .noContent
    }

    private func apply(_ entry: [String: Any], to id: CharacteristicID) -> HAPStatus {
        guard let accessory = server.accessory(id.aid), let characteristic = accessory.characteristic(id.iid) else { return .notFound }
        if let wantsEvents = entry["ev"] as? Bool {
            guard characteristic.kind.isLive else { return .notificationsUnsupported }
            if wantsEvents { subscriptions.insert(id) } else { subscriptions.remove(id) }
        }
        guard let json = entry["value"] else { return .success }
        guard let write = characteristic.write else { return .readOnly }
        guard let value = characteristic.kind.value(from: json) else { return .invalidValue }
        guard accessory.isReachable() else { return .unreachable }
        server.performWrite(from: self) { write(value) }
        return .success
    }

    private func prepare(_ request: HTTPRequest) -> HTTPMessage {
        guard let object = json(request), let pid = object["pid"] as? Int, let ttl = object["ttl"] as? Int else {
            return .json(400, ["status": HAPStatus.invalidValue.rawValue])
        }
        preparedWrite = (pid, .now + .milliseconds(ttl))
        return .json(200, ["status": HAPStatus.success.rawValue])
    }

    private func json(_ request: HTTPRequest) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(request.body)) as? [String: Any]
    }

    // MARK: Events

    /// Tells the controller about a new value, if it asked for that. Changes that follow each other
    /// closely, such as a slider being dragged, are sent as one event with the latest values.
    func valueChanged(_ id: CharacteristicID) {
        guard subscriptions.contains(id) else { return }
        if changed.isEmpty {
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                sendEvents()
            }
        }
        changed.insert(id)
    }

    private func sendEvents() {
        let values = changed.compactMap { id -> [String: Any]? in
            guard let read = server.accessory(id.aid)?.characteristic(id.iid)?.read else { return nil }
            return ["aid": id.aid, "iid": id.iid, "value": read().json]
        }
        changed = []
        if !values.isEmpty { send(.event(["characteristics": values])) }
    }
}

nonisolated enum HAPError: Error {
    case malformedMessage, badSignature, unknownController
}
