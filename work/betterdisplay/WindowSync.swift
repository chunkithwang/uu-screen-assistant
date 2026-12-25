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

    // Logical points of the video area. Never crop, enlarge or change both axes.
    func inscribed(_ mode: Viewport) -> Viewport? {
        guard valid, mode.valid else { return nil }
        let scale = min(Double(width)/Double(mode.width), Double(height)/Double(mode.height))
        let fit = Viewport(Int((Double(mode.width)*scale).rounded()), Int((Double(mode.height)*scale).rounded()))
        guard fit.valid, fit.width*100 >= width*88, fit.height*100 >= height*88 else { return nil }
        return fit
    }

    func adjustment(for mode: Viewport) -> Viewport? {
        guard let fit = inscribed(mode), max(width-fit.width, height-fit.height) > 1 else { return nil }
        return fit
    }

    // Compare logical points, preserving a useful desktop even in small windows.
    func best(in options: [Viewport], current: Viewport) -> Viewport? {
        guard valid else { return nil }
        func score(_ v: Viewport) -> Double {
            let x = log(Double(v.width) / Double(width))
            let y = log(Double(v.height) / Double(height))
            return abs(x) + abs(y) + 2 * abs(x - y)
        }
        let choices = options.filter { $0.width >= 1024 && $0.height >= 640 && $0.valid }
        let compatible = choices.filter { inscribed($0) != nil }
        let candidates = compatible.isEmpty ? choices : compatible
        guard let best = candidates.min(by: { score($0) < score($1) }) else { return nil }
        if candidates.contains(current) {
            // A small zoom costs less than making all remote apps reflow.
            if let fit = inscribed(current),
               (0.79...1.26).contains(Double(fit.width) / Double(current.width)) { return current }
            if score(current) - score(best) < 0.16 { return current }
        }
        return best
    }
}

struct ViewportFilter {
    private var last: Viewport?
    private var changed = 0.0
    private var sent = -Double.infinity
    private var delivered: Viewport?

    mutating func adjusted(to size: Viewport, at now: Double) {
        // Treat our own write as delivered. Keep the periodic reconnect probe.
        last = size; delivered = size; sent = now; changed = now
    }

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

    struct Viewer {
        let element: AXUIElement
        let size: Viewport
        let full: Bool
        let origin: CGPoint?

        func matches(_ other: Viewer) -> Bool {
            CFEqual(element, other.element) && size == other.size && full == other.full && origin == other.origin
        }
    }

    static func viewer() -> Viewer? {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first,
              !app.isHidden else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var candidates: [Viewer] = []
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
            var point = CGPoint.zero
            let position = attr(w, kAXPositionAttribute)
            let known = position.map { CFGetTypeID($0) == AXValueGetTypeID() && AXValueGetValue($0 as! AXValue,.cgPoint,&point) } ?? false
            if viewport.valid { candidates.append(Viewer(element:w, size:viewport, full:full, origin:known ? point : nil)) }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    static func managedFrame(_ rect: CGRect, visible: CGRect) -> Bool {
        // Also cover macOS tiles with margins. Unknown zoom states are left
        // alone when their geometry matches a screen, half, third or quarter.
        let fractions: [CGFloat] = [1, 0.5, 1/3, 2/3, 0.25, 0.75]
        for margin: CGFloat in [0, 8, 12, 16] {
            let area = visible.insetBy(dx:margin,dy:margin)
            let nearX = abs(rect.minX-area.minX) <= 2 || abs(rect.maxX-area.maxX) <= 2
            let nearY = abs(rect.minY-area.minY) <= 2 || abs(rect.maxY-area.maxY) <= 2
            let gridX = fractions.contains { abs(rect.width+margin - (area.width+margin)*$0) <= 3 }
            let gridY = fractions.contains { abs(rect.height+margin - (area.height+margin)*$0) <= 3 }
            if (nearX || nearY) && gridX && gridY { return true }
        }
        return false
    }

    // Main thread, only for a reply to the matching viewer. Never focus or move it.
    static func fit(_ expected: Viewer, to mode: Viewport) -> Viewport? {
        guard !expected.full, let point = expected.origin, let fit = expected.size.adjustment(for:mode),
              NSEvent.pressedMouseButtons == 0, let current = viewer(), current.matches(expected),
              let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.netease.uuremote",
              let primary = NSScreen.screens.first else { return nil }
        let w = current.element
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let focused = attr(root,kAXFocusedWindowAttribute), CFEqual(w,focused),
              attr(w,"AXZoomed") as? Bool != true, attr(w,"AXFullScreen") as? Bool == false else { return nil }
        let rect = CGRect(x:point.x, y:primary.frame.maxY-point.y-CGFloat(current.size.height+40),
                          width:CGFloat(current.size.width), height:CGFloat(current.size.height+40))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x:rect.midX,y:rect.midY)) }),
              !managedFrame(rect, visible:screen.visibleFrame), !managedFrame(rect, visible:screen.frame) else { return nil }
        var writable: DarwinBoolean = false
        var size = CGSize(width:fit.width, height:fit.height+40)
        guard AXUIElementIsAttributeSettable(w,kAXSizeAttribute as CFString,&writable) == .success, writable.boolValue,
              let value = AXValueCreate(.cgSize,&size), NSEvent.pressedMouseButtons == 0,
              AXUIElementSetAttributeValue(w,kAXSizeAttribute as CFString,value) == .success else { return nil }
        return fit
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
        mutating func allow(_ size: Viewport, session stamp: Date, current: Viewport) -> Bool {
            defer { last = size; session = stamp }
            guard session == stamp, let last else { return true }
            // A fitted viewer comes back on the next heartbeat. Do not treat
            // that echo as a second user resize, even near a mode boundary.
            return last != size && last.adjustment(for:current) != size
        }
    }

    static func apply(_ size: Viewport, in dir: URL, attempts: inout Attempts, resolved: (Viewport) -> Void, beforeChange: () -> Bool = { true }) -> String {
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
        guard let stamp = try? dir.appendingPathComponent("session.json").resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate else { return waiting }
        let fresh = attempts.allow(size, session:stamp, current:points(previous))
        if points(previous) == target && previous.pixelWidth == mode.pixelWidth {
            resolved(target)
            return label
        }
        if !fresh {
            resolved(points(previous))
            return "保留当前虚拟屏 \(points(previous).label)，等待窗口尺寸变化"
        }
        guard active(dir), onlyVirtual(id) else { return waiting }
        guard beforeChange() else { return waiting }
        // Give the controller a short lead to draw while UU is still streaming.
        Thread.sleep(forTimeInterval: 0.06)
        guard active(dir), onlyVirtual(id) else { return waiting }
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
