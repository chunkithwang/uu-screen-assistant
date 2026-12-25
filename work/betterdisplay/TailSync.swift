import SwiftUI
import AppKit
import ApplicationServices

struct TailPeer: Decodable, Identifiable {
    let ID: String
    let Name: String
    let Online: Bool
    var id: String { self.ID }
}
private struct BridgeEvent: Decodable {
    let Kind, State, Login, Name, ID: String
    let Request: UInt64
    let Peers: [TailPeer]?
    let Width, Height: Int
    let ModeWidth, ModeHeight: Int?
}

final class TailSync: ObservableObject {
    private let defaults = UserDefaults.standard
    private let worker = DispatchQueue(label: "local.uudisplay.sync", qos: .utility)
    private var process: Process?
    private var input: FileHandle?
    private var timer: Timer?
    private let flight = FlightOverlay()
    private var pendingViewer: UUWindow.Viewer?
    private var serial: UInt64 = 0
    private var latestMode: UInt64?
    private var lastAttempt: UUWindow.Viewer?
    private var attempts = VirtualResize.Attempts()
    @Published var autoFit = UserDefaults.standard.object(forKey:"tail.autoFit") as? Bool ?? true {
        didSet {
            defaults.set(autoFit,forKey:"tail.autoFit")
            lastAttempt = nil
            filter = ViewportFilter()
        }
    }
    @Published var effect = UserDefaults.standard.object(forKey:"tail.effect") as? Bool ?? true {
        didSet {
            defaults.set(effect,forKey:"tail.effect")
            if !effect { flight.cancel() }
        }
    }
    private var filter = ViewportFilter()
    private var sampling = false
    private var lastResize = -Double.infinity
    private var generation = 0 {
        didSet { pendingViewer = nil; lastAttempt = nil; latestMode = nil }
    }
    private var enabledKey: String { "tail.enabled" }
    let node: String
    let standalone: Bool
    private let dir: URL

    @Published private(set) var enabled = false
    @Published private(set) var role = SyncRole.idle
    private var probing = false
    private var localDirection = UUConnectionStatus()
    private var lastDirection = -Double.infinity
    private var sending: Bool { role == .send }
    @Published private(set) var selected: String
    @Published private(set) var peers: [TailPeer] = []
    @Published private(set) var login: URL?
    @Published private(set) var state = "未启用"
    @Published private(set) var activity = ""
    @Published private(set) var needsPermission = false
    @Published private(set) var stopping = false

