import SwiftUI

struct TankLightApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: delegate.model)
        } label: {
            MenuBarIcon(lamps: delegate.model.lamps)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarIcon: View {
    let lamps: LampStore

    var body: some View {
        Label("水族灯", systemImage: needsAttention ? "exclamationmark.triangle" : isAnyOn ? "fish.fill" : "fish")
    }

    private var isAnyOn: Bool { lamps.lamps.contains(where: \.isOn) }

    private var needsAttention: Bool {
        [.off, .denied, .unsupported].contains(lamps.radioState) || lamps.lamps.contains { $0.link == .refused }
    }
}
