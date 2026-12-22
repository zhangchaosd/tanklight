import Foundation

nonisolated struct HTTPRequest: Equatable {
    var method: String
    var path: String
    var query: [String: String] = [:]
    var body: [UInt8] = []
}

/// Just enough HTTP/1.1 for HomeKit controllers: requests with an optional Content-Length body.
nonisolated struct HTTPParser {
    enum Failure: Error { case malformed, tooLarge }

    private static let sizeLimit = 64 * 1024
    private var buffer: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) {
        buffer += bytes
    }

    /// The next complete request, or nil when more bytes are needed.
    mutating func next() throws -> HTTPRequest? {
        guard let headEnd = buffer.firstRange(of: Array("\r\n\r\n".utf8)) else {
            if buffer.count > Self.sizeLimit { throw Failure.tooLarge }
            return nil
        }
        guard let head = String(bytes: buffer[..<headEnd.lowerBound], encoding: .utf8) else { throw Failure.malformed }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, let target = URLComponents(string: String(requestLine[1])) else { throw Failure.malformed }

        var length = 0
        for line in lines {
            let field = line.split(separator: ":", maxSplits: 1)
            guard field.count == 2, field[0].lowercased() == "content-length" else { continue }
            guard let value = Int(field[1].trimmingCharacters(in: .whitespaces)), value >= 0 else { throw Failure.malformed }
            length = value
        }
        guard length <= Self.sizeLimit else { throw Failure.tooLarge }
        let bodyEnd = headEnd.upperBound + length
        guard buffer.count >= bodyEnd else { return nil }

        let request = HTTPRequest(
            method: String(requestLine[0]),
            path: target.path,
            query: Dictionary((target.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 }),
            body: Array(buffer[headEnd.upperBound..<bodyEnd]))
        buffer.removeFirst(bodyEnd)
        return request
    }
}

nonisolated struct HTTPMessage {
    var statusLine: String
    var contentType: String?
    var body: [UInt8] = []

    static let noContent = HTTPMessage(statusLine: "HTTP/1.1 204 No Content")

    static func pairing(_ tlv: TLV) -> HTTPMessage {
        HTTPMessage(statusLine: "HTTP/1.1 200 OK", contentType: "application/pairing+tlv8", body: tlv.bytes)
    }

    static func json(_ status: Int, _ object: [String: Any]) -> HTTPMessage {
        let reason = switch status {
        case 200: "OK"
        case 207: "Multi-Status"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 470: "Connection Authorization Required"
        default: "Unknown"
        }
        return HTTPMessage(statusLine: "HTTP/1.1 \(status) \(reason)", contentType: "application/hap+json", body: encode(object))
    }

    /// An unsolicited notification about changed characteristics.
    static func event(_ object: [String: Any]) -> HTTPMessage {
        HTTPMessage(statusLine: "EVENT/1.0 200 OK", contentType: "application/hap+json", body: encode(object))
    }

    var bytes: [UInt8] {
        var head = statusLine + "\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n" }
        return Array((head + "\r\n").utf8) + body
    }

    private static func encode(_ object: [String: Any]) -> [UInt8] {
        // Only called with strings, numbers, booleans, arrays and dictionaries.
        Array(try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]))
    }
}
