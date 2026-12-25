# 给 AI 助手的说明

目标：在用户的 Mac 上装好 TankLight，把用户的尼特利（Netlea）水族灯接入 Apple「家庭」App。

请用用户的语言交流。命令的输出是 JSON，其中 `nextStep` 会告诉你还差哪一步；不确定时先运行 `status`。

## 开始之前

先确认这些条件，有一条不满足就告诉用户，不要继续：

- `uname -m` 是 `arm64`，`sw_vers -productVersion` 不低于 14
- 灯的型号在 [MODELS.md](MODELS.md) 的支持列表里
- 你能在用户的这台 Mac 上执行命令，而且用户就在 Mac 和灯旁边

再把会发生的变化告诉用户，得到同意后再动手：

- 灯添加到 TankLight 后，厂家 App 不能再通过蓝牙控制它。想换回去，把灯断电再通电，在厂家 App 里重新添加。
- 添加时灯会初始化：光色回到出厂设置，灯里存的行程（定时）会被清除，以后用「家庭」App 的自动化代替。
- TankLight 只用蓝牙。灯如果以前在厂家 App 里设置过 Wi-Fi，它自己仍会联网；用户不想让它联网的话，可以在路由器里禁止它。
- Mac 要一直开着，并且在灯的蓝牙范围内。

有四件事只有用户能做，到时候请明确说出来并等用户完成：点“允许”、给灯断电再通电、扫描二维码、在手机上退出厂家 App。不要替用户点系统的权限窗口，也不要关闭或绕过系统的安全设置。

## 1. 安装

```bash
mkdir -p /tmp/tanklight && cd /tmp/tanklight
curl -fLO https://github.com/zhangchaosd/tanklight/releases/latest/download/TankLight-macos-arm64.zip
curl -fLO https://github.com/zhangchaosd/tanklight/releases/latest/download/TankLight-macos-arm64.zip.sha256
shasum -a 256 -c TankLight-macos-arm64.zip.sha256
ditto -x -k TankLight-macos-arm64.zip /Applications
open /Applications/TankLight.app
```

如果下载返回 404，用户又登录了 `gh`，可以改用 `gh release download --repo zhangchaosd/tanklight --pattern 'TankLight-*'`。

校验不通过就停下来告诉用户。

如果已经装过旧版本，先运行 `/Applications/TankLight.app/Contents/MacOS/TankLight quit`，删除旧的 `/Applications/TankLight.app`，再解压新版本。灯和配对信息存在别处，不会丢。打开新版本时 macOS 会再问一次蓝牙权限，请用户点“允许”。

## 2. 权限

第一次打开时，macOS 会询问蓝牙和本地网络。请用户都点“允许”。开着防火墙时，还可能询问是否接受传入连接，也需要允许。

然后检查：

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight status
```

`bluetooth` 应该是 `ready`，`homeKit.network` 应该是 `visible`。

还没有灯的时候，App 会自己打开“添加灯具”窗口。用下面的命令添加时不需要它，开着或关掉都可以。

## 3. 添加灯

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight scan
```

`nearby` 是附近的灯。`support` 是 `supported` 的才能添加。`readyToAdd` 表示这盏灯在最近十分钟内通过电，可以直接添加。

有好几盏灯分不清时，请用户只给其中一盏断电再通电，再运行一次 `scan`：`readyToAdd` 变成 `true` 的就是它。

问用户想给灯起什么名字，然后逐盏添加：

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight add <id> --name <名字> --wait 100
```

- 这条命令会一直等到灯重新通电，最多等 `--wait` 指定的秒数。先请用户拔掉灯的电源、等 10 秒再插上，再运行它。
- 超时了可以直接再运行一次。

添加后确认灯真的听话：

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight set <id> 30
```

问用户灯有没有变暗，再按用户的喜好调回去。灯现在是出厂的光色，`preset <id>` 会列出其他可选的光色。

