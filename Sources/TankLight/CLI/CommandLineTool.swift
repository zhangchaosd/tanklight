import Foundation

/// The command line side: hands the arguments to the running app and prints its JSON answer.
/// The app does the work, because only the app has the permission to use Bluetooth.
nonisolated struct CommandLineTool {
    static let usage = """
        TankLight \(AppInfo.version) — aquarium lights in Apple Home

        usage: TankLight <command>        prints JSON; "nextStep" says what is still missing

          status                          everything at a glance
          scan [seconds]                  lamps in range, added or not
          add <id> [--name <name>] [--wait <seconds>]
                                          take over a lamp; waits until it is switched off and on
          remove <lamp>
          set <lamp|all> <on|off|1-100>
          preset <lamp> [<preset>]        list or choose the light colour
          rename <lamp> <name>
          pair                            setup code; shows the QR code on screen
          unpair --yes                    forget all phones and hubs
          login <on|off>                  open at login
          awake <on|off>                  keep this Mac from sleeping; a sleeping Mac cannot control lamps
          quit

        <lamp> is the id or the name. Without a command the app itself starts.
        """

    let arguments: [String]

    /// Nil when the app was started normally. Finder and login items pass no command.
    init?(arguments: [String]) {
        guard let first = arguments.first, !first.hasPrefix("-") || ["--help", "-h", "--version"].contains(first) else { return nil }
        self.arguments = arguments
    }

    func run() -> Int32 {
        switch arguments[0] {
        case "help", "--help", "-h":
            print(Self.usage)
            return 0
        case "version", "--version":
            print(AppInfo.version)
            return 0
        default:
            break
        }
        guard let app = connect() ?? launchAndConnect() else {
            return finish(["ok": false, "error": "The app is not running and could not be started."])
        }
        let request = try! JSONEncoder().encode(arguments)
        app.write(request + Data("\n".utf8))

        var buffer = Data()
        while case let data = app.availableData, !data.isEmpty {
            buffer += data
            while let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex..<end]
                buffer = Data(buffer[(end + 1)...])
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if let progress = message["progress"] as? String {
                    FileHandle.standardError.write(Data("… \(progress)\n".utf8))
                } else {
                    return finish(message)
                }
            }
        }
        return finish(["ok": false, "error": "The app closed the connection."])
    }

    private func finish(_ message: [String: Any]) -> Int32 {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try! JSONSerialization.data(withJSONObject: message, options: options)
        print(String(decoding: data, as: UTF8.self))
        return message["ok"] as? Bool == true ? 0 : 1
    }

    private func connect() -> FileHandle? {
        let path = Storage.standard.controlSocket.path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func launchAndConnect() -> FileHandle? {
        guard Bundle.main.bundleURL.pathExtension == "app", arguments[0] != "quit" else { return nil }
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", Bundle.main.bundleURL.path]
        guard (try? open.run()) != nil else { return nil }
        for _ in 0..<50 {
            usleep(200_000)
            if let app = connect() { return app }
        }
        return nil
    }
}
