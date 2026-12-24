import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct Viewport: Equatable, Hashable {
    let width: Int
    let height: Int
    init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    var label: String { "\(width) × \(height)" }
    var valid: Bool { (640...8192).contains(width) && (360...8192).contains(height) }

    // Compare logical points, preserving a useful desktop even in small windows.
    func best(in options: [Viewport], current: Viewport) -> Viewport? {
        guard valid else { return nil }
        func score(_ v: Viewport) -> Double {
            let x = log(Double(v.width) / Double(width))
            let y = log(Double(v.height) / Double(height))
            return abs(x) + abs(y) + 2 * abs(x - y)
        }
        let choices = options.filter { $0.width >= 1024 && $0.height >= 640 && $0.valid }
        guard let best = choices.min(by: { score($0) < score($1) }) else { return nil }
        if choices.contains(current) && score(current) - score(best) < 0.08 { return current }
        return best
    }
}

struct ViewportFilter {
    private var last: Viewport?
    private var changed = 0.0
    private var sent = -Double.infinity
    private var delivered: Viewport?

    mutating func update(_ size: Viewport?, at now: Double) -> Viewport? {
        if last != size { last = size; changed = now }
        guard let size, size.valid else { delivered = nil; return nil }
        guard now - changed >= 0.5, now - sent >= 1,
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

    static func apply(_ size: Viewport, in dir: URL, beforeChange: () -> Bool = { true }) -> String {
        let waiting = "等待单台设备通过 UU 连入，且虚拟屏已接管"
        guard size.valid, active(dir) else { return waiting }
        let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return waiting }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return "正在切换显示器，稍后重试" }
        let id = CGMainDisplayID()
        guard active(dir), onlyVirtual(id), let previous = CGDisplayCopyDisplayMode(id) else { return waiting }
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] else { return "无法读取虚拟屏模式" }
        let matches = modes.filter { $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height && $0.isUsableForDesktopGUI() }
        func points(_ m: CGDisplayMode) -> Viewport { Viewport(m.width, m.height) }
        guard let target = size.best(in: matches.map(points), current: points(previous)),
              let mode = matches.filter({ points($0) == target }).min(by: { abs($0.refreshRate - 60) < abs($1.refreshRate - 60) }) else {
            return "没有可用的 HiDPI 模式"
        }
        let label = "窗口 \(size.label) → 虚拟屏 \(target.label) HiDPI"
        if points(previous) == target && previous.pixelWidth == mode.pixelWidth { return label }
        guard active(dir), onlyVirtual(id) else { return waiting }
        guard beforeChange() else { return waiting }
        // Give the controller a short lead to draw while UU is still streaming.
        Thread.sleep(forTimeInterval: 0.06)
        guard active(dir), onlyVirtual(id) else { return waiting }
        guard CGDisplaySetDisplayMode(id, mode, nil) == .success else { return "虚拟屏模式切换失败" }
        Thread.sleep(forTimeInterval: 0.35)
        if let after = CGDisplayCopyDisplayMode(id), points(after) == target && after.pixelWidth == mode.pixelWidth { return label }
        if onlyVirtual(id) { _ = CGDisplaySetDisplayMode(id, previous, nil) }
        return "无法确认新分辨率，已尝试恢复原模式"
    }
}
