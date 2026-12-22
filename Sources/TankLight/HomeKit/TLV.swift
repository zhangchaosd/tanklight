/// HAP's type-length-value encoding. Values longer than 255 bytes travel as several fragments.
nonisolated struct TLV {
    enum Tag: UInt8 {
        case method = 0, identifier, salt, publicKey, proof, encryptedData, state, error
        case retryDelay, certificate, signature, permissions
        case separator = 0xFF
    }

    enum Failure: UInt8 {
        case unknown = 1, authentication, backoff, maxPeers, maxTries, unavailable, busy
    }

    private var items: [(tag: UInt8, value: [UInt8])] = []

    init() {}

    init?(decoding bytes: [UInt8]) {
        var rest = bytes[...]
        var isContinued = false
        while let tag = rest.popFirst() {
            guard let length = rest.popFirst(), rest.count >= Int(length) else { return nil }
            let value = rest.prefix(Int(length))
            rest = rest.dropFirst(Int(length))
            if isContinued, items.last?.tag == tag {
                items[items.count - 1].value += value
            } else {
                items.append((tag, Array(value)))
            }
            isContinued = length == 255
        }
    }

    subscript(tag: Tag) -> [UInt8]? {
        items.first { $0.tag == tag.rawValue }?.value
    }

    /// The value of a one-byte item such as the state or the method.
    func byte(_ tag: Tag) -> UInt8? {
        guard let value = self[tag], value.count == 1 else { return nil }
        return value[0]
    }

    func string(_ tag: Tag) -> String? {
        self[tag].flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func adding(_ tag: Tag, _ value: some Sequence<UInt8>) -> TLV {
        var copy = self
        copy.items.append((tag.rawValue, Array(value)))
        return copy
    }

    var bytes: [UInt8] {
        var output: [UInt8] = []
        for (tag, value) in items {
            var rest = value[...]
            repeat {
                let fragment = rest.prefix(255)
                output += [tag, UInt8(fragment.count)]
                output += fragment
                rest = rest.dropFirst(fragment.count)
            } while !rest.isEmpty
        }
        return output
    }
}
