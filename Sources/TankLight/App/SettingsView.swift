import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        Form {
            GeneralSettings(model: model)
            LampSettings(model: model)
            HomeSettings(model: model)
            AboutSection()
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 600)
    }
}

private struct GeneralSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Toggle("登录时自动打开", isOn: $model.opensAtLogin)
            Toggle(isOn: $model.keepsMacAwake) {
                Text("不让这台 Mac 自动睡眠")
                Text("Mac 睡眠时，「家庭」App 会显示灯具未响应。显示器仍会正常关闭。")
            }
        } footer: {
            if model.isLoginItemBlocked {
                Text("请在“系统设置 › 通用 › 登录项与扩展”中允许 TankLight。")
                    .foregroundStyle(.orange)
            }
        }
        .onAppear { model.refreshLoginItem() }
    }
}

private struct LampSettings: View {
    let model: AppModel
    @State private var removing: Lamp?

    var body: some View {
        Section("灯具") {
            ForEach(model.lamps.lamps) { lamp in
                LampSettingsRow(lamp: lamp) { removing = lamp }
            }
            Button("添加灯具…") { model.windows.show(.addLamp, for: model) }
        }
        .confirmationDialog(
            "移除「\(removing?.name ?? "")」？", isPresented: $removing.isPresent, presenting: removing
        ) { lamp in
            Button("移除", role: .destructive) {
                Task { await model.lamps.remove(lamp) }
            }
        } message: { _ in
            Text("它在「家庭」App 里的房间、场景和自动化设置也会一起删除。灯本身不受影响，以后可以重新添加。")
        }
    }
}

private struct LampSettingsRow: View {
    let lamp: Lamp
    let remove: () -> Void
    @State private var name = ""

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                TextField("名称", text: $name)
                    .labelsHidden()
                    .onSubmit(rename)
                Text(lamp.model.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("移除…", action: remove)
        }
        .onAppear { name = lamp.name }
        .onDisappear(perform: rename)
    }

    private func rename() {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { self.name = lamp.name } else if name != lamp.name { lamp.rename(name) }
    }
}

private struct HomeSettings: View {
    let model: AppModel
    @State private var isAsking = false

    var body: some View {
        Section("「家庭」App") {
            LabeledContent("状态") {
                Text(model.homeKit.state.isPaired ? "已加入「家庭」" : "尚未加入「家庭」")
            }
            if model.homeKit.state.isPaired {
                Button("与所有设备解除配对…", role: .destructive) { isAsking = true }
            } else {
                Button("显示配对二维码…") { model.windows.show(.pairing, for: model) }
            }
        }
        .confirmationDialog("与所有设备解除配对？", isPresented: $isAsking) {
            Button("解除配对", role: .destructive) { model.homeKit.resetPairings() }
        } message: {
            Text("只有在「家庭」App 里删除了桥接器却无法重新添加时才需要这样做。房间、场景和自动化需要重新设置。")
        }
    }
}

private struct AboutSection: View {
    var body: some View {
        Section {
            LabeledContent("版本") { Text(AppInfo.version) }
            Link("项目主页", destination: AppInfo.website)
        } footer: {
            Text("非官方项目，与灯具厂家无关。")
        }
    }
}

/// Turns "there is something to present" into the Bool that dialogs want; dismissing clears it.
private extension Optional {
    var isPresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}
