import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct Viewport: Equatable, Hashable, Codable {
    let width: Int
    let height: Int
    init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    var label: String { "\(width) × \(height)" }
    var valid: Bool { (640...8192).contains(width) && (360...8192).contains(height) }

    // Stay within a usable desktop range, preserving the requested aspect.
    var desktop: Viewport? {
        guard valid else { return nil }
        let low = max(1024.0 / Double(width), 640.0 / Double(height))
        let high = min(2560.0 / Double(width), 1600.0 / Double(height))
        guard low <= high else { return nil }
        let scale = min(high,max(1,low))
        return Viewport(Int((Double(width)*scale).rounded()),Int((Double(height)*scale).rounded()))
    }

    // Match the video area, never the outer UU window. Aspect mismatch causes
    // letterboxing, scale mismatch affects the apparent size of the remote UI.
    func best(in options: [Viewport], current: Viewport) -> Viewport? {
        guard valid else { return nil }
        let choices = options.filter { $0.width >= 1024 && $0.height >= 640 && $0.valid }
        if choices.contains(self) { return self }
        func score(_ v: Viewport) -> Double {
            let x = log(Double(v.width)/Double(width))
            let y = log(Double(v.height)/Double(height))
            return 5 * abs(x-y) + max(abs(x),abs(y))
        }
        guard let best = choices.min(by: { score($0) < score($1) }) else { return nil }
        if choices.contains(current), score(current) - score(best) < 0.025 { return current }
        return best
    }

}

struct ViewportFilter {
    private var last: Viewport?
    private var changed = 0.0
    private var sent = -Double.infinity
    private var delivered: Viewport?

    mutating func update(_ size: Viewport?, at now: Double, dragging: Bool = false) -> Viewport? {
        if dragging { last = nil; changed = now; return nil }
        if last != size { last = size; changed = now }
        guard let size, size.valid else { delivered = nil; return nil }
        guard now - changed >= 0.75, now - sent >= 1,
              delivered != size || now - sent >= 8 else { return nil }
        sent = now
        delivered = size
        return size
    }
}

enum UUWindow {
    private static func attr(_ e: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    static func direction() -> UUConnectionStatus {
        var status = UUConnectionStatus()
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first else { return status }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] else { return status }
        for window in windows {
            var texts: [String] = []
            var remaining = 1000
            func collect(_ el: AXUIElement, _ depth: Int) {
                guard depth < 18, remaining > 0 else { return }
                remaining -= 1
                if attr(el,kAXRoleAttribute) as? String == kAXStaticTextRole,
                   let t = attr(el,kAXValueAttribute) as? String { texts.append(t) }
                for child in attr(el,kAXChildrenAttribute) as? [AXUIElement] ?? [] { collect(child,depth+1) }
            }
            collect(window,0)
            status.observe(window: texts)
        }
        return status
    }

