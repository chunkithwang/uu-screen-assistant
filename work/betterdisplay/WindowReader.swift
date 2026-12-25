import AppKit
import ApplicationServices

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

    static func viewport() -> (Int,Int)? {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first,
              !app.isHidden else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var candidates: [(Int,Int)] = []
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
            let viewport = (Int(size.width), Int(size.height) - (full ? 0 : 40))
            if (640...8192).contains(viewport.0), (360...8192).contains(viewport.1) { candidates.append(viewport) }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

}

// A separate application launched by Launch Services. No network, input
// synthesis, display manipulation or general-purpose AX request interface.
@main
final class WindowReader: NSObject, NSApplicationDelegate {
    private let directory = ReaderFiles.directory
    private var nextDirection = 0.0
    private var direction = UUConnectionStatus()
    private var previous: ReaderFiles.Sample?
    private var timer: Timer?

    static func main() {
        let app = NSApplication.shared
        let delegate = WindowReader()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification:Notification) {
        // Only show the system prompt in response to the Setup button.
        if CommandLine.arguments.contains("--authorize"), lease() != nil {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
        }
        timer = Timer.scheduledTimer(withTimeInterval:0.30,repeats:true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func lease() -> ReaderFiles.Lease? {
        guard let request = ReaderFiles.load(ReaderFiles.Lease.self,from:directory.appendingPathComponent("lease.json")),
              request.current(at:Date().timeIntervalSince1970),
              let panel = NSRunningApplication(processIdentifier:request.pid),
              panel.bundleIdentifier == "local.uudisplay.panel", !panel.isTerminated else { return nil }
        return request
    }

    private func tick() {
        guard let lease = lease() else { NSApp.terminate(nil); return }
        let trusted = AXIsProcessTrusted()
        let now = Date().timeIntervalSince1970
        if trusted && now >= nextDirection {
            nextDirection = now + 2
            direction = UUWindow.direction()
        } else if !trusted {
            direction = UUConnectionStatus()
            nextDirection = 0
        }
        let size = trusted ? UUWindow.viewport() : nil
        let sample = ReaderFiles.Sample(session:lease.session, updated:now, trusted:trusted,
            controllers:direction.controllers, outbound:direction.outbound, width:size?.0, height:size?.1)
        if let old = previous, old.session == sample.session, old.trusted == trusted,
           old.controllers == sample.controllers, old.outbound == sample.outbound,
           old.width == sample.width, old.height == sample.height, (0..<1).contains(now-old.updated) { return }
        guard self.lease()?.session == lease.session else { return }
        do {
            try ReaderFiles.save(sample,to:directory.appendingPathComponent("sample.json"))
            previous = sample
        } catch { NSApp.terminate(nil) }
    }
}
