import SwiftUI

/// The panel below the menu bar icon.
struct MenuView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BluetoothNotice(state: model.lamps.radioState)
            LampList(model: model)
            Divider()
            HomeStatus(model: model)
            Divider()
            MenuFooter(model: model)
        }
        .padding(14)
        .frame(width: 300)
    }
}

/// Only visible when Bluetooth does not work.
private struct BluetoothNotice: View {
    let state: RadioState

    var body: some View {
        switch state {
        case .ready, .starting:
            EmptyView()
        case .off:
            Notice(text: "蓝牙已关闭，无法连接灯具", settings: .bluetooth)
        case .denied:
            Notice(text: "没有蓝牙权限，无法连接灯具", settings: .bluetoothPrivacy)
        case .unsupported:
            Notice(text: "这台 Mac 不支持低功耗蓝牙", settings: nil)
        }
    }
}

/// Something the user has to fix, with a way to get there.
struct Notice: View {
    enum SettingsPane: String {
        case bluetooth = "com.apple.BluetoothSettings"
        case bluetoothPrivacy = "com.apple.preference.security?Privacy_Bluetooth"
        case localNetwork = "com.apple.preference.security?Privacy_LocalNetwork"

        var url: URL { URL(string: "x-apple.systempreferences:\(rawValue)")! }
    }

    let text: LocalizedStringKey
    let settings: SettingsPane?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if let settings {
                Link("打开系统设置", destination: settings.url)
            }
        }
        .font(.callout)
    }
}

/// Only visible when phones cannot find this Mac.
struct NetworkNotice: View {
    let network: HAPServer.NetworkState

    var body: some View {
        switch network {
        case .stopped, .starting, .advertised:
            EmptyView()
        case .denied:
            Notice(text: "没有本地网络权限，「家庭」App 找不到灯具", settings: .localNetwork)
        case .failed:
            Notice(text: "「家庭」App 暂时找不到灯具，正在重试。如果有窗口询问本地网络，请点“允许”", settings: nil)
        }
    }
}

private struct LampList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(model.lamps.lamps) { lamp in
                LampRow(lamp: lamp) { model.windows.showAddLamp(for: model, again: lamp) }
            }
            if model.lamps.lamps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("还没有灯具")
                        .foregroundStyle(.secondary)
                    Button("添加灯具…") { model.windows.show(.addLamp, for: model) }
                }
            }
        }
    }
}

private struct LampRow: View {
    @Bindable var lamp: Lamp
    let addAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(lamp.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Toggle("开关", isOn: $lamp.power)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(lamp.link != .connected)
            }
            switch lamp.link {
            case .connected:
                BrightnessSlider(level: $lamp.level, isOn: lamp.isOn)
                PresetPicker(selection: $lamp.presetName, names: lamp.model.presets.map(\.name))
            case .searching:
                Text("未连接。请确认灯已通电，并退出厂家 App")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .refused:
                Text("这盏灯已被其他 App 重新绑定")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("重新添加…", action: addAgain)
                    .controlSize(.small)
            }
        }
    }
}

private struct BrightnessSlider: View {
    @Binding var level: Double
    let isOn: Bool

    var body: some View {
        HStack {
            Slider(value: $level, in: 1...100) {
                Text("亮度")
            } minimumValueLabel: {
                Image(systemName: "sun.min")
            } maximumValueLabel: {
                Image(systemName: "sun.max")
            }
            .labelsHidden()
            Text(level / 100, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .frame(width: 42, alignment: .trailing)
        }
        .foregroundStyle(isOn ? .primary : .secondary)
    }
}

/// The vendor's colour mixes. The part of the name in front of the slash is the vendor's group.
private struct PresetPicker: View {
    @Binding var selection: String
    let names: [String]

    var body: some View {
        Picker("光色", selection: $selection) {
            ForEach(groups, id: \.self) { group in
                Section {
                    ForEach(names.filter { $0.hasPrefix(group + "/") }, id: \.self) { name in
                        Text(name.replacing("/", with: " · "))
                    }
                }
            }
        }
        .controlSize(.small)
    }

    private var groups: [String] {
        names.map { String($0.prefix { $0 != "/" }) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

private struct HomeStatus: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NetworkNotice(network: model.homeKit.network)
            HStack {
                Label(model.homeKit.state.isPaired ? "已加入「家庭」" : "尚未加入「家庭」", systemImage: "house")
                    .labelStyle(AlignedLabelStyle())
                Spacer()
                if !model.homeKit.state.isPaired {
                    Button("加入…") { model.windows.show(.pairing, for: model) }
                }
            }
        }
    }
}

private struct MenuFooter: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Button("添加灯具…", systemImage: "plus") { model.windows.show(.addLamp, for: model) }
            Button("设置…", systemImage: "gearshape") { model.windows.show(.settings, for: model) }
            Button("退出", systemImage: "power") { model.quit() }
        }
        .buttonStyle(MenuItemStyle())
        .padding(-MenuItem.margin)          // so that the icons line up with everything above
    }
}

/// Makes a button as wide as the panel and lights it up below the pointer, like an item of a menu.
private struct MenuItemStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuItem(configuration: configuration)
    }
}

private struct MenuItem: View {
    static let margin: CGFloat = 6

    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .labelStyle(AlignedLabelStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.margin)
            .background(.primary.opacity(configuration.isPressed ? 0.16 : isHovered ? 0.08 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .onChange(of: configuration.isPressed) {
                // A click closes the panel, and nobody says that the pointer is gone.
                if !configuration.isPressed { isHovered = false }
            }
    }
}

/// Gives all icons the same width, so that the titles next to them line up.
private struct AlignedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}
