import Foundation

/// An open connection to one lamp that speaks in frames instead of bytes.
final class LampConnection {
    /// Called for every state the lamp reports, asked for or not.
    var onReport: (LampReport) -> Void = { _ in }

    /// True while an answer is still expected; only one request can run at a time.
    var isBusy: Bool { waiting != nil }

    private var wire: (any LampWire)?
    private var isClosed = false
    private var waiting: (reply: Frame.Command, continuation: CheckedContinuation<Frame, any Error>)?
    private var closing: [CheckedContinuation<Void, Never>] = []

    static func open(_ peripheral: UUID, patiently: Bool = false, over radio: any LampRadio) async throws -> LampConnection {
        let connection = LampConnection()
        connection.wire = try await radio.connect(
            to: peripheral, patiently: patiently, received: { connection.receive($0) }, closed: { connection.finish() })
        return connection
    }

    /// Opens a connection for `body` only and returns after it has really ended.
    static func use<T>(_ peripheral: UUID, over radio: any LampRadio, _ body: (LampConnection) async throws -> T) async throws -> T {
        let connection = try await open(peripheral, over: radio)
        let result: Result<T, any Error>
        do {
            result = .success(try await body(connection))
        } catch {
            result = .failure(error)
        }
        connection.close()
        await connection.closed()
        return try result.get()
    }

    func send(_ frame: Frame) {
        wire?.send(frame.bytes)
    }

    /// Sends a frame and waits for the next message of the kind that answers it.
    func request(_ frame: Frame, reply: Frame.Command, timeout: Duration = .seconds(4)) async throws -> Frame {
        guard !isClosed else { throw LampError.disconnected }
        precondition(!isBusy, "one request at a time")
        let timer = Task {
            try await Task.sleep(for: timeout)
            resume(throwing: .noReply)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            waiting = (reply, continuation)
            send(frame)
        }
    }

    func close() {
        wire?.close()
    }

    /// Suspends until the connection has ended.
    func closed() async {
        guard !isClosed else { return }
        await withCheckedContinuation { closing.append($0) }
    }

    private func receive(_ bytes: [UInt8]) {
        guard let frame = Frame(bytes: bytes) else { return }
        if let report = LampReport(frame) { onReport(report) }
        if let waiting, waiting.reply == frame.command {
            self.waiting = nil
            waiting.continuation.resume(returning: frame)
        }
    }

    private func finish() {
        isClosed = true
        wire = nil
        resume(throwing: .disconnected)
        closing.forEach { $0.resume() }
        closing = []
    }

    private func resume(throwing error: LampError) {
        waiting?.continuation.resume(throwing: error)
        waiting = nil
    }
}

extension LampConnection {
    /// Every connection starts with this. Until then a lamp answers questions but obeys nothing.
    func unlock(with token: UInt32) async throws {
        let reply = try await request(.verifyToken(token), reply: .tokenReply)
        Log.lamp.info("password check answered with \(Array(reply.body.prefix(2)), privacy: .public)")
        guard reply.body.starts(with: [1, 0]) else { throw LampError.tokenRejected }
        send(.syncTime(.now))
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Makes this app the owner of a lamp that was switched on less than ten minutes ago, whether
    /// or not it had an owner before. Follows the steps of the vendor app, without its server. The
    /// first one resets the lamp's colours and schedule, but not its Wi-Fi settings.
    func claim(with token: UInt32) async throws {
        send(.initialize)
        try await Task.sleep(for: .milliseconds(500))
        send(.syncTime(.now))
        try await Task.sleep(for: .milliseconds(150))
        let reply = try await request(.setToken(token), reply: .tokenReply)
        Log.lamp.info("new password answered with \(Array(reply.body.prefix(2)), privacy: .public)")
        guard reply.body.starts(with: [0, 0]) else { throw LampError.notReadyToAdd }
        try await unlock(with: token)
    }

    func state() async throws -> LampReport {
        let frame = try await request(.queryState, reply: .state)
        guard let report = LampReport(frame) else { throw LampError.noReply }
        return report
    }
}
