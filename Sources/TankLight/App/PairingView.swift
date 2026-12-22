import CoreImage.CIFilterBuiltins
import SwiftUI

/// Shows the code that adds the bridge to the Home app.
struct PairingView: View {
    let homeKit: HAPServer
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if homeKit.state.isPaired {
                PairedNote(finish: finish)
            } else {
                PairingCode(uri: homeKit.state.setupURI, code: homeKit.state.setupCode)
                if case .blocked = homeKit.network {
                    Notice(text: "没有本地网络权限，「家庭」App 找不到灯具", settings: .localNetwork)
                }
            }
        }
        .padding(24)
        .frame(width: 380)
    }
}

private struct PairingCode: View {
    let uri: String
    let code: String

    var body: some View {
        if let image = Self.qrCode(uri) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: 200, height: 200)
                .padding(12)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityLabel("配对二维码")
        }
        Text(code)
            .font(.title.monospacedDigit().bold())
            .textSelection(.enabled)
        VStack(alignment: .leading, spacing: 6) {
            Text("1. 让 iPhone 和这台 Mac 连接同一个网络")
            Text("2. 打开「家庭」App，点右上角的 +，选择“添加配件”")
            Text("3. 扫描上面的二维码")
            Text("4. 提示“未认证的配件”时，选择“仍然添加”")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // One pixel per module, so enlarge it before anything can blur the edges.
        let image = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 20, y: 20))
        return image.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

private struct PairedNote: View {
    let finish: () -> Void

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.largeTitle)
            .imageScale(.large)
            .foregroundStyle(.green)
        Text("已加入「家庭」")
            .font(.title2)
        Text("以后添加的灯会自动出现在「家庭」App 里。要让家人也能控制，请在「家庭」App 里邀请他们。")
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Button("完成", action: finish)
            .keyboardShortcut(.defaultAction)
    }
}
