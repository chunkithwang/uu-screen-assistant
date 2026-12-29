import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

enum UUWindow {
    private static var cachedNamesByWindowID: [CGWindowID: String] = [:]

    private static func attr(_ e: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    private static func windowID(of w: AXUIElement) -> CGWindowID {
        var wid: CGWindowID = 0
        return _AXUIElementGetWindow(w, &wid) == .success ? wid : 0
    }

    private static func collectMainWindowItems(from windows: [AXUIElement]) -> [(role: String, value: String, desc: String)] {
        var items: [(role: String, value: String, desc: String)] = []
        for window in windows {
            let children = attr(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let roles = children.map { attr($0, kAXRoleAttribute) as? String ?? "" }
            guard roles.contains(kAXSplitGroupRole) else { continue }
            var remaining = 1200
            func walk(_ el: AXUIElement, _ depth: Int) {
                guard depth < 14, remaining > 0 else { return }
                remaining -= 1
                let role = attr(el, kAXRoleAttribute) as? String ?? ""
                if role == kAXStaticTextRole {
                    let val = attr(el, kAXValueAttribute) as? String ?? ""
                    if !val.isEmpty { items.append((role, val, "")) }
                } else if role == kAXImageRole {
                    let desc = attr(el, kAXDescriptionAttribute) as? String ?? ""
                    if !desc.isEmpty { items.append((role, "", desc)) }
                }
                for child in attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    walk(child, depth + 1)
                }
            }
            walk(window, 0)
            break
        }
        return items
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
                if attr(el, kAXRoleAttribute) as? String == kAXStaticTextRole,
                   let t = attr(el, kAXValueAttribute) as? String { texts.append(t) }
                for child in attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] { collect(child, depth + 1) }
            }
            collect(window, 0)
            status.observe(window: texts)
        }
        return status
    }

    static func viewports() -> [ReaderFiles.WindowSample] {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first else {
            cachedNamesByWindowID.removeAll()
            return []
        }
        guard !app.isHidden else { return [] }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] else { return [] }

        var liveIDs = Set<CGWindowID>()
        var candidates: [ReaderFiles.WindowSample] = []
        var fullscreenPending: [(wid: CGWindowID, width: Int, height: Int)] = []

        for w in windows {
            let wid = windowID(of: w)
            if wid != 0 { liveIDs.insert(wid) }
            guard attr(w, kAXMinimizedAttribute) as? Bool != true,
                  let value = attr(w, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
                  let children = attr(w, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            var size = CGSize.zero
            guard AXValueGetValue(value as! AXValue, .cgSize, &size), size.width >= 640 else { continue }
            let full = attr(w, "AXFullScreen") as? Bool == true
            // The UU device list has a split group. Only the remote viewer has
            // a session timer and media controls in the top strip (or a collapsed
            // floating ball when in macOS native fullscreen).
            let roles = children.map { attr($0, kAXRoleAttribute) as? String ?? "" }
            guard !roles.contains(kAXSplitGroupRole) else { continue }

            var timerIndex: Int?
            if roles.filter({ $0 == kAXImageRole }).count >= 2 {
                for (idx, item) in children.enumerated() {
                    guard roles[idx] == kAXStaticTextRole,
                          let text = attr(item, kAXValueAttribute) as? String else { continue }
                    if text.range(of: #"^\d{1,3}:\d{2}:\d{2}$"#, options: .regularExpression) != nil {
                        timerIndex = idx
                        break
                    }
                }
            }

            if let timerIndex {
                let headerTexts: [String] = (0..<timerIndex).compactMap { idx in
                    guard roles[idx] == kAXStaticTextRole else { return nil }
                    return attr(children[idx], kAXValueAttribute) as? String
                }
                let title = attr(w, kAXTitleAttribute) as? String
                let deviceName = UUViewerMatcher.extractDeviceName(headerTexts: headerTexts, windowTitle: title)
                if wid != 0 && !deviceName.isEmpty {
                    cachedNamesByWindowID[wid] = deviceName
                }
                let viewport = (Int(size.width), Int(size.height) - (full ? 0 : 40))
                if (640...8192).contains(viewport.0), (360...8192).contains(viewport.1) {
                    candidates.append(ReaderFiles.WindowSample(name: deviceName, width: viewport.0, height: viewport.1))
                    if candidates.count >= 16 { break }
                }
                continue
            }

            // In macOS native fullscreen, UU collapses its top bar into a single floating ball image
            // (or hides all chrome when configured), leaving no timer or device name in the viewer tree.
            let identifier = attr(w, kAXIdentifierAttribute) as? String
            let hasFloatingBall = children.enumerated().contains { idx, child in
                guard roles[idx] == kAXImageRole,
                      let desc = attr(child, kAXDescriptionAttribute) as? String else { return false }
                return desc.localizedCaseInsensitiveContains("floating ball")
            }
            if full && !roles.contains(kAXToolbarRole) && identifier != "MessageCenterWindow" && (hasFloatingBall || children.isEmpty) {
                let viewport = (Int(size.width), Int(size.height))
                if (640...8192).contains(viewport.0), (360...8192).contains(viewport.1) {
                    fullscreenPending.append((wid: wid, width: viewport.0, height: viewport.1))
                }
            }
        }

        if !fullscreenPending.isEmpty {
            let cachedFullscreenNames = fullscreenPending.compactMap { entry -> String? in
                guard entry.wid != 0, let name = cachedNamesByWindowID[entry.wid], !name.isEmpty else { return nil }
                return name
            }
            let knownNames = candidates.map(\.name).filter { !$0.isEmpty } + cachedFullscreenNames
            let unnamedCount = fullscreenPending.filter { entry in
                entry.wid == 0 || (cachedNamesByWindowID[entry.wid]?.isEmpty ?? true)
            }.count
            let mainInfo: (active: [String], localSelected: String?) = unnamedCount > 0
                ? UUViewerMatcher.extractActiveControlledDevices(from: collectMainWindowItems(from: windows))
                : ([], nil)
            for entry in fullscreenPending where candidates.count < 16 {
                let cached = entry.wid != 0 ? cachedNamesByWindowID[entry.wid] : nil
                let resolvedName = UUViewerMatcher.resolveFullscreenFallbackName(
                    cached: cached,
                    knownWindowNames: knownNames,
                    mainWindowActive: mainInfo.active,
                    localSelected: mainInfo.localSelected,
                    unnamedFullscreenCount: unnamedCount
                )
                if entry.wid != 0 && !resolvedName.isEmpty {
                    cachedNamesByWindowID[entry.wid] = resolvedName
                }
                candidates.append(ReaderFiles.WindowSample(name: resolvedName, width: entry.width, height: entry.height))
            }
        }

        cachedNamesByWindowID = cachedNamesByWindowID.filter { liveIDs.contains($0.key) }
        return candidates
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only show the system prompt in response to the Setup button.
        if CommandLine.arguments.contains("--authorize"), lease() != nil {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func lease() -> ReaderFiles.Lease? {
        guard let request = ReaderFiles.load(ReaderFiles.Lease.self, from: directory.appendingPathComponent("lease.json")),
              request.current(at: Date().timeIntervalSince1970),
              let panel = NSRunningApplication(processIdentifier: request.pid),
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
        let windows: [ReaderFiles.WindowSample]? = trusted ? UUWindow.viewports() : nil
        let single = (windows?.count == 1) ? windows?.first : nil
        let sample = ReaderFiles.Sample(
            session: lease.session,
            updated: now,
            trusted: trusted,
            controllers: direction.controllers,
            outbound: direction.outbound,
            width: single?.width,
            height: single?.height,
            windows: windows,
            controllerNames: trusted ? direction.controllerNames : nil,
            readerVersion: ReaderFiles.currentReaderVersion
        )
        if let old = previous, old.session == sample.session, old.trusted == trusted,
           old.controllers == sample.controllers, old.outbound == sample.outbound,
           old.width == sample.width, old.height == sample.height,
           old.windows == sample.windows, old.controllerNames == sample.controllerNames,
           (0..<1).contains(now - old.updated) { return }
        guard self.lease()?.session == lease.session else { return }
        do {
            try ReaderFiles.save(sample, to: directory.appendingPathComponent("sample.json"))
            previous = sample
        } catch { NSApp.terminate(nil) }
    }
}
