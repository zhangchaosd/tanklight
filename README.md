# TankLight

把尼特利（Netlea）新一代智能水族灯接入 Apple「家庭」App。一台 Mac、一个小 App，不需要厂家账号，也不经过厂家的服务器。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/menu-dark.png">
  <img src="Docs/menu.png" width="300" alt="状态栏面板：每盏灯的开关、亮度和光色">
</picture>

- 在「家庭」App、Siri 和自动化里开关灯、调亮度；也可以在 Mac 的状态栏里调，两边实时同步
- 新买的灯、已经绑定过厂家 App 的灯都能添加，断电再通电一次就行
- 只用蓝牙和家里的局域网，App 本身不连接互联网
- 亮度、颜色和风扇转速都按厂家为每个型号设定的参数表发送

> 非官方项目，与尼特利无关。作者实际用过的型号只有 NL-5S-530-S41 和 NL-6S-6140-P32；其他型号按厂家的参数表支持，还没有实测。

## 需要什么

- 一台 Apple 芯片的 Mac，macOS 14 或更新版本（目前只在 macOS 27 上测试过），放在灯的蓝牙范围内，并且平时一直开着
- 灯的型号在[支持列表](MODELS.md)里
- 想在外面控制，或者用「家庭」App 的自动化，还需要 HomePod 或 Apple TV 作为家居中枢

## 安装

### 让 AI 帮你装

把这句话发给能在你的 Mac 上执行命令的 AI 助手（例如 Claude Code）：

> 请按照 https://github.com/zhangchaosd/tanklight 里 AGENTS.md 的说明，把我的水族灯接入「家庭」App。

它会完成安装，并在需要你动手时告诉你：点两次“允许”、给灯断电再通电、用 iPhone 扫码。

### 自己装

1. 下载 [TankLight-macos-arm64.zip](https://github.com/zhangchaosd/tanklight/releases/latest/download/TankLight-macos-arm64.zip)，解压后把 TankLight 拖进“应用程序”。
2. 打开 TankLight。如果 macOS 提示无法验证开发者，请到“系统设置 › 隐私与安全性”，在页面底部点“仍要打开”。
3. 允许使用蓝牙和本地网络。
4. 在“添加灯具”窗口里选中你的灯，按提示给灯断电再通电。
5. 用 iPhone 的「家庭」App 扫描窗口里的二维码。

之后可以在“设置”里打开“登录时自动打开”和“不让这台 Mac 自动睡眠”。

## 常见问题

**添加以后，厂家 App 还能用吗？**
灯同一时间只认一个控制者。添加到 TankLight 以后，厂家 App 就不能再通过蓝牙控制它了。想换回去，把灯断电再通电，在厂家 App 里重新添加即可。

**灯里原来设置的行程（定时）呢？**
添加时灯会先初始化，和在厂家 App 里添加时一样：光色回到出厂设置，灯里存的行程会被清除。请改用「家庭」App 的自动化。

**灯还会连接厂家的服务器吗？**
TankLight 只用蓝牙，不连接厂家的服务器。但如果灯以前在厂家 App 里设置过 Wi-Fi，添加到 TankLight 以后它自己仍会连着 Wi-Fi。不想让灯联网，可以在路由器里禁止它；蓝牙控制用不到 Wi-Fi。

**「家庭」App 显示“未响应”？**
多半是 Mac 睡眠了，或者 TankLight 没有打开。点状态栏的小鱼图标，可以看到每盏灯是否已连接。

**找不到灯？**
灯被别的设备连着时是看不到的。请在所有手机上完全退出厂家 App，再把 Mac 放近一些。

**能调颜色吗？**
可以在状态栏里选择厂家的预设光色。「家庭」App 里目前只有开关和亮度。

## 开发

需要带 Swift 6.2 或更新版本的 Xcode（目前用 Xcode 27.3 开发和测试）。没有任何第三方依赖。

```bash
swift test                        # 单元测试
swift build && node Tests/e2e/app.mjs    # 用模拟的灯跑完整流程
Scripts/build-app.sh              # 生成 dist/TankLight.app
```

没有灯也能运行：`TANKLIGHT_SIMULATE='NL-5S-530-S41*'` 会用模拟的灯代替蓝牙，见 [Launch.swift](Sources/TankLight/App/Launch.swift)。

发布新版本：修改 `Support/Info.plist` 里的两个版本号并提交，运行 `Scripts/build-app.sh`，再用 `gh release create v<版本号> dist/TankLight-*` 上传。
