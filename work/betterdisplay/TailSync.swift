import SwiftUI
import AppKit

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
    private var bridgeRetries = 0
    private var input: FileHandle?
    private var timer: Timer?
    private var guardIPhoneTimer: Timer?
    private let flight = FlightOverlay()
    private var pendingViewport: Viewport?
    private var serial: UInt64 = 0
    private var latestMode: UInt64?
    private var attempts = VirtualResize.Attempts()
    private var activeIPhoneProfile: IPhoneDisplayProfile?
    private var iPhoneAppliedStamp: Date?
    private var iPhoneAppliedViewport: Viewport?
    private var lastIPhoneAttemptAt = -Double.infinity
    private var standaloneProbe = StandaloneVirtualProbe()
    private var standaloneTarget: DisplaySettings?
    private var standaloneSessionStamp: Date?
    private let builtInVirtualDisplay = BuiltInVirtualDisplay()
    private var builtInAttemptedAt = -Double.infinity
    private var builtInIdleTicks = 0
    private var builtInSessionStamp: Date?
    @Published private(set) var unavailableHint = ""
    @Published private(set) var builtInVirtualActive = false
    @Published private(set) var hasBetterDisplay = VirtualModes.isBetterDisplayInstalled
    @Published var builtInVirtual = UserDefaults.standard.object(forKey: "tail.builtInVirtual") as? Bool ?? true {
        didSet {
            defaults.set(builtInVirtual, forKey: "tail.builtInVirtual")
            if !builtInVirtual {
                worker.async {
                    self.builtInVirtualDisplay.deactivate()
                    self.builtInAttemptedAt = -Double.infinity
                    self.builtInIdleTicks = 0
                    DispatchQueue.main.async {
                        self.builtInVirtualActive = self.builtInVirtualDisplay.isActive
                    }
                }
            }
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
    private var missedViewportTicks = 0
    private var controllerGrace = ControllerGrace()
    private var everTrusted = false
    private var lastResize = -Double.infinity
    private var generation = 0 {
        didSet { pendingViewport = nil; latestMode = nil }
    }
    private var enabledKey: String { "tail.enabled" }
    let node: String
    let standalone: Bool
    private let dir: URL

    @Published private(set) var enabled = false
    @Published private(set) var role = SyncRole.idle
    private var probing = false
    private let reader = ReaderClient()
    @Published private(set) var readerState = ReaderState.notInstalled
    @Published private(set) var readerOutdated = false
    @Published private(set) var skippedReaderVersion = UserDefaults.standard.integer(forKey: "reader.skippedVersion")
    var suggestsReaderUpdate: Bool { readerOutdated && skippedReaderVersion < ReaderFiles.currentReaderVersion }
    @Published private(set) var detectedWindows: [String] = []
    func shutdown() {
        guardIPhoneTimer?.invalidate(); guardIPhoneTimer = nil
        reader.stop()
        builtInVirtualDisplay.shutdown()
    }
    private var sending: Bool { role == .send }
    @Published private(set) var selected: String
    @Published private(set) var peerNames: [String: String]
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
        peerNames = defaults.dictionary(forKey: "tail.peerNames") as? [String: String] ?? [:]
        node = defaults.string(forKey: "tail.node") ?? "uu-screen-" + UUID().uuidString.lowercased().prefix(8)
        defaults.set(node, forKey: "tail.node")
        if defaults.bool(forKey: enabledKey) && !CommandLine.arguments.contains("--verify-sync") {
            start()
        } else {
            startGuardIPhoneMonitorIfNeeded()
        }
    }

    private func startGuardIPhoneMonitorIfNeeded() {
        guard !enabled, !standalone, !CommandLine.arguments.contains("--verify-sync") else { return }
        guard guardIPhoneTimer == nil else { return }
        guardIPhoneTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.pollGuardIPhone()
        }
        pollGuardIPhone()
    }

    private func stopGuardIPhoneMonitor() {
        guardIPhoneTimer?.invalidate()
        guardIPhoneTimer = nil
    }

    private func pollGuardIPhone() {
        guard !enabled, !standalone, !sampling, !probing else { return }
        worker.async {
            let status = VirtualResize.direction(self.dir)
            let guardActive = VirtualResize.active(self.dir)
            let profile: IPhoneDisplayProfile? = (guardActive && status?.controllers == 1)
                ? IPhoneDisplayProfile.match(in: status?.controllerNames ?? [])
                : nil
            DispatchQueue.main.async {
                guard !self.enabled else { return }
                self.activeIPhoneProfile = profile
                if let profile {
                    self.maybeApplyIPhoneProfile(profile)
                } else if !guardActive {
                    self.iPhoneAppliedStamp = nil
                    self.iPhoneAppliedViewport = nil
                }
            }
        }
    }

    private func makeStandaloneInboundCheck() -> (_ allowTransientUnknown: Bool) -> Bool {
        let sampleURL = ReaderFiles.directory.appendingPathComponent("sample.json")
        return { [weak self] allowTransientUnknown in
            guard let self else { return false }
            let session = self.reader.currentSession
            let sample = ReaderFiles.load(ReaderFiles.Sample.self, from: sampleURL)
            return VirtualResize.evaluateStandaloneInbound(
                sample: sample,
                session: session,
                now: Date().timeIntervalSince1970,
                allowTransientUnknown: allowTransientUnknown,
                hasDisplayAssertion: { VirtualResize.uuInboundDisplayAssertion() }
            )
        }
    }

    private func currentReceiveAuthority() -> (authority: VirtualResize.Authority, sessionStamp: Date)? {
        let standaloneInbound = makeStandaloneInboundCheck()
        if let snap = builtInVirtualDisplay.snapshot {
            let stamp = builtInSessionStamp ?? Date()
            return (
                .builtInVirtual(
                    manager: builtInVirtualDisplay,
                    snapshot: snap,
                    sessionStamp: stamp,
                    guardDir: standalone ? nil : dir,
                    isInbound: standalone ? standaloneInbound : { _ in VirtualResize.active(self.dir) }
                ),
                stamp
            )
        }
        if standalone {
            guard let target = standaloneTarget, let stamp = standaloneSessionStamp else { return nil }
            return (.standaloneVirtual(settings: target, sessionStamp: stamp, isInbound: standaloneInbound), stamp)
        }
        guard let stamp = try? dir.appendingPathComponent("session.json")
            .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return (.guardService, stamp)
    }

    private func maybeApplyIPhoneProfile(_ profile: IPhoneDisplayProfile) {
        guard !sampling else { return }
        if enabled && role.wire != "receive" { return }
        guard let resolved = currentReceiveAuthority() else { return }
        if iPhoneAppliedStamp == resolved.sessionStamp && iPhoneAppliedViewport == profile.viewport {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastIPhoneAttemptAt >= 3 else { return }
        lastIPhoneAttemptAt = now
        sampling = true
        let version = generation
        let syncEnabled = enabled
        let authority = resolved.authority
        let sessionStamp = resolved.sessionStamp
        worker.async {
            var measured: Viewport?
            let result = VirtualResize.apply(
                profile.viewport,
                in: self.dir,
                attempts: &self.attempts,
                authority: authority,
                sourceLabel: "已识别 \(profile.model)",
                resolved: { measured = $0 }
            )
            let confirmed = measured
            DispatchQueue.main.async {
                self.sampling = false
                if confirmed != nil {
                    self.iPhoneAppliedStamp = sessionStamp
                    self.iPhoneAppliedViewport = profile.viewport
                }
                if syncEnabled && version == self.generation && self.role.wire == "receive" {
                    self.activity = result
                }
            }
        }
    }
    var connected: Bool { selected != "" && peers.contains { $0.id == selected && $0.Online } }
    var selectedPeerName: String { peerName(for: selected) }
    func peerName(for id: String) -> String {
        guard !id.isEmpty else { return "" }
        return peerNames[id] ?? ""
    }
    func setPeerName(_ name: String, for id: String) {
        guard !id.isEmpty else { return }
        let clamped = name.count <= 120 ? name : String(name.prefix(120))
        let previous = UUViewerMatcher.normalize(peerNames[id] ?? "")
        let normalized = UUViewerMatcher.normalize(clamped)
        if normalized.isEmpty {
            peerNames.removeValue(forKey: id)
        } else {
            peerNames[id] = clamped
        }
        defaults.set(peerNames, forKey: "tail.peerNames")
        if id == selected && previous != normalized {
            flight.cancel()
            generation += 1
            activity = ""
            filter = ViewportFilter()
        }
    }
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
        guard enabled else { return }
        reader.setUp()
        readerState = reader.state
    }
    func openAccessibilitySettings() { reader.openSettings() }
    func revealReader() { reader.reveal() }
    func skipReaderUpdate() {
        skippedReaderVersion = ReaderFiles.currentReaderVersion
        defaults.set(skippedReaderVersion, forKey: "reader.skippedVersion")
    }
    func upgradeReader() {
        guard enabled else { return }
        flight.cancel()
        generation += 1
        readerOutdated = false
        detectedWindows = []
        activity = ""
        filter = ViewportFilter()
        reader.upgrade()
        readerState = reader.state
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
        bridgeRetries = 0
        flight.cancel()
        defaults.set(false, forKey: enabledKey)
        enabled = false
        stopping = process != nil
        generation += 1
        timer?.invalidate(); timer = nil
        try? input?.close(); input = nil
        login = nil; peers = []; activity = ""; state = "未启用"
        reader.stop()
        readerOutdated = false
        detectedWindows = []
        needsPermission = false; role = .idle
        standaloneTarget = nil
        standaloneSessionStamp = nil
        builtInSessionStamp = nil
        builtInVirtualActive = false
        activeIPhoneProfile = nil
        iPhoneAppliedStamp = nil
        iPhoneAppliedViewport = nil
        lastIPhoneAttemptAt = -Double.infinity
        unavailableHint = ""
        controllerGrace.reset()
        everTrusted = false
        worker.async {
            self.standaloneProbe.reset()
            self.builtInVirtualDisplay.deactivate()
            self.builtInAttemptedAt = -Double.infinity
            self.builtInIdleTicks = 0
        }
        startGuardIPhoneMonitorIfNeeded()
        if let child = process {
            DispatchQueue.main.asyncAfter(deadline: .now()+5) {
                if child.isRunning { child.terminate() }
            }
        }
    }
    func start() {
        guard process == nil, !stopping, launchBridge() else { return }
        stopGuardIPhoneMonitor()
        defaults.set(true, forKey: enabledKey)
        enabled = true; state = "正在连接…"
        reader.start()
        readerState = reader.state
        filter = ViewportFilter()
        write()
        sample()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.sample() }
    }
    private func launchBridge() -> Bool {
        let child = Process(), up = Pipe(), down = Pipe()
        child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailBridge")
        child.arguments = ["auto", node]
        child.standardInput = up
        child.standardOutput = down
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { state = "无法启动内置模块，请检查应用是否完整"; return false }
        process = child; input = up.fileHandleForWriting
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
                    if child.terminationStatus == 4 && self.bridgeRetries < 8 {
                        self.retryBridge()
                        return
                    }
                    self.stop()
                    self.state = child.terminationStatus == 4 ? "另一份助手正在使用本机节点" : "连接模块已退出，请重试"
                }
            }
        }
        return true
    }
    // Right after an update the previous assistant's bridge may still hold the node for a few
    // seconds. Wait for it instead of switching sync off.
    private func retryBridge() {
        bridgeRetries += 1
        try? input?.close(); input = nil
        state = "正在等待上一个助手退出…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.enabled, self.process == nil else { return }
            if self.launchBridge() { self.write() } else {
                self.stop()
                self.state = "无法启动内置模块，请检查应用是否完整"
            }
        }
    }
    private func sample() {
        guard enabled else { return }
        let report = reader.read()
        if readerState != reader.state { readerState = reader.state }
        guard !probing else { return }
        probing = true
        let version = generation
        let paired = connected
        let targetName = selectedPeerName
        let previousTarget = standaloneTarget
        let useBuiltIn = builtInVirtual
        let wasTrusted = everTrusted
        worker.async {
            let trusted = report?.trusted == true
            let explicitUntrusted = report != nil && report?.trusted == false
            let trustedOrRecent = trusted || (wasTrusted && report == nil)
            let now = ProcessInfo.processInfo.systemUptime
            let status = VirtualResize.direction(self.dir)
            let rawIncoming = status?.controllers ?? report?.controllers
            // When the controlled Mac's UU window is closed/hidden or AX stalls briefly,
            // UURemoteServer still holds PreventUserIdleDisplaySleep ("UURemote Disable Display Sleep").
            // Require trusted AX (or brief nil gap after being trusted) so untrusted sessions never bypass
            // multi-controller checks, and let explicit AX counts (0 or >1) always take precedence.
            let assertionInbound = self.standalone && trustedOrRecent && rawIncoming == nil && VirtualResize.uuInboundDisplayAssertion()
            let incoming = rawIncoming ?? (assertionInbound ? 1 : nil)
            let snapshot = FileManager.default.fileExists(atPath:self.dir.appendingPathComponent("session.json").path)
            let guardActive = VirtualResize.active(self.dir)
            let detectedNames = (trusted ? report?.windows : nil).map(UUViewerMatcher.uniqueNames(in:)) ?? []
            let outdated = trusted && report != nil && (report?.windows == nil || (report?.readerVersion ?? 1) < ReaderFiles.currentReaderVersion)
            let resolution: UUViewerMatcher.Resolution = {
                guard trusted, !snapshot, let report else { return .none }
                return UUViewerMatcher.resolve(sample: report, targetName: targetName)
            }()
            let viewport: Viewport? = {
                if case .matched(let w, let h, _) = resolution { return Viewport(w, h) }
                return nil
            }()
            let hasRemoteWindow = viewport != nil || !detectedNames.isEmpty

            let installed: Bool
            let active: Bool
            let betterDisplayInstalled = VirtualModes.isBetterDisplayInstalled
            var resolvedTarget: DisplaySettings? = nil
            var hint = ""
            if !self.standalone {
                // Guard daemon + BetterDisplay manages virtual & physical displays.
                installed = true
                active = guardActive
                if self.builtInVirtualDisplay.isActive {
                    self.builtInVirtualDisplay.deactivate()
                }
                self.builtInAttemptedAt = -Double.infinity
                self.builtInIdleTicks = 0
            } else if incoming == 1 && (trusted || assertionInbound) {
                self.builtInIdleTicks = 0
                if betterDisplayInstalled {
                    // BetterDisplay is installed: always use BetterDisplay, never hijack or create CGVirtualDisplay.
                    if self.builtInVirtualDisplay.isActive {
                        self.builtInVirtualDisplay.deactivate()
                    }
                    self.builtInAttemptedAt = -Double.infinity
                    switch self.standaloneProbe.detect(now: now) {
                    case .matched(let settings):
                        installed = true
                        active = true
                        resolvedTarget = settings
                    case .multipleDisplays:
                        installed = false
                        active = false
                        hint = "本机已被控制。检测到多块显示器在线；仅 BetterDisplay 虚拟屏单独在线时会自动同步分辨率，如需自动断开实体屏请安装显示器后台。"
                    case .notVirtual, .betterDisplayMissing:
                        installed = false
                        active = false
                        hint = "本机已被控制。当前主屏不是 BetterDisplay 虚拟屏；请切换到 BetterDisplay 虚拟屏，或安装并配置显示器后台。"
                    }
                } else {
                    // No BetterDisplay installed: use built-in CGVirtualDisplay.
                    let online = BuiltInVirtualDisplay.onlineDisplays()
                    if useBuiltIn, let snap = self.builtInVirtualDisplay.snapshot, online.contains(snap.displayID) {
                        installed = true
                        active = true
                    } else if useBuiltIn && BuiltInVirtualDisplay.isSupported {
                        if self.builtInVirtualDisplay.snapshot != nil {
                            // Previous virtual display went offline (e.g. sleep/wake); clear stale handle and recover.
                            self.builtInVirtualDisplay.deactivate()
                            self.builtInAttemptedAt = -Double.infinity
                        }
                        if now - self.builtInAttemptedAt >= 15 {
                            self.builtInAttemptedAt = now
                            _ = self.builtInVirtualDisplay.activateStandalone(allowPhysicalCoexist: true)
                        }
                        if let snap = self.builtInVirtualDisplay.snapshot,
                           BuiltInVirtualDisplay.onlineDisplays().contains(snap.displayID) {
                            installed = true
                            active = true
                        } else {
                            installed = false
                            active = false
                            hint = "本机已被控制，但无法创建内置虚拟屏。请检查系统显示状态，或安装 BetterDisplay 虚拟屏。"
                        }
                    } else {
                        if self.builtInVirtualDisplay.isActive {
                            self.builtInVirtualDisplay.deactivate()
                        }
                        installed = false
                        active = false
                        hint = "本机已被控制。当前未安装 BetterDisplay，可开启下方「内置虚拟屏」自动同步分辨率。"
                    }
                }
            } else {
                installed = false
                active = false
                if self.builtInVirtualDisplay.isActive {
                    let transientUnknown = !explicitUntrusted && rawIncoming == nil && !hasRemoteWindow && !betterDisplayInstalled
                    if transientUnknown && self.builtInIdleTicks < 10 {
                        self.builtInIdleTicks += 1
                    } else {
                        self.builtInVirtualDisplay.deactivate()
                        self.builtInIdleTicks = 0
                        self.builtInAttemptedAt = -Double.infinity
                    }
                } else {
                    self.builtInIdleTicks = 0
                    self.builtInAttemptedAt = -Double.infinity
                }
            }

            let builtInSnap = self.builtInVirtualDisplay.snapshot
            let controllerNames: [String] = {
                if let names = status?.controllerNames, !names.isEmpty { return names }
                if trusted, let names = report?.controllerNames, !names.isEmpty { return names }
                return []
            }()
            let iPhoneProfile: IPhoneDisplayProfile? = (incoming == 1 && active)
                ? IPhoneDisplayProfile.match(in: controllerNames)
                : nil
            let rawOutbound = status?.outbound ?? report?.outbound
            let rawNext = SyncRole.resolve(incoming: incoming,
                outgoing: hasRemoteWindow || rawOutbound == true,
                pending: snapshot || status?.phase == "connecting" || status?.phase == "restoring",
                active: active, installed: installed)
            DispatchQueue.main.async {
                self.probing = false
                guard version == self.generation, self.enabled else { return }
                if trusted {
                    self.everTrusted = true
                } else if explicitUntrusted {
                    self.everTrusted = false
                }
                // Avoid briefly flashing "等待 UU 连接" or cancelling StarFlight when WindowReader
                // misses a single sample tick; explicit disconnect or revoked permission transitions immediately.
                let grace = self.controllerGrace.step(
                    current: self.role,
                    rawNext: rawNext,
                    rawOutbound: rawOutbound,
                    rawIncoming: rawIncoming,
                    explicitUntrusted: explicitUntrusted
                )
                let next = grace.role
                if self.detectedWindows != detectedNames { self.detectedWindows = detectedNames }
                if self.readerOutdated != outdated { self.readerOutdated = outdated }
                if self.unavailableHint != hint { self.unavailableHint = hint }
                if self.hasBetterDisplay != betterDisplayInstalled { self.hasBetterDisplay = betterDisplayInstalled }
                let builtInNow = builtInSnap != nil
                if self.builtInVirtualActive != builtInNow { self.builtInVirtualActive = builtInNow }
                self.standaloneTarget = resolvedTarget
                if next.wire == "receive" && (self.role.wire != "receive" || resolvedTarget != previousTarget) {
                    self.standaloneSessionStamp = Date()
                } else if next.wire != "receive" {
                    self.standaloneSessionStamp = nil
                }
                if builtInNow {
                    if self.builtInSessionStamp == nil { self.builtInSessionStamp = Date() }
                } else {
                    self.builtInSessionStamp = nil
                }
                if !grace.inGrace {
                    self.needsPermission = self.readerState.needsAttention && !assertionInbound && (next == .send || next == .idle)
                    if !trusted && !assertionInbound {
                        self.pendingViewport = nil
                        self.filter = ViewportFilter()
                        self.flight.cancel()
                    }
                }
                if next != self.role {
                    self.flight.cancel()
                    self.role = next
                    self.filter = ViewportFilter()
                    self.activity = ""
                    self.generation += 1
                    self.write()
                }
                self.activeIPhoneProfile = iPhoneProfile
                if let iPhoneProfile, self.role.wire == "receive" {
                    self.maybeApplyIPhoneProfile(iPhoneProfile)
                } else if self.role.wire != "receive" {
                    self.iPhoneAppliedStamp = nil
                    self.iPhoneAppliedViewport = nil
                }
                guard paired, self.connected, self.sending, trusted else { return }
                if self.effect && viewport != nil { self.worker.async { _ = StarRenderer.shared } }
                if viewport == nil {
                    self.missedViewportTicks += 1
                    if self.missedViewportTicks >= 2 {
                        self.flight.cancel()
                        self.pendingViewport = nil
                    }
                    switch resolution {
                    case .none:
                        self.activity = "等待一个可识别的 UU 远控窗口"
                    case .missingTarget(let target, let available):
                        if available.isEmpty {
                            self.activity = "等待「\(target)」的 UU 远控窗口"
                        } else {
                            self.activity = "未找到「\(target)」的 UU 远控窗口（当前打开：\(available.joined(separator: "、"))）"
                        }
                    case .ambiguousTarget(let target, let count):
                        self.activity = "检测到 \(count) 个「\(target)」远控窗口，请仅保留一个"
                    case .ambiguousMultiple(let available):
                        let list = available.isEmpty ? "" : "（\(available.joined(separator: "、"))）"
                        self.activity = "检测到多个 UU 远控窗口\(list)，请在上方设置配对设备的 UU 名称"
                    case .legacyNeedsUpgrade(let target):
                        self.activity = "需要更新「UU 窗口读取器」才能按名称匹配「\(target)」"
                    case .matched:
                        break
                    }
                } else {
                    self.missedViewportTicks = 0
                }
                let dragging = NSEvent.pressedMouseButtons & 1 != 0
                if let viewport, viewport != self.pendingViewport {
                    self.pendingViewport = nil
                    if self.flight.showing { self.flight.cancel() }
                }
                if let size = self.filter.update(viewport, at: now, dragging:dragging) {
                    self.serial &+= 1
                    self.pendingViewport = size
                    self.write(size,request:self.serial)
                }
            }
        }
    }
    private func handle(_ e: BridgeEvent) {
        switch e.Kind {
        case "status":
            bridgeRetries = 0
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
            if effect && sending && connected && e.ID == selected && e.Request == serial && size == pendingViewport {
                flight.show(size)
            }
        case "end":
            if e.ID == selected { flight.finish() }
        case "mode":
            guard sending, connected, selected == e.ID, e.Request == serial,
                  let viewport = pendingViewport, viewport == Viewport(e.Width,e.Height),
                  let w = e.ModeWidth, let h = e.ModeHeight else { return }
            let mode = Viewport(w,h)
            guard mode.valid else { return }
            latestMode = serial
            activity = "窗口 \(viewport.label) → 虚拟屏 \(mode.label)" + (mode == viewport ? "（精确）" : "（近似）")
        case "sent", "failed":
            if sending && connected && e.ID == selected && e.Request == serial && latestMode != serial {
                activity = e.Kind == "sent" ? "对端已收到窗口尺寸 \(e.Width) × \(e.Height)" : "对端未确认，请检查双方选择和网络访问规则"
            }
        case "size":
            let size = Viewport(e.Width,e.Height)
            let now = ProcessInfo.processInfo.systemUptime
            guard role.wire == "receive", activeIPhoneProfile == nil, connected, selected == e.ID, size.valid, now - lastResize >= 1, !sampling else {
                if selected == e.ID { write(phase:"end",request:e.Request) }
                return
            }
            guard let resolvedAuthority = currentReceiveAuthority() else {
                if selected == e.ID { write(phase:"end",request:e.Request) }
                return
            }
            let authority = resolvedAuthority.authority
            lastResize = now
            let received = Date().formatted(date:.omitted, time:.standard)
            sampling = true
            let version = generation
            worker.async {
                var measured: Viewport?
                let result = VirtualResize.apply(size, in:self.dir, attempts:&self.attempts, authority: authority, resolved:{ measured = $0 }) {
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
                    if version == self.generation && self.connected { self.activity = "\(result) · \(received) 收到" }
                }
            }
        default: break
        }
    }
}

