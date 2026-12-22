import SwiftUI

/// The app's windows. It has no Dock icon, so a window must also bring the app to the front.
final class Windows: NSObject, NSWindowDelegate {
    enum Kind {
        case addLamp, pairing, settings
    }

    private var windows: [Kind: NSWindow] = [:]
    private var lampToAddAgain: Lamp?

    func show(_ kind: Kind, for model: AppModel) {
        guard !Launch.isHeadless else { return }
        if windows[kind] == nil {
            let window = NSWindow(contentViewController: content(of: kind, for: model))
            window.title = title(of: kind)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            windows[kind] = window
        }
        NSApplication.shared.activate()
        windows[kind]?.makeKeyAndOrderFront(nil)
        // Otherwise the first name in the settings would be selected, ready to be overwritten.
        windows[kind]?.makeFirstResponder(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
        // Views in a closed window live on, and so would the search for lamps.
        window.contentViewController = nil
    }

    /// Goes straight to adding `again`, a lamp that someone else has taken over.
    func showAddLamp(for model: AppModel, again lamp: Lamp) {
        close(.addLamp)
        lampToAddAgain = lamp
        show(.addLamp, for: model)
        lampToAddAgain = nil
    }

    func close(_ kind: Kind) {
        windows[kind]?.close()
    }

    private func title(of kind: Kind) -> String {
        switch kind {
        case .addLamp: String(localized: "添加灯具")
        case .pairing: String(localized: "加入「家庭」")
        case .settings: String(localized: "设置")
        }
    }

    private func content(of kind: Kind, for model: AppModel) -> NSViewController {
        switch kind {
        case .addLamp: NSHostingController(rootView: AddLampView(model: model, chosen: lampToAddAgain.map(ChosenLamp.init)))
        case .pairing: NSHostingController(rootView: PairingView(homeKit: model.homeKit) { [weak self] in self?.close(.pairing) })
        case .settings: NSHostingController(rootView: SettingsView(model: model))
        }
    }
}
