# UU 屏幕助手

macOS 菜单栏应用，为网易 UU 远程提供显示器切换和窗口分辨率同步。适用于 Apple 芯片 Mac，最低系统版本为 macOS 14。项目与网易、BetterDisplay 和 Tailscale 均无隶属关系。

[下载最新版本](https://github.com/chunkithwang/uu-screen-assistant/releases/latest) · [使用说明](outputs/UU%20屏幕助手说明.txt) · [MIT 许可证](LICENSE)

## 快速开始

1. 将 ZIP 中的「UU 屏幕助手」解压到应用程序文件夹后打开。当前公开构建使用本机临时签名，未经过 Apple Developer ID 公证。首次打开可能被 macOS 拦截，可选择从源码自行构建。
2. 在两台 Mac 打开「窗口同步」。每台电脑在浏览器中分别授权内置 Tailscale，加入同一网络。无需另外安装 Tailscale 客户端。
3. 核对两边的节点名，在「配对设备」中互选。按系统提示给需要读取 UU 窗口的助手授予辅助功能权限。
4. 建立 UU 远程会话。应用自动识别哪一台正在控制、哪一台正在被控。首次配对仍由用户确认，切换远程目标时也请核对所选设备。

仅发送窗口尺寸时，安装面板应用即可。**需要控制实体屏和调整被控端虚拟屏的 Mac，还需要以下后台服务及 BetterDisplay 配置。** ZIP 不会代装后台服务或自动断开实体屏。

| UU 状态 | 同步行为 |
| --- | --- |
| 正在控制其他设备 | 读取单个远控窗口的可用宽高，松开鼠标、尺寸稳定约 1 秒后发送 |
| 本机被一台设备控制 | 确认后台已接管、仅虚拟主屏在线后，选择最接近的 2× HiDPI 模式 |
| 同时有入站和出站连接 | 优先接收本机尺寸，避免向对端回送 |
| 多台设备连入或正在恢复 | 暂停尺寸同步 |
| 没有连接 | 停止收发，保留配对 |

同步依赖简体中文 UU 界面。普通窗口扣除 40 点工具栏，全屏按完整窗口计算，计时器隐藏或多个远控窗口可能导致读取失败。只使用已有的 HiDPI 模式。尺寸小幅变化时优先保留当前模式，避免被控端窗口反复重排。

### 自动贴合画面

两端都升级至 1.2.1 后，被控端会回传实际虚拟屏宽高。控制端默认开启「窗口同步 → 自动贴合画面」。松手后，助手会按实际画面比例收窄前台 UU 普通窗口或降低它的高度，保留完整画面。每次最多收窄或降低 12%，不改变窗口位置。全屏、识别到的平铺或最大化窗口、比例相差过大以及 UU 不允许更改尺寸时会保留原窗口，可能有黑边。

如果四边同时留黑，请检查控制端 UU 的「窗口设置」，选择「自适应」而非「实际大小 1:1」。助手不读取画面像素，也不会修改 UU 的缩放设置。大幅改变窗口时仍可能需要切换虚拟屏模式，桌面可能短暂重排。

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

首次构建会下载锁定版本的 Go 模块及经过 SHA-256 校验的 Sparkle 框架。生成的 Panel.app 是面板，UUDisplayGuard.app 是辅助功能探测器。两个应用都在 work/betterdisplay 下。可使用 `./script/build_and_run.sh --verify` 验证后台启动。本机开发可在构建前设置 `CODESIGN_IDENTITY` 保持签名身份稳定，更新后请检查辅助功能权限。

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
- 维护者发布时递增 Panel.Info.plist 中的版本号及构建号，构建后执行 `script/package-release.sh`。该脚本需要登录钥匙串中与公钥匹配的专用密钥。发布对应 GitHub Release 的 ZIP 和原样签名的 appcast.xml。派生版本请换用自己的更新地址、签名密钥和包标识。
- 项目代码采用 MIT 许可证。Sparkle、Tailscale 和其他依赖适用各自许可证，随包声明在 Contents/Resources 下。