    static func viewport() -> Viewport? {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first,
              !app.isHidden else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var candidates: [Viewport] = []
        for w in windows {
            guard attr(w, kAXMinimizedAttribute) as? Bool != true,
                  let value = attr(w, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
                  let children = attr(w, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            var size = CGSize.zero
            guard AXValueGetValue(value as! AXValue, .cgSize, &size), size.width >= 640 else { continue }
            let full = attr(w, "AXFullScreen") as? Bool == true
            // The UU device list has a split group. Only the remote viewer has
            // a session timer and media controls in the top strip.
            let roles = children.map { attr($0, kAXRoleAttribute) as? String ?? "" }
            guard !roles.contains(kAXSplitGroupRole), roles.filter({ $0 == kAXImageRole }).count >= 2 else { continue }
            let timer = zip(children, roles).contains { item, role in
                guard role == kAXStaticTextRole, let text = attr(item, kAXValueAttribute) as? String else { return false }
                return text.range(of: #"^\d{1,3}:\d{2}:\d{2}$"#, options: .regularExpression) != nil
            }
            guard timer else { continue }
            let viewport = Viewport(Int(size.width), Int(size.height) - (full ? 0 : 40))
            if viewport.valid { candidates.append(viewport) }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

}

// BetterDisplay changes the display ID when it rebuilds a virtual screen.
// Only update a known, already-customized virtual screen under the guard lock.
enum VirtualModes {
    static func parse(_ raw: String) -> [Viewport]? {
        // BetterDisplay 5 returns two-element arrays, or three with a trailing
        // zero. Refuse any unknown format rather than dropping user settings.
        let text = raw.replacingOccurrences(of: "Optional(", with:"").replacingOccurrences(of:")",with:"")
        guard text.utf8.count < 8192, let data = text.data(using:.utf8),
              let rows = try? JSONDecoder().decode([[Int]].self,from:data), !rows.isEmpty,
              rows.allSatisfy({ ($0.count == 2 || ($0.count == 3 && $0[2] == 0)) &&
                  (1...16384).contains($0[0]) && (1...16384).contains($0[1]) }) else { return nil }
        return rows.map { Viewport($0[0],$0[1]) }
    }

    static func encode(_ modes: [Viewport]) -> String {
        modes.map { "\($0.width)x\($0.height)" }.joined(separator:",")
    }

    struct History: Codable {
        var list: [Viewport]
        var generated: [Viewport]
    }

    static func extending(_ list: [Viewport], with size: Viewport, current: Viewport,
                          history: History?) -> History? {
        let base = Viewport(2560,1440)
        guard size.valid, list.contains(base), !list.contains(size),
              size.width >= 1024, size.height >= 640, size.width <= 2560, size.height <= 1600 else { return nil }
        var next = list
        // If the list was edited externally, treat every entry as user owned.
        var generated = history?.list == list ? history?.generated ?? [] : []
        if generated.count >= 16 {
            guard let old = generated.first(where: { $0 != current && $0 != base && next.contains($0) }) else { return nil }
            next.removeAll { $0 == old }
            generated.removeAll { $0 == old }
        }
        guard next.count < 64 else { return nil }
        return History(list:next+[size], generated:generated+[size])
    }

    private static func command(_ operation: String, _ arg: String) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath:"/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay")
        p.arguments = [operation,"-type=VirtualScreen","-tagID="+DisplaySettings.local.virtualTag,arg]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+3, execute:timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        guard p.terminationStatus == 0, let result = String(data:data,encoding:.utf8),
              !result.contains("Failed") else { return nil }
        return result.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    struct Plan {
        let next: History
        let file: URL
        func apply() {
            // The authoritative result is the newly enumerated CoreGraphics
            // mode, not a successful CLI return code.
            guard command("set","-resolutionList="+encode(next.list)) != nil else { return }
            if let data = try? JSONEncoder().encode(next) {
                try? data.write(to:file,options:.atomic)
            }
        }
    }

    static func prepare(_ size: Viewport, current: Viewport, dir: URL) -> Plan? {
        let config = DisplaySettings.local
        let file = dir.appendingPathComponent("virtual-modes-\(config.virtualTag).json")
        let history = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(History.self,from:$0) }
        guard command("get","-virtualScreenVendorNumber") == String(config.virtualVendor),
              command("get","-virtualScreenModelNumber") == String(config.virtualModel),
              command("get","-useResolutionList") == "on", command("get","-virtualScreenHiDPI") == "on",
              let raw = command("get","-resolutionList"), let list = parse(raw),
              let next = extending(list,with:size,current:current,history:history) else { return nil }
        let backup = dir.appendingPathComponent("virtual-modes-\(config.virtualTag)-original.txt")
        if !FileManager.default.fileExists(atPath:backup.path) {
            do { try Data(encode(list).utf8).write(to:backup,options:.withoutOverwriting) }
            catch { return nil }
        }
        return Plan(next:next,file:file)
    }
}

enum VirtualResize {
    struct Status: Decodable {
        let updatedAt: Double
        let trusted: Bool
        let controllers: Int?
        let outbound: Bool?
        let phase: String
        func permits(now: Double) -> Bool {
            trusted && controllers == 1 && phase == "active" && (0...6).contains(now - updatedAt)
        }
    }

    static func direction(_ dir: URL) -> Status? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("status.json")),
              let status = try? JSONDecoder().decode(Status.self, from: data),
              status.trusted, (0...6).contains(Date().timeIntervalSince1970-status.updatedAt) else { return nil }
        return status
    }

    static func active(_ dir: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("session.json").path),
              !fm.fileExists(atPath: dir.appendingPathComponent("paused").path),
              !fm.fileExists(atPath: dir.appendingPathComponent("manual-pause").path),
              let data = try? Data(contentsOf: dir.appendingPathComponent("status.json")),
              let status = try? JSONDecoder().decode(Status.self, from: data) else { return false }
        return status.permits(now: Date().timeIntervalSince1970)
    }

    static func onlyVirtual(_ id: CGDirectDisplayID) -> Bool {
        var count: UInt32 = 0
        return CGGetOnlineDisplayList(0, nil, &count) == .success && count == 1
            && CGDisplayIsMain(id) != 0 && CGDisplayVendorNumber(id) == DisplaySettings.local.virtualVendor && CGDisplayModelNumber(id) == DisplaySettings.local.virtualModel
    }

