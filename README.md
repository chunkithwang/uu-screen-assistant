# UU 屏幕助手

macOS 菜单栏应用，为网易 UU 远程提供显示器切换和窗口分辨率同步。适用于 Apple 芯片 Mac，最低系统版本为 macOS 14。项目与网易、BetterDisplay 和 Tailscale 均无隶属关系。

[下载最新版本](https://github.com/chunkithwang/uu-screen-assistant/releases/latest) · [使用说明](outputs/UU%20屏幕助手说明.txt) · [MIT 许可证](LICENSE)

## 快速开始

1. 将 ZIP 中的「UU 屏幕助手」解压到应用程序文件夹后打开。公开构建使用自签名证书（1.2.16 及更早版本为临时签名），未经过 Apple Developer ID 公证。首次打开可能被 macOS 拦截，可选择从源码自行构建。
2. 在两台 Mac 打开「窗口同步」。每台电脑在浏览器中分别授权内置 Tailscale，加入同一网络。无需另外安装 Tailscale 客户端。
3. 核对两边的节点名，在「配对设备」中互选。在控制端点「启用读取器」，按系统提示授予「UU 窗口读取器」辅助功能权限。
4. 建立 UU 远程会话。应用自动识别哪一台正在控制、哪一台正在被控。首次配对仍由用户确认，切换远程目标时也请核对所选设备。

仅发送窗口尺寸，或在独立被控端自动同步虚拟屏分辨率时，安装面板应用即可。**需要自动断开并恢复实体屏的被控端 Mac，还需要以下后台服务及 BetterDisplay 配置。** ZIP 不会代装后台服务或自动断开实体屏。

| UU 状态 | 同步行为 |
| --- | --- |
| 正在控制其他设备 | 读取单个远控窗口的可用宽高，松开鼠标、尺寸稳定约 1 秒后发送 |
| 本机被一台设备控制 | 确认虚拟屏就绪后，按画面区宽高选择或生成 2× HiDPI 模式 |
| 同时有入站和出站连接 | 优先接收本机尺寸，避免向对端回送 |
| 多台设备连入或正在恢复 | 暂停尺寸同步 |
| 没有连接 | 停止收发，保留配对 |

同步依赖简体中文 UU 界面。普通窗口扣除 40 点工具栏，全屏按完整窗口计算。同时打开多个 UU 远控窗口时，可在「窗口同步」中为配对设备填写或一键选用 UU 远控窗口显示的设备名称，仅读取匹配的远控窗口；未填写设备名时仅在单个远控窗口下自动同步。计时器隐藏可能导致读取失败。
### 控制端的辅助功能权限

1.2.4 起，控制端由「UU 窗口读取器」独立读取 UU 远控窗口。升级旧版后，在控制端的「窗口同步」中启用它，再到「系统设置 → 隐私与安全性 → 辅助功能」打开「UU 窗口读取器」的开关。若系统没有列出它，点「在访达中显示」定位读取器，再将它拖进权限列表。只用作被控端时，保留原有 UUDisplayGuard 授权即可。

读取器固定安装在 `~/Library/Application Support/UUDisplayGuard/WindowReader/UU 窗口读取器.app`。主助手更新时，已安装的读取器和授权会保持原样，助手重启后自动重新连接。若新旧读取器由同一证书签名，新版会自动替换并保留授权。临时签名的读取器每次构建都会被系统视为新应用，因此只在点击「更新读取器」后替换，并需重新允许一次辅助功能；选择「暂不更新」可继续使用现有版本。启动时助手校验签名和首次安装的代码身份。若读取器本身被移除、替换，或系统重置授权，可能需要重新设置。发布包使用临时签名，相关限制见 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)。

读取器只检查 UU 界面，不向窗口写入内容。它通过当前用户私有的本地文件传递授权状态、连接方向、控制设备数量、远控窗口设备名和画面宽高，不保存远程画面内容或屏幕图像。关闭同步或退出助手后，读取器会停止。要移除它，先关闭同步，再撤销其授权并移除上面的独立应用。旧版「UU 屏幕助手」的辅助功能开关可关闭，不影响独立的 UUDisplayGuard。

### 被控端动态分辨率

从 1.2.3 起，助手仅读取控制端 UU 窗口，保留其大小与位置。拖动结束并稳定约一秒后，被控端按画面区宽高设置虚拟屏的逻辑分辨率。虚拟屏 2× HiDPI 的实际像素宽高为逻辑宽高的两倍。被控端升级后，1.2.1 和 1.2.2 控制端不会再收到触发本地改窗的旧回执。

- 若被控端已安装 BetterDisplay，助手优先使用 BetterDisplay 虚拟屏（支持配合显示器后台自动断开实体屏，或独立模式下 BetterDisplay 虚拟屏单独在线时自动识别同步）。BetterDisplay 虚拟屏需启用自定义分辨率列表和 HiDPI，列表中需保留 2560 × 1440。助手核对虚拟屏 tag、厂商和型号，仅在确认单台设备连入时修改。
- 若独立被控端未安装 BetterDisplay，默认开启的「内置虚拟屏」会自动启用 macOS 内置虚拟屏（`CGVirtualDisplay`）并切换任意 2× HiDPI 分辨率，断开后自动恢复原主屏和显示器排列。
- 优先复用已有模式，缺少时添加。目标逻辑尺寸范围为 1024 × 640 到 2560 × 1600，超出时尽量等比缩放。无法创建时可能使用近似模式或保留原画面。控制端 UU 建议选择「自适应」。
- 首次新增尺寸时 BetterDisplay 可能重建虚拟屏，远程画面可能短暂刷新。助手等待原虚拟屏重新上线，跳过临时显示器。同一尺寸的周期性报告不会重复重建。
- 助手在本机 UUDisplayGuard 支持目录内备份首次读取的自定义模式列表，最多轮换自己生成的 16 个模式。手工更改列表后重新识别原有条目，列表达到 64 项时停止扩充。请在实体屏恢复后再手工更改虚拟屏定义。