    init() {
        dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/UUDisplayGuard")
        standalone = !FileManager.default.fileExists(atPath: dir.appendingPathComponent("guard.py").path)
        selected = defaults.string(forKey: "tail.peer") ?? ""
        node = defaults.string(forKey: "tail.node") ?? "uu-screen-" + UUID().uuidString.lowercased().prefix(8)
        defaults.set(node, forKey: "tail.node")
        if defaults.bool(forKey: enabledKey) && !CommandLine.arguments.contains("--verify-sync") { start() }
    }
    var connected: Bool { selected != "" && peers.contains { $0.id == selected && $0.Online } }
    func select(_ id: String) {
        flight.cancel()
        generation += 1
        selected = id
        defaults.set(id, forKey: "tail.peer")
        activity = ""
        filter = ViewportFilter()
        write()
    }
    func authorize() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    private func write(_ size: Viewport? = nil, logout: Bool = false, phase: String = "", request: UInt64 = 0) {
        guard let input, process?.isRunning == true else { return }
        let message: [String: Any] = ["Phase":phase, "Request":request, "Role":role.wire, "Peer":selected, "Width":size?.width ?? 0, "Height":size?.height ?? 0, "Logout":logout]
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        do { try input.write(contentsOf: data) } catch { activity = "通信模块未响应，请重新连接" }
    }
    func logout() {
        select("")
        write(logout: true)
        state = "正在退出登录…"
    }
    func stop() {
        flight.cancel()
        defaults.set(false, forKey: enabledKey)
        enabled = false
        stopping = process != nil
        generation += 1
        timer?.invalidate(); timer = nil
        try? input?.close(); input = nil
        login = nil; peers = []; activity = ""; state = "未启用"
        needsPermission = false; role = .idle
        if let child = process {
            DispatchQueue.main.asyncAfter(deadline: .now()+5) {
                if child.isRunning { child.terminate() }
            }
        }
    }
    func start() {
        guard process == nil, !stopping else { return }
        let child = Process(), up = Pipe(), down = Pipe()
        child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailBridge")
        child.arguments = ["auto", node]
        child.standardInput = up
        child.standardOutput = down
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { state = "无法启动内置模块，请检查应用是否完整"; return }
        process = child; input = up.fileHandleForWriting
        defaults.set(true, forKey: enabledKey)
        enabled = true; state = "正在连接…"
        filter = ViewportFilter()
        write()
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.sample() }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var data = Data()
            let reader = down.fileHandleForReading
            while true {
                let part = reader.availableData
                if part.isEmpty { break }
                data.append(part)
                while let end = data.firstIndex(of: 10) {
                    let line = data[..<end]
                    if let event = try? JSONDecoder().decode(BridgeEvent.self, from: line) {
                        DispatchQueue.main.async {
                            if self?.process === child, self?.enabled == true { self?.handle(event) }
                        }
                    }
                    data.removeSubrange(...end)
                }
            }
            child.waitUntilExit()
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.process = nil; self.stopping = false
                if self.enabled {
                    self.stop()
                    self.state = child.terminationStatus == 4 ? "另一份助手正在使用本机节点" : "连接模块已退出，请重试"
                }
            }
        }
    }
    private func sample() {
        guard enabled, !probing else { return }
        probing = true
        let version = generation
        let paired = connected
        worker.async {
            let trusted = AXIsProcessTrusted()
            let now = ProcessInfo.processInfo.systemUptime
            let status = VirtualResize.direction(self.dir)
            let snapshot = FileManager.default.fileExists(atPath:self.dir.appendingPathComponent("session.json").path)
            let active = VirtualResize.active(self.dir)
            if status == nil && trusted && now-self.lastDirection >= 2 {
                self.localDirection = UUWindow.direction()
                self.lastDirection = now
            } else if status != nil || !trusted {
                self.localDirection = UUConnectionStatus()
                self.lastDirection = -Double.infinity
            }
            let viewer = trusted && !snapshot ? UUWindow.viewer() : nil
            let viewport = viewer?.size
            let next = SyncRole.resolve(incoming: status?.controllers ?? self.localDirection.controllers,
                outgoing: viewport != nil || status?.outbound == true || self.localDirection.outbound == true,
                pending: snapshot || status?.phase == "connecting" || status?.phase == "restoring",
                active: active, installed: !self.standalone)
            DispatchQueue.main.async {
                self.probing = false
                guard version == self.generation, self.enabled else { return }
                self.needsPermission = !trusted && (next == .send || self.standalone || status == nil)
                if next != self.role {
                    self.flight.cancel()
                    self.role = next
                    self.filter = ViewportFilter()
                    self.activity = ""
                    self.generation += 1
                    self.write()
                }
                guard paired, self.connected, self.sending, trusted else { return }
                if self.effect && viewport != nil { self.worker.async { _ = StarRenderer.shared } }
                if viewport == nil { self.flight.cancel(); self.activity = "等待一个可识别的 UU 远控窗口" }
                let dragging = NSEvent.pressedMouseButtons & 1 != 0
                if dragging || viewer.flatMap({ self.pendingViewer?.matches($0) }) != true { self.pendingViewer = nil }
                if viewer.flatMap({ self.lastAttempt?.matches($0) }) != true { self.lastAttempt = nil }
                if let size = self.filter.update(viewport, at: now, dragging:dragging) {
                    self.serial &+= 1
                    self.pendingViewer = viewer
                    self.write(size,request:self.serial)
                }
            }
        }
    }
    private func handle(_ e: BridgeEvent) {
        switch e.Kind {
        case "status":
            let before = connected
            peers = e.Peers ?? []
            if before != connected { flight.cancel(); activity = ""; filter = ViewportFilter(); generation += 1 }
            login = nil
            if let url = URL(string: e.Login), url.scheme == "https", url.user == nil, url.password == nil,
               ["login.tailscale.com","controlplane.tailscale.com"].contains(url.host ?? "") { login = url }
            switch e.State {
            case "Running": state = connected ? "双方在线" : "已连接 Tailscale"
            case "NeedsLogin": state = "需要登录授权"
            case "NeedsMachineAuth": state = "等待网络管理员批准设备"
            case "Starting": state = "正在连接…"
            default: state = "暂时离线，正在重试"
            }
        case "loggedOut": stop(); state = "已退出登录"
        case "logoutFailed": activity = "退出登录失败，请检查网络后重试"
        case "listenFailed": activity = "无法接收，正在重试"
        case "begin":
            let size = Viewport(e.Width,e.Height)
            if effect && sending && connected && e.ID == selected && e.Request == serial && size == pendingViewer?.size && NSEvent.pressedMouseButtons == 0 {
                flight.show(size)
            }
        case "end":
            if e.ID == selected { flight.finish() }
        case "mode":
            guard sending, connected, selected == e.ID, e.Request == serial,
                  let viewer = pendingViewer, viewer.size == Viewport(e.Width,e.Height),
                  let w = e.ModeWidth, let h = e.ModeHeight else { return }
            let mode = Viewport(w,h)
            guard mode.valid else { return }
            latestMode = serial
            activity = "窗口 \(viewer.size.label) · 虚拟屏 \(mode.label)"
            guard autoFit, !viewer.full, viewer.size.adjustment(for:mode) != nil,
                  lastAttempt?.matches(viewer) != true else { return }
            let version = generation
            // Wait for the transition to fade. Discard late replies after a new drag.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) {
                guard self.autoFit, self.enabled, self.generation == version, self.serial == e.Request,
                      self.pendingViewer?.matches(viewer) == true, self.sending, self.connected,
                      self.selected == e.ID, NSEvent.pressedMouseButtons == 0,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.netease.uuremote" else { return }
                self.lastAttempt = viewer
                if let fit = UUWindow.fit(viewer,to:mode) {
                    self.pendingViewer = nil
                    self.filter.adjusted(to:fit, at:ProcessInfo.processInfo.systemUptime)
                    self.activity = "窗口贴合 \(fit.label) · 虚拟屏 \(mode.label)"
                }
            }
        case "sent", "failed":
            if sending && connected && e.ID == selected && e.Request == serial && latestMode != serial {
                activity = e.Kind == "sent" ? "对端已收到窗口尺寸 \(e.Width) × \(e.Height)" : "对端未确认，请检查双方选择和网络访问规则"
            }
        case "size":
            let size = Viewport(e.Width,e.Height)
            let now = ProcessInfo.processInfo.systemUptime
            guard role.wire == "receive", connected, selected == e.ID, size.valid, now - lastResize >= 1, !sampling else {
                if selected == e.ID { write(phase:"end",request:e.Request) }
                return
            }
            lastResize = now
            sampling = true
            let version = generation
            worker.async {
                var measured: Viewport?
                let result = VirtualResize.apply(size, in:self.dir, attempts:&self.attempts, resolved:{ measured = $0 }) {
                    DispatchQueue.main.sync {
                        guard self.enabled, self.connected, self.generation == version,
                              self.role.wire == "receive", self.selected == e.ID else { return false }
                        self.write(phase:"begin",request:e.Request)
                        return true
                    }
                }
                let confirmed = measured
                DispatchQueue.main.async {
                    if self.selected == e.ID {
                        let valid = version == self.generation && self.connected && self.role.wire == "receive"
                        self.write(valid ? confirmed : nil, phase:"end",request:e.Request)
                    }
                    self.sampling = false
                    if version == self.generation && self.connected { self.activity = result }
                }
            }
        default: break
        }
    }
}

