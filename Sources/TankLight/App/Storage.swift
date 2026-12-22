import Foundation

nonisolated struct SavedState: Codable, Equatable {
    var homeKit: HAPState
    var lamps: [SavedLamp] = []
    var nextAccessoryID = 2         // 1 is the bridge itself
    var keepsMacAwake: Bool?
}

/// Reads and writes the app's only file. It holds the keys of the HomeKit bridge and the lamps'
/// passwords, so nobody but the user may read it.
nonisolated struct Storage {
    let directory: URL

    static let standard = Storage(directory: ProcessInfo.processInfo.environment["TANKLIGHT_HOME"].map {
        URL(filePath: $0, directoryHint: .isDirectory)
    } ?? .applicationSupportDirectory.appending(path: "TankLight", directoryHint: .isDirectory))

    private var file: URL { directory.appending(path: "state.json") }

    var controlSocket: URL { directory.appending(path: "control.sock") }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// False if another copy of the app uses the folder. The lock lasts until the process ends.
    func lock() -> Bool {
        let descriptor = open(directory.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) == 0
    }

    /// Nil on the first start. A file that cannot be read is kept under another name.
    func load() -> SavedState? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            return try JSONDecoder().decode(SavedState.self, from: data)
        } catch {
            Log.app.fault("cannot read the saved state: \(error, privacy: .public)")
            let backup = directory.appending(path: "state-unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: backup)
            return nil
        }
    }

    func save(_ state: SavedState) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            Log.app.fault("cannot save: \(error, privacy: .public)")
        }
    }
}