## 星际穿梭

在「窗口同步」中可以预览或关闭 Metal 过渡效果。两端均升级到 1.2.0 或更新版本后，被控端准备改变虚拟屏模式时通知控制端。在当前前台的 UU 画面区域临时显示星轨，切换完成后淡出，不接管键鼠。识别不到对应窗口、系统打开「减弱动态效果」、重复上报相同模式时不播放。若连接中断，过渡会超时退出。手动从 macOS 显示器设置修改分辨率不会触发过渡。

## 构建与测试

在 Apple 芯片 Mac 上安装 Xcode Command Line Tools、Go 1.27.5 或更新版本及 Python 3.9 或更新版本。在仓库根目录执行以下命令。

```sh
bash work/betterdisplay/build-panel.sh
bash work/betterdisplay/build-probe.sh
for test in work/betterdisplay/test-*.py; do python3 "$test" || exit; done
(cd work/betterdisplay/tailbridge && go test -tags ts_omit_logtail ./...)
(cd work/betterdisplay/tailbridge && go test -tags ts_omit_logtail,integration -run TestEmbeddedNetwork .)
```

首次构建会下载锁定版本的 Go 模块及经过 SHA-256 校验的 Sparkle 框架。生成的 Panel.app 是面板，内含首次安装用的 WindowReader.zip。UUDisplayGuard.app 是被控端辅助功能探测器。两个应用都在 work/betterdisplay 下。可使用 `./script/build_and_run.sh --verify` 验证后台启动。构建前设置 `CODESIGN_IDENTITY` 可保持签名身份稳定。`script/build-release.sh` 固定使用项目专用的自签名证书，证书只含通用名称；私钥存放在仓库之外的 `~/.uu-screen-assistant-signing`，需整个文件夹妥善备份，不得公开或提交到仓库，更换证书会让所有用户重新授权。派生版本请换用自己的证书。从临时签名首次换到证书签名时仍需授权一次。

## 被控端部署

此功能适用于已配置 BetterDisplay 的 Mac。先准备能从本机操作的键鼠和备用恢复方式。断开全部实体屏后，如果远控异常，可能暂时看不到本机桌面。

1. 在 BetterDisplay 中准备支持 2560 × 1440 HiDPI 的独立虚拟屏，并确认允许断开全部实体显示器。运行 `/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay get -identifiers` 核对设备类型、UUID 和 tagID。
2. 将 [配置模板](work/betterdisplay/displays.example.json) 复制为 `~/Library/Application Support/UUDisplayGuard/displays.json`。将要管理的实体显示器 UUID 写入 physicalUUIDs。virtualTag 是 VirtualScreen 的 tagID 字符串。virtualVendor 和 virtualModel 对应 CoreGraphics 对此虚拟屏报告的厂商及型号数字。模板中的数值仅供参考。不要把 UU 临时虚拟屏加入实体屏列表。未配置实体屏时不会自动接管。
3. 将 guard.py、watchdog.py 和 UUDisplayGuard.app 放在配置文件同一目录。给 UUDisplayGuard.app 授予辅助功能权限。将 Panel.app 复制为 `~/Applications/UU 屏幕助手.app`。
4. 将 [登录项模板](work/betterdisplay/launch-agents) 中的 __HOME__ 替换为用户主目录绝对路径，放入 ~/Library/LaunchAgents。确认 /usr/bin/python3 可用，重新登录。面板中实体屏名称和型号匹配仍按 Studio Display 与 U2790B 双屏布局设计，其他机型可在 Panel.swift 适配。后台根据本机 UUID 白名单切换。
5. 首次测试应在现场完成。若需中止，使用面板中的「暂停并恢复双屏」或运行 `/usr/bin/python3 "$HOME/Library/Application Support/UUDisplayGuard/guard.py" restore`。不要在接管期间改动显示器映射。

断开入站会话后按快照恢复实体主屏、其他屏幕及布局。仅在确认没有出站控制时请求显示器休眠。退出面板会停止窗口同步，独立后台继续运行。

## 隐私与更新

- 同步模块使用 [tsnet](https://tailscale.com/docs/features/tsnet)。双方按 Tailscale 节点 ID 校验身份，只交换窗口宽高、虚拟屏实际宽高和切换状态信号。需要放行配对节点之间的 Tailscale IPv4 TCP 42036，无需公网端口映射。登录数据存放在用户的 UUDisplayGuard/Tailnet 目录，请勿分享。
- 1.2.0 起使用 [Sparkle](https://sparkle-project.org/documentation/) 每天检查一次面板更新，菜单栏也可手动检查。更新需要用户确认，不替换独立部署的后台脚本或探测器。更新清单和 ZIP 均通过 EdDSA 验签。
- 维护者发布时递增 Panel.Info.plist 中的版本号及构建号，再执行 `script/package-release.sh`，它会构建、签名并打包。该脚本需要上述签名证书，以及与公钥匹配的更新密钥（优先读取同一文件夹中的 `sparkle-key`，否则使用登录钥匙串）。发布对应 GitHub Release 的 ZIP 和原样签名的 appcast.xml。派生版本请换用自己的更新地址、签名密钥和包标识。
- 项目代码采用 MIT 许可证。Sparkle、Tailscale 和其他依赖适用各自许可证，随包声明在 Contents/Resources 下。