struct SyncSettings: View {
    @ObservedObject var sync: TailSync
    @State private var preview = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "rectangle.connected.to.line.below").foregroundStyle(.tint).font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("同步窗口分辨率").font(.title3.bold())
                    Text("内置 Tailscale · \(sync.state)").foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("启用同步",isOn: Binding(get:{sync.enabled},set:{ $0 ? sync.start() : sync.stop() }))
                    .labelsHidden().toggleStyle(.switch).disabled(sync.stopping)
            }
            Divider()
            LabeledContent("自动识别") {
                Text(sync.enabled ? sync.role.title : "启用后根据 UU 连接方向切换")
                    .foregroundStyle(.secondary)
            }
            Text(sync.role == .unavailable ? "本机已被控制。调整虚拟屏需要先安装并配置显示器后台。" : "控制其他电脑时发送窗口宽高。本机被控时，仅在虚拟屏单独在线后调整分辨率。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            LabeledContent {
                Toggle("自动贴合画面", isOn:$sync.autoFit).labelsHidden().toggleStyle(.switch)
            } label: {
                Label("自动贴合画面",systemImage:"aspectratio")
                Text("松手后微调普通窗口。请在 UU 窗口设置中选「自适应」。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Label("星际穿梭过渡",systemImage:"sparkles")
                Spacer()
                Button("预览") { preview.toggle() }
                    .popover(isPresented:$preview) {
                        FlightPreview().frame(width:420,height:236)
                            .task {
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                if !Task.isCancelled { preview = false }
                            }
                    }
                Toggle("星际穿梭过渡",isOn:$sync.effect).labelsHidden().toggleStyle(.switch)
            }
            LabeledContent("本机节点") { Text(sync.node).font(.body.monospaced()).textSelection(.enabled) }
            if let login = sync.login {
                Button("用浏览器登录 Tailscale…") { NSWorkspace.shared.open(login) }.buttonStyle(.borderedProminent)
            }
            if sync.enabled {
                Picker("配对设备",selection: Binding(get:{sync.selected},set:{sync.select($0)})) {
                    Text("不连接设备").tag("")
                    if !sync.selected.isEmpty && !sync.peers.contains(where: { $0.id == sync.selected }) {
                        Text("等待上次配对的设备").tag(sync.selected)
                    }
                    ForEach(sync.peers) { item in
                        Text("\(item.Name) · \(item.Online ? "在线" : "离线")").tag(item.id)
                    }
                }
                if sync.needsPermission {
                    Button("允许读取 UU 窗口尺寸…") { sync.authorize() }
                    Text("请在系统辅助功能中允许「UU 屏幕助手」。").font(.caption)
                }
                if !sync.activity.isEmpty { Text(sync.activity).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true) }
            }
            Text("两端登录同一 Tailscale 网络，核对节点名并互选。关闭同步会断开内置节点，保留登录。退出助手后同步停止。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if sync.enabled && sync.login == nil {
                Button("退出 Tailscale 登录", role: .destructive) { sync.logout() }
            }
        }.padding(22).frame(width:500,alignment:.leading)
    }
}
