import AppKit
import SwiftUI
import Testing
@testable import TankLight

private nonisolated let folder = ProcessInfo.processInfo.environment["TANKLIGHT_SNAPSHOTS"]

/// Draws every screen into an image file, without showing anything:
///
///     TANKLIGHT_SNAPSHOTS=/tmp/screens swift test --filter Snapshots
@Suite(.enabled(if: folder != nil))
struct Snapshots {
    private static func lamp(_ number: UInt8, _ model: String, _ name: String, isOn: Bool = true, brightness: Int = 60) -> SavedLamp {
        SavedLamp(
            address: "02:00:00:00:00:0\(number)", peripheral: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, number)),
            model: model, name: name, token: 1, accessoryID: Int(number) + 1, preset: "自然/自然", isOn: isOn, brightness: brightness)
    }

    private static let lamps = [
        lamp(1, "NL-5S-530-S41", "客厅水草缸"),
        lamp(2, "NL-6S-6140-P32", "书房大缸", isOn: false, brightness: 100),
    ]

    private func model(lamps: [SavedLamp] = [], isPaired: Bool = false, radio: String = "", known: [SavedLamp]? = nil) async throws -> AppModel {
        let storage = Storage(directory: .temporaryDirectory.appending(path: UUID().uuidString))
        try storage.prepare()
        var homeKit = HAPState.random()
        homeKit.setupCode = "482-15-936"
        if isPaired { homeKit.controllers = [.init(id: "x", publicKey: Data(), isAdmin: true)] }
        storage.save(SavedState(homeKit: homeKit, lamps: lamps, nextAccessoryID: 9))
        let model = try AppModel(storage: storage, radio: SimulatedRadio(models: radio, known: known ?? lamps))
        model.lamps.start()
        try await Task.sleep(for: .seconds(1.5))
        try FileManager.default.removeItem(at: storage.directory)
        return model
    }

    private func draw(_ name: String, _ view: some View, wait: Duration = .milliseconds(300)) async throws {
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let active = view.environment(\.controlActiveState, .key)
            let host = NSHostingView(rootView: active.background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: .init(x: -5000, y: -5000, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.setContentSize(host.fittingSize)
            try await Task.sleep(for: wait)
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let file = URL(filePath: folder!).appending(path: name + suffix + ".png")
            // Otherwise the file would contain the colour profile, and with it the name, of the display.
            let neutral = try #require(image.converting(to: .sRGB, renderingIntent: .default))
            try neutral.representation(using: .png, properties: [:])!.write(to: file)
            window.contentView = nil
        }
    }

    private let radio = "NL-5S-530-S41,NL-6S-6140-P32"

    @Test func menu() async throws {
        try await draw("menu", MenuView(model: model(lamps: Self.lamps, isPaired: true, radio: radio)))
        try await draw("menu-empty", MenuView(model: model()))
        var stranger = Self.lamps
        stranger[0].token = 2
        try await draw("menu-trouble", MenuView(model: model(lamps: Self.lamps, radio: "NL-5S-530-S41", known: stranger)))
    }

    @Test func adding() async throws {
        let model = try await model(radio: "NL-5S-530-S41,NL-6S-6140-P32*,N530S-AT5-Z03")
        try await draw("add-list", AddLampView(model: model), wait: .seconds(2))
        let search = Task { await model.lamps.search() }
        try await Task.sleep(for: .seconds(1))
        let lamp = try #require(model.lamps.nearby.first { $0.advertisement.name == "NL-5S-530-S41" })
        try await draw("add-power-cycle", AddLampView(model: model, chosen: ChosenLamp(lamp)), wait: .seconds(1))
        let added = try await model.lamps.add(model.lamps.nearby[0].id)
        try await draw("add-done", AddLampView(model: model, added: added))
        search.cancel()
    }

    /// Reads the picture back the way a phone does.
    @Test func `the QR code can be scanned`() async throws {
        let homeKit = try await model().homeKit
        try await draw("scan", PairingView(homeKit: homeKit) {})
        for name in ["scan", "scan-dark"] {
            let file = URL(filePath: folder!).appending(path: name + ".png")
            let image = try #require(CIImage(contentsOf: file))
            let codes = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image) as? [CIQRCodeFeature]
            #expect(codes?.map(\.messageString) == [homeKit.state.setupURI])
        }
    }

    @Test func pairing() async throws {
        try await draw("pairing", PairingView(homeKit: model().homeKit) {})
        try await draw("paired", PairingView(homeKit: model(isPaired: true).homeKit) {})
    }

    @Test func settings() async throws {
        try await draw("settings", SettingsView(model: model(lamps: Self.lamps, isPaired: true, radio: radio)))
    }
}
