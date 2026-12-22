import SwiftUI

/// The lamp the user wants to add; it may be out of range for a while.
struct ChosenLamp {
    var address: String
    var title: String

    init(_ lamp: NearbyLamp) {
        address = lamp.id
        title = lamp.advertisement.name
    }

    init(_ lamp: Lamp) {
        address = lamp.address
        title = lamp.name
    }
}

/// Finds lamps and takes them over.
struct AddLampView: View {
    let model: AppModel
    @State var chosen: ChosenLamp?
    @State var added: Lamp?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let added {
                AddedLamp(lamp: added, isPaired: model.homeKit.state.isPaired) {
                    self.added = nil
                    chosen = nil
                } finish: {
                    model.windows.close(.addLamp)
                    if !model.homeKit.state.isPaired { model.windows.show(.pairing, for: model) }
                }
            } else if let chosen {
                AddingLamp(lamps: model.lamps, lamp: chosen, added: $added) { self.chosen = nil }
            } else {
                BluetoothHint(state: model.lamps.radioState)
                NearbyLamps(lamps: model.lamps, chosen: $chosen)
            }
        }
        .padding(20)
        .frame(width: 420, height: 400, alignment: .topLeading)
        .task { await model.lamps.search() }
    }
}

private struct BluetoothHint: View {
    let state: RadioState

    var body: some View {
        switch state {
        case .ready: EmptyView()
        case .starting: Label("请在弹出的窗口中允许使用蓝牙", systemImage: "hand.raised")
        case .off: Notice(text: "蓝牙已关闭，无法连接灯具", settings: .bluetooth)
        case .denied: Notice(text: "没有蓝牙权限，无法连接灯具", settings: .bluetoothPrivacy)
        case .unsupported: Notice(text: "这台 Mac 不支持低功耗蓝牙", settings: nil)
        }
    }
}

private struct NearbyLamps: View {
    let lamps: LampStore
    @Binding var chosen: ChosenLamp?

    var body: some View {
        HStack {
            Text("附近的灯具")
                .font(.headline)
            ProgressView()
                .controlSize(.small)
        }
        List(lamps.nearby) { lamp in
            NearbyLampRow(lamp: lamp, isAdded: lamps.isAdded(lamp.id)) { chosen = ChosenLamp(lamp) }
        }
        .overlay {
            if lamps.nearby.isEmpty {
                Text("正在搜索…")
                    .foregroundStyle(.secondary)
            }
        }
        Text("找不到灯？请先在所有手机上完全退出厂家 App，灯一次只能连接一个设备。刚通电的灯会排在最前面。")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NearbyLampRow: View {
    let lamp: NearbyLamp
    let isAdded: Bool
    let choose: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(lamp.advertisement.name)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if case .supported = lamp.support {
                Button(isAdded ? "重新添加" : "添加", action: choose)
            }
        }
        .padding(.vertical, 2)
    }

    private var note: LocalizedStringKey {
        switch lamp.support {
        case .olderGeneration: "上一代灯具，暂不支持"
        case .unknown: "未收录的型号，暂不支持"
        case .supported where isAdded: "已经添加过"
        case .supported: lamp.advertisement.isReadyToAdd ? "刚通电，可以直接添加" : "添加时需要断电再通电"
        }
    }
}

private struct AddingLamp: View {
    let lamps: LampStore
    let lamp: ChosenLamp
    @Binding var added: Lamp?
    let cancel: () -> Void

    @State private var step = AddingStep.looking
    @State private var hasFailed = false

    var body: some View {
        Text(lamp.title)
            .font(.headline)
        VStack(alignment: .leading, spacing: 12) {
            if hasFailed {
                Label("没有添加成功", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("请把灯放在离 Mac 近一些的地方，再试一次。")
            } else {
                instructions
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        HStack {
            Spacer()
            Button("返回", action: cancel)
                .keyboardShortcut(.cancelAction)
        }
        .task {
            do {
                added = try await lamps.add(lamp.address) { if step != $0 { step = $0 } }
            } catch is CancellationError {
            } catch {
                hasFailed = true
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        switch step {
        case .powerCycle:
            Text("请给这盏灯断电再通电")
                .font(.title2)
            Text("拔掉电源，等 10 秒，再插上。灯只在刚通电的 10 分钟内接受新的控制者，通电后会自动继续。")
        case .looking:
            Text("正在等待灯具上线…")
                .font(.title2)
            Text("请确认灯已通电。如果一直没有反应，请在所有手机上完全退出厂家 App。")
        case .connecting:
            Text("正在添加…")
                .font(.title2)
            Text("请保持灯通电，这需要几秒钟。")
        }
    }
}

private struct AddedLamp: View {
    let lamp: Lamp
    let isPaired: Bool
    let addAnother: () -> Void
    let finish: () -> Void

    @State private var name = ""

    var body: some View {
        Label("添加成功", systemImage: "checkmark.circle.fill")
            .font(.title2)
            .foregroundStyle(.green)
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("名称") {
                TextField("名称", text: $name)
                    .labelsHidden()
                    .onSubmit(save)
            }
            Text(isPaired
                ? "这盏灯会自动出现在「家庭」App 里，可能需要等几秒。"
                : "接下来用 iPhone 扫描二维码，把灯加入「家庭」。")
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { name = lamp.name }
        HStack {
            Button("继续添加") {
                save()
                addAnother()
            }
            Spacer()
            Button(isPaired ? "完成" : "下一步") {
                save()
                finish()
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, name != lamp.name { lamp.rename(name) }
    }
}