## 4. 接入「家庭」App

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight pair
```

Mac 屏幕上会出现二维码。请用户：

1. 让 iPhone 和 Mac 连接同一个网络；
2. 打开「家庭」App，点右上角的 +，选择“添加配件”，扫描二维码；
3. 出现“未认证的配件”时选择“仍然添加”，这是所有非商业 HomeKit 项目的正常提示。

再运行 `status`，`homeKit.paired` 应该是 `true`。以后添加的灯会自动出现，不用再扫码。

## 5. 收尾

问用户要不要打开这两项。前一项让 Mac 重启并登录后自动恢复，后一项避免 Mac 睡眠后灯“未响应”：

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight login on
/Applications/TankLight.app/Contents/MacOS/TankLight awake on
```

最后请用户在「家庭」App 里开关一次灯，确认成功。

## 命令

运行 `TankLight help` 查看全部命令。`<lamp>` 可以是 id，也可以是名字。

| 命令 | 作用 |
| --- | --- |
| `status` | 蓝牙、灯、「家庭」App 的状态和下一步 |
| `scan [秒]` | 查找附近的灯 |
| `add <id> [--name 名字] [--wait 秒]` | 添加灯 |
| `set <lamp\|all> <on\|off\|1-100>` | 开关、调亮度 |
| `preset <lamp> [光色]` | 列出或选择光色 |
| `rename <lamp> <名字>`、`remove <lamp>` | 改名、移除 |
| `pair` | 显示二维码 |
| `unpair --yes` | 与所有手机和中枢解除配对；「家庭」App 里的房间和自动化会丢失，先征得用户同意 |
| `login <on\|off>`、`awake <on\|off>` | 登录时打开、不让 Mac 睡眠 |
| `quit` | 退出 App |

## 出了问题

| 现象 | 处理 |
| --- | --- |
| `bluetooth` 是 `denied` | 请用户在“系统设置 › 隐私与安全性 › 蓝牙”里打开 TankLight |
| `homeKit.network` 是 `denied` | 请用户在“系统设置 › 隐私与安全性 › 本地网络”里打开 TankLight |
| 更新后权限失效，但系统设置里显示已打开 | 请用户把开关关掉再打开，然后重新打开 App。更新会改变 App 的签名 |
| `scan` 找不到灯 | 灯没通电、离得太远，或者正被别的设备连着。请用户在所有手机上完全退出厂家 App |
| 灯的 `connection` 是 `refused` | 灯被别的 App 重新绑定了。重新运行 `add <id>` |
| iPhone 扫码后找不到配件 | 确认 iPhone 和 Mac 在同一个网络、不是访客网络，两边都关掉 VPN；检查防火墙是否允许 TankLight 接受传入连接 |
| 「家庭」App 显示“未响应” | 运行 `status`：命令连不上说明 App 没有打开；灯没连上请看上面几条；都正常则检查 Mac 是否会睡眠 |
| 在「家庭」App 里删掉了桥接器，扫码又加不回来 | 征得用户同意后运行 `unpair --yes`，再运行 `pair` |

查看日志：

```bash
/usr/bin/log show --last 10m --info --style compact --predicate 'subsystem == "io.github.zhangchaosd.tanklight"'
```

`~/Library/Application Support/TankLight/state.json` 里有灯的密码和 HomeKit 密钥。不要读取、展示或上传它。

## 卸载

```bash
/Applications/TankLight.app/Contents/MacOS/TankLight login off
/Applications/TankLight.app/Contents/MacOS/TankLight quit
```

再请用户在「家庭」App 里移除 TankLight 桥接器，然后删除 `/Applications/TankLight.app` 和 `~/Library/Application Support/TankLight`。

## 参与开发

构建和测试的方法见 [README](README.md#开发)。协议在 `Sources/TankLight/Lamp`，HomeKit 服务端在 `Sources/TankLight/HomeKit`，界面在 `Sources/TankLight/App`，命令行在 `Sources/TankLight/CLI`。`ModelData.swift` 由 `Scripts/extract-models.mjs` 生成，不要手改。不要提交真实灯具的地址、密码或配对码。
