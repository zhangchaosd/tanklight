import AppKit

/// Settings from the environment, for development and tests.
///
/// - `TANKLIGHT_HOME`: folder for the saved state
/// - `TANKLIGHT_SIMULATE`: made-up lamps instead of Bluetooth, see `SimulatedRadio`
/// - `TANKLIGHT_HEADLESS`: no menu bar icon and no windows
enum Launch {
    static let environment = ProcessInfo.processInfo.environment

    static var isHeadless: Bool { environment["TANKLIGHT_HEADLESS"] != nil }

    /// Ends the process if a copy of the app is running already or if the saved state is unusable.
    static func model() -> AppModel {
        let storage = Storage.standard
        do {
            try storage.prepare()
            guard storage.lock() else {
                Log.app.notice("another copy is running")
                exit(0)
            }
            let radio: any LampRadio = if let models = environment["TANKLIGHT_SIMULATE"] {
                SimulatedRadio(models: models, known: storage.load()?.lamps ?? [])
            } else {
                BluetoothRadio()
            }
            return try AppModel(storage: storage, radio: radio)
        } catch {
            Log.app.fault("cannot start: \(error, privacy: .public)")
            if !isHeadless { NSAlert(error: error).runModal() }
            exit(1)
        }
    }

    static func runHeadless() {
        let model = model()
        model.start()
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Launch.model()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        if model.lamps.lamps.isEmpty { model.windows.show(.addLamp, for: model) }
    }

    /// Someone opened the app again, maybe because the menu bar icon is hard to find.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { model.windows.show(model.lamps.lamps.isEmpty ? .addLamp : .settings, for: model) }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}
