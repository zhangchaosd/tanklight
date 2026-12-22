import Foundation
import Network

/// Listens on a socket file that only the user can open and runs the commands that arrive there.
final class ControlServer {
    /// Runs a command. The closure reports progress; the result is the final answer.
    typealias Handler = ([String], @escaping (String) -> Void) async -> [String: Any]

    private let listener: NWListener
    private let handler: Handler

    init(socket: URL, handler: @escaping Handler) throws {
        try? FileManager.default.removeItem(at: socket)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: socket.path)
        listener = try NWListener(using: parameters)
        self.handler = handler
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.serve(connection) }
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { Log.app.error("control socket failed: \(error, privacy: .public)") }
        }
        listener.start(queue: .main)
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                let buffer = buffer + (data ?? Data())
                if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    self?.answer(buffer[..<end], on: connection)
                } else if isComplete || error != nil || buffer.count > 65536 {
                    connection.cancel()
                } else {
                    self?.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func answer(_ request: Data, on connection: NWConnection) {
        guard let arguments = try? JSONDecoder().decode([String].self, from: request) else { return connection.cancel() }
        let task = Task {
            let result = await handler(arguments) { progress in
                connection.send(content: Self.line(["progress": progress]), completion: .idempotent)
            }
            connection.send(content: Self.line(result), completion: .contentProcessed { _ in connection.cancel() })
        }
        // A command that waits for something ends when the caller gives up.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in task.cancel() }
    }

    private static func line(_ message: [String: Any]) -> Data {
        // Only called with strings, numbers, booleans, arrays and dictionaries.
        try! JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) + Data("\n".utf8)
    }
}