struct SyncSettings: View {
    @ObservedObject var sync: TailSync
    var embedded: Bool = false
    var onCheckUpdates: (() -> Void)? = nil

    @State private var preview = false
    @State private var replayToken = 0
    @State private var confirmLogout = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stateColor: Color {
        if !sync.enabled { return .secondary }
        if sync.connected { return .green }
        if sync.login != nil || sync.state.contains("等待") || sync.state.contains("离线") || sync.state.contains("失败") || sync.state.contains("退出") || sync.state.contains("另一份") {
            return .orange
        }
        return .accentColor
    }

    private var roleAppearance: (icon: String, color: Color) {
        switch sync.role {
        case .idle: return ("clock", .secondary)
        case .send: return ("arrow.up.right.circle.fill", .accentColor)
        case .receive: return ("arrow.down.left.circle.fill", .green)
        case .mixed: return ("arrow.left.arrow.right.circle.fill", .accentColor)
        case .pending: return ("arrow.triangle.2.circlepath", .orange)
        case .unavailable, .multiple: return ("exclamationmark.triangle.fill", .orange)
        }
    }

    private var onlinePeerCount: Int {
        sync.peers.filter(\.Online).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            masterHeaderCard

            if let login = sync.login {
                loginActionCard(url: login)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if sync.enabled {
                readerSection
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            pairingAndRoleCard

            optionsCard

            footerAndAccountSection

            if !embedded, let onCheckUpdates {
                AppFooterView(onCheckUpdates: onCheckUpdates)
            }
        }
        .padding(embedded ? 0 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: sync.enabled)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: sync.login != nil)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: sync.needsPermission)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: sync.suggestsReaderUpdate)
        .confirmationDialog("退出 Tailscale 登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                sync.logout()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除当前配对设备并断开内置网络，下次使用时需重新在浏览器授权登录。")
        }
    }

    private var masterHeaderCard: some View {
        HStack(alignment: .center, spacing: 13) {
            IconBadge(
                systemName: "rectangle.connected.to.line.below",
                color: stateColor,
                size: 42,
                iconSize: 19
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("同步窗口分辨率")
                        .font(.system(size: 17, weight: .semibold))
                    StatusPill(text: sync.state, color: stateColor, showDot: sync.enabled)
                }
                Text("内置 Tailscale · 自动识别控制端与被控端")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if sync.stopping {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            }
            Toggle("启用同步", isOn: Binding(get: { sync.enabled }, set: { $0 ? sync.start() : sync.stop() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.accentColor)
                .disabled(sync.stopping)
        }
        .panelCard(padding: 16, tint: sync.enabled ? stateColor : nil)
    }

    private func loginActionCard(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                IconBadge(systemName: "person.badge.key.fill", color: .orange, size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 3) {
                    Text("需要登录 Tailscale 网络")
                        .font(.subheadline.weight(.semibold))
                    Text("在浏览器完成授权后，两台登录同一网络的 Mac 会自动出现在下方配对列表中。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("用浏览器登录 Tailscale…", systemImage: "safari")
                }
                .buttonStyle(.borderedProminent)

                CopyValueButton(value: url.absoluteString, label: "复制登录链接", copiedLabel: "已复制链接")
                Spacer(minLength: 0)
            }
        }
        .panelCard(padding: 14, tint: .orange)
    }

    private var pairingAndRoleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 本机节点
            HStack(alignment: .center, spacing: 10) {
                Label("本机节点", systemImage: "desktopcomputer")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(sync.node)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                CopyValueButton(value: sync.node)
            }

            if sync.enabled {
                Divider().opacity(0.6)

                // 配对设备
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Label("配对设备", systemImage: "laptopcomputer.and.iphone")
                            .font(.subheadline.weight(.medium))
                        if sync.login == nil {
                            Text(onlinePeerCount > 0 ? "\(onlinePeerCount) 台在线" : "暂无在线设备")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(onlinePeerCount > 0 ? Color.green : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background((onlinePeerCount > 0 ? Color.green : Color.secondary).opacity(0.10), in: Capsule())
                        }
                        Spacer(minLength: 8)
                        Picker("配对设备", selection: Binding(get: { sync.selected }, set: { sync.select($0) })) {
                            Text("不连接设备").tag("")
                            if !sync.selected.isEmpty && !sync.peers.contains(where: { $0.id == sync.selected }) {
                                Text("等待上次配对的设备").tag(sync.selected)
                            }
                            ForEach(sync.peers) { item in
                                let alias = UUViewerMatcher.normalize(sync.peerName(for: item.id))
                                let display = alias.isEmpty ? item.Name : "\(alias) (\(item.Name))"
                                Text("\(display) · \(item.Online ? "在线" : "离线")").tag(item.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }

                    if !sync.selected.isEmpty {
                        DeviceNameEditor(sync: sync, peer: sync.selected)
                            .id(sync.selected)
                    }

                    if sync.peers.isEmpty && sync.login == nil {
                        Text("同一 Tailscale 网络下暂未发现其他设备，请确认另一台 Mac 已开启窗口同步。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !sync.selected.isEmpty && !sync.connected && sync.login == nil {
                        Text("正在等待所选设备上线，请确认对端已开启同步并互选本机节点。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider().opacity(0.6)

                // 自动识别角色与实时遥测
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Label("自动识别", systemImage: "wand.and.stars")
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        StatusPill(
                            text: sync.role.title,
                            color: roleAppearance.color,
                            systemImage: roleAppearance.icon,
                            showDot: false
                        )
                    }

                    Text(
                        sync.role == .unavailable
                            ? (sync.unavailableHint.isEmpty
                                ? "本机已被控制。需要 BetterDisplay 虚拟屏单独在线，或安装并配置显示器后台。"
                                : sync.unavailableHint)
                            : "松开鼠标后，仅调整被控端虚拟屏分辨率，保留控制端 UU 窗口的大小与位置。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    if sync.readerState == .ready || sync.readerState == .connecting {
                        readerStatusRow
                    }

                    if !sync.activity.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(sync.activity)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            } else {
                Divider().opacity(0.6)
                Text("启用后将根据 UU 连接方向自动切换控制端与被控端。松开鼠标后仅调整被控端虚拟屏分辨率，保留控制端窗口大小与位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .panelCard(padding: 14)
    }

    private var readerStatusRow: some View {
        let ready = sync.readerState == .ready
        return HStack(spacing: 6) {
            if ready {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(ready ? "窗口读取器已授权" : "正在连接窗口读取器…")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var readerSection: some View {
        if sync.needsPermission {
            switch sync.readerState {
            case .needsGrant:
                noticeCard(
                    icon: "hand.raised.fill",
                    title: "允许「UU 窗口读取器」使用辅助功能",
                    message: "在系统设置的「辅助功能」列表中打开「UU 窗口读取器」，这里会自动继续。列表里没有它时，在访达中找到它并拖进列表。"
                ) {
                    Button("打开系统设置") { sync.openAccessibilitySettings() }
                        .buttonStyle(.borderedProminent)
                    Button("在访达中显示") { sync.revealReader() }
                        .buttonStyle(.bordered)
                }
            case .failed(let message, let reinstall):
                noticeCard(icon: "exclamationmark.triangle.fill", title: "窗口读取器未运行", message: message) {
                    if reinstall {
                        Button("重新安装读取器") { sync.upgradeReader() }
                            .buttonStyle(.borderedProminent)
                        Button("在访达中显示") { sync.revealReader() }
                            .buttonStyle(.bordered)
                    } else {
                        Button("立即重试") { sync.authorize() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            default:
                noticeCard(
                    icon: "macwindow",
                    title: "启用窗口读取器",
                    message: sync.standalone
                        ? "用来读取 UU 远控窗口的大小，并识别本机是在控制还是被控。启用后需在系统设置中允许辅助功能。"
                        : "控制其他电脑时，用来读取 UU 远控窗口的大小。启用后需在系统设置中允许辅助功能。"
                ) {
                    Button("启用读取器") { sync.authorize() }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else if sync.suggestsReaderUpdate {
            noticeCard(
                icon: "arrow.triangle.2.circlepath",
                color: .accentColor,
                title: "窗口读取器有新版本",
                message: "新版改进了全屏窗口、多窗口和 iPhone 型号的识别。更新后需要重新允许一次辅助功能；暂不更新可继续使用现有版本。"
            ) {
                Button("更新读取器") { sync.upgradeReader() }
                    .buttonStyle(.borderedProminent)
                Button("暂不更新") { sync.skipReaderUpdate() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func noticeCard<Actions: View>(
        icon: String,
        color: Color = .orange,
        title: String,
        message: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge(systemName: icon, color: color, size: 34, iconSize: 15)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8, content: actions)
                    .controlSize(.small)
                    .padding(.top, 6)
            }
        }
        .panelCard(padding: 14, tint: color)
    }

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sync.standalone && !sync.hasBetterDisplay {
                builtInVirtualRow
                Divider().opacity(0.6)
            }
            starFlightRow
        }
        .panelCard(padding: 14)
    }

    private var builtInVirtualRow: some View {
        HStack(alignment: .center, spacing: 12) {
            IconBadge(
                systemName: "rectangle.on.rectangle",
                color: sync.builtInVirtualActive ? .green : (sync.builtInVirtual ? .accentColor : .secondary),
                size: 34,
                iconSize: 15
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("内置虚拟屏")
                        .font(.subheadline.weight(.medium))
                    if sync.builtInVirtualActive {
                        StatusPill(text: "运行中", color: .green, showDot: true)
                    }
                }
                Text("本机被控时使用虚拟屏匹配窗口大小，断开后恢复原来的屏幕")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("启用内置虚拟屏", isOn: $sync.builtInVirtual)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.accentColor)
        }
    }

    private var starFlightRow: some View {
        HStack(alignment: .center, spacing: 12) {
            IconBadge(
                systemName: "sparkles",
                color: sync.effect ? .accentColor : .secondary,
                size: 34,
                iconSize: 15
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("星际穿梭过渡")
                    .font(.subheadline.weight(.medium))
                Text("对方切换分辨率时，在远控画面上播放过渡动画")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("预览") {
                replayToken += 1
                preview.toggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .popover(isPresented: $preview) {
                VStack(spacing: 0) {
                    FlightPreview(replayToken: replayToken)
                        .frame(width: 420, height: 236)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding([.top, .horizontal], 10)

                    HStack(spacing: 10) {
                        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            Label("系统已开启减弱动态效果，实际切换将自动跳过", systemImage: "figure.walk.motion")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("星际穿梭 Metal 过渡预览")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            replayToken += 1
                        } label: {
                            Label("重播", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("关闭") {
                            preview = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                    }
                    .padding(10)
                }
                .frame(width: 440)
            }

            Toggle("星际穿梭过渡", isOn: $sync.effect)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.accentColor)
        }
    }

    private var footerAndAccountSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("两台 Mac 登录同一个 Tailscale 网络后，互相选择对方即可。关闭同步会保留登录，退出助手后同步停止。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if sync.enabled && sync.login == nil {
                HStack {
                    Button(role: .destructive) {
                        confirmLogout = true
                    } label: {
                        Label("退出 Tailscale 登录…", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 2)
    }
}

// Shows the saved name as text. A field exists only while the user is editing, so an already
// filled-in name never takes keyboard focus when the window opens.
struct DeviceNameEditor: View {
    @ObservedObject var sync: TailSync
    let peer: String

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var name: String { UUViewerMatcher.normalize(sync.peerName(for: peer)) }

    private func isCurrent(_ window: String) -> Bool {
        !name.isEmpty && window.localizedCaseInsensitiveCompare(name) == .orderedSame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("UU 设备名称")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if editing {
                    TextField("与 UU 远控窗口顶部显示的名称一致", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand(perform: cancel)
                        .onAppear { focused = true }
                        // Fires for every way of leaving the field. FocusState can miss AppKit resigns.
                        .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { _ in
                            commit()
                        }
                        .accessibilityLabel("UU 设备名称")
                    Button("完成", action: commit)
                } else {
                    Text(name.isEmpty ? "自动识别" : name)
                        .font(.callout.weight(name.isEmpty ? .regular : .medium))
                        .foregroundStyle(name.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                    if sync.detectedWindows.contains(where: isCurrent) {
                        StatusPill(text: "已匹配当前窗口", color: .green, systemImage: "checkmark.circle.fill", showDot: false)
                            .fixedSize()
                    }
                    Spacer(minLength: 4)
                    if !name.isEmpty {
                        Button("清除") { sync.setPeerName("", for: peer) }
                            .help("清除名称，改为自动识别")
                    }
                    Button(name.isEmpty ? "填写" : "编辑", action: beginEditing)
                }
            }
            .controlSize(.small)
            .frame(minHeight: 22)

            if !sync.detectedWindows.isEmpty {
                HStack(spacing: 6) {
                    Text("已打开的窗口")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sync.detectedWindows, id: \.self, content: windowChip)
                        }
                    }
                }
            }

            Text(name.isEmpty
                ? "只打开一个远控窗口时会自动识别。同时打开多个时，请选择或填写这台设备的名称。"
                : "只读取名称一致的 UU 远控窗口。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onDisappear(perform: commit)
    }

    private func windowChip(_ window: String) -> some View {
        let active = isCurrent(window)
        return Button {
            // End editing first so losing focus cannot write the draft over this choice.
            editing = false
            sync.setPeerName(window, for: peer)
        } label: {
            HStack(spacing: 4) {
                if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(window)
                    .font(.caption.weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((active ? Color.accentColor : Color.secondary).opacity(active ? 0.14 : 0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("将这台设备的名称设为「\(window)」")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func beginEditing() {
        draft = name
        editing = true
    }

    private func commit() {
        guard editing else { return }
        editing = false
        sync.setPeerName(UUViewerMatcher.normalize(draft), for: peer)
    }

    private func cancel() {
        editing = false
    }
}