    // Owned by the serial sync queue. Do not fight UU or BetterDisplay on heartbeats.
    struct Attempts {
        private var last: Viewport?
        private var session: Date?
        private var lastBuild = -Double.infinity
        mutating func canBuild(now: Double) -> Bool {
            guard now-lastBuild >= 3 else { return false }
            lastBuild = now
            return true
        }
        mutating func lastDeferred() { last = nil }
        mutating func allow(_ size: Viewport, session stamp: Date) -> Bool {
            defer { last = size; session = stamp }
            return session != stamp || last != size
        }
    }

    static func apply(_ size: Viewport, in dir: URL, attempts: inout Attempts, resolved: (Viewport) -> Void, beforeChange: () -> Bool = { true }) -> String {
        let waiting = "等待单台设备通过 UU 连入，且虚拟屏已接管"
        guard size.valid, active(dir) else { return waiting }
        let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return waiting }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return "正在切换显示器，稍后重试" }
        var id = CGMainDisplayID()
        guard active(dir), onlyVirtual(id), var previous = CGDisplayCopyDisplayMode(id) else { return waiting }
        func points(_ m: CGDisplayMode) -> Viewport { Viewport(m.width, m.height) }
        func hidpi(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
            let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
            let modes = CGDisplayCopyAllDisplayModes(display, opts) as? [CGDisplayMode] ?? []
            return modes.filter { $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height && $0.isUsableForDesktopGUI() }
        }
        var matches = hidpi(id)
        guard !matches.isEmpty, let stamp = try? dir.appendingPathComponent("session.json").resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate else { return waiting }
        let fresh = attempts.allow(size, session:stamp)
        var announced = false
        func begin() -> Bool {
            guard active(dir), onlyVirtual(id) else { return false }
            if !announced {
                guard beforeChange() else { return false }
                announced = true
                Thread.sleep(forTimeInterval:0.06)
            }
            return active(dir) && onlyVirtual(id)
        }
        let desired = size.desktop ?? size
        if fresh, size.desktop != nil, !matches.contains(where:{ points($0) == desired }) {
            guard attempts.canBuild(now:ProcessInfo.processInfo.systemUptime) else {
                attempts.lastDeferred()
                return "等待窗口尺寸稳定后再创建虚拟屏模式"
            }
            if let plan = VirtualModes.prepare(desired,current:points(previous),dir:dir) {
                guard begin() else { attempts.lastDeferred(); return waiting }
                plan.apply()
                // The transient UU fallback display must never receive mode writes.
                var ready = 0
                for _ in 0..<28 {
                    Thread.sleep(forTimeInterval:0.1)
                    guard active(dir) else { return waiting }
                    let candidate = CGMainDisplayID()
                    guard onlyVirtual(candidate), let observed = CGDisplayCopyDisplayMode(candidate) else {
                        ready = 0
                        continue
                    }
                    let available = hidpi(candidate)
                    guard available.contains(where:{ points($0) == desired }) else { ready = 0; continue }
                    ready = candidate == id ? ready+1 : 1
                    id = candidate
                    previous = observed
                    matches = available
                    if ready >= 2 { break }
                }
                guard ready >= 2 else { return "未确认新增模式，保留当前画面，不重复重建" }
            }
        }
        guard let target = desired.best(in: matches.map(points), current: points(previous)),
              let mode = matches.filter({ points($0) == target }).min(by: { abs($0.refreshRate - 60) < abs($1.refreshRate - 60) }) else {
            return "没有可用的 HiDPI 模式"
        }
        let label = "窗口 \(size.label) → 虚拟屏 \(target.label) HiDPI" + (target == size ? "（精确）" : "（近似）")
        if points(previous) == target && previous.pixelWidth == mode.pixelWidth {
            resolved(target)
            return label
        }
        if !fresh {
            resolved(points(previous))
            return "窗口 \(size.label) · 保留虚拟屏 \(points(previous).label)，等待窗口尺寸变化"
        }
        guard begin() else { return waiting }
        guard CGDisplaySetDisplayMode(id, mode, nil) == .success else { return "虚拟屏模式切换失败" }
        var confirmed = 0
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.10)
            guard active(dir), onlyVirtual(id) else { return waiting }
            if let after = CGDisplayCopyDisplayMode(id), points(after) == target && after.pixelWidth == mode.pixelWidth {
                confirmed += 1
                if confirmed == 2 { resolved(target); return label }
            } else { confirmed = 0 }
        }
        // A slow or stale read must not cause a second display reconfiguration.
        return "分辨率尚未稳定，稍后重新读取"
    }
}
