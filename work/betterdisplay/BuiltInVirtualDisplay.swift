import CoreGraphics
import Foundation

@_silgen_name("UUVirtualDisplaySupported")
private func UUVirtualDisplaySupported() -> Int32

@_silgen_name("UUVirtualDisplayCreate")
private func UUVirtualDisplayCreate(
    _ vendorID: UInt32,
    _ productID: UInt32,
    _ serialNum: UInt32,
    _ name: UnsafePointer<CChar>?,
    _ maxPixelsWide: UInt32,
    _ maxPixelsHigh: UInt32
) -> UnsafeMutableRawPointer?

@_silgen_name("UUVirtualDisplayGetID")
private func UUVirtualDisplayGetID(_ handle: UnsafeMutableRawPointer?) -> UInt32

@_silgen_name("UUVirtualDisplayApplyModes")
private func UUVirtualDisplayApplyModes(
    _ handle: UnsafeMutableRawPointer?,
    _ widths: UnsafePointer<UInt32>?,
    _ heights: UnsafePointer<UInt32>?,
    _ count: Int32,
    _ hiDPI: Int32
) -> Int32

@_silgen_name("UUVirtualDisplayDestroy")
private func UUVirtualDisplayDestroy(_ handle: UnsafeMutableRawPointer?)

// Pure mode-list state machine for the built-in CGVirtualDisplay.
// Keeps default modes anchored (with 2560x1440 at index 0 for 5120x2880 native HiDPI)
// and rotates up to 16 dynamically added modes in-place without recreating the display.
struct BuiltInModeBook: Equatable {
    static let baseModes: [Viewport] = [
        Viewport(2560, 1440),
        Viewport(1920, 1080),
        Viewport(1440, 900)
    ]
    static let maxGenerated = 16

    private(set) var generated: [Viewport] = []

    var allModes: [Viewport] { Self.baseModes + generated }

    mutating func include(_ size: Viewport, current: Viewport?) -> Bool {
        guard size.valid,
              size.width >= 1024, size.height >= 640,
              size.width <= 2560, size.height <= 1600 else { return false }
        if allModes.contains(size) { return false }
        if generated.count >= Self.maxGenerated {
            if let idx = generated.firstIndex(where: { $0 != current }) {
                generated.remove(at: idx)
            } else {
                generated.removeFirst()
            }
        }
        generated.append(size)
        return true
    }

    mutating func reset() {
        generated = []
    }
}

// Manages an in-process CGVirtualDisplay that updates custom HiDPI modes in-place via
// applySettings: (~25ms, constant displayID, zero ScreenCaptureKit stream interruption).
final class BuiltInVirtualDisplay {
    static let vendorID: UInt32 = 0x5555      // 21845
    static let modelID: UInt32 = 0x5501       // 21761
    static let serialNum: UInt32 = 0x55000001 // 1426063361
    static let displayName = "UU 虚拟屏"
    static let maxPixelsWide: UInt32 = 5120
    static let maxPixelsHigh: UInt32 = 2880

    // macOS WindowServer built-in headless placeholder ("unkn" / "virt").
    static let headlessPlaceholderVendor: UInt32 = 0x756e6b6e
    static let headlessPlaceholderModel: UInt32 = 0x76697274

    enum Origin: Equatable {
        case headless
        case coexist(previousMain: CGDirectDisplayID)
        case handedOffBetterDisplay(tagID: String, guardMode: Bool)
    }

    struct Snapshot: Equatable {
        let displayID: CGDirectDisplayID
        let origin: Origin
        var requireSoleDisplay: Bool {
            switch origin {
            case .coexist: return false
            case .headless, .handedOffBetterDisplay: return true
            }
        }
    }

    static var isSupported: Bool { UUVirtualDisplaySupported() != 0 }

    static func isBuiltIn(_ id: CGDirectDisplayID) -> Bool {
        id != 0 && CGDisplayVendorNumber(id) == vendorID && CGDisplayModelNumber(id) == modelID
    }

    static func isHeadlessPlaceholder(_ id: CGDirectDisplayID) -> Bool {
        id != 0
            && CGDisplayVendorNumber(id) == headlessPlaceholderVendor
            && CGDisplayModelNumber(id) == headlessPlaceholderModel
    }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var activeID: CGDirectDisplayID = 0
    private var origin: Origin?
    private var modeBook = BuiltInModeBook()

    var snapshot: Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard handle != nil, activeID != 0, let origin else { return nil }
        return Snapshot(displayID: activeID, origin: origin)
    }

    var isActive: Bool { snapshot != nil }

    deinit {
        deactivate(forceImmediate: true)
    }

    // MARK: - CoreGraphics Helpers

    private static func hidpiModes(for id: CGDirectDisplayID) -> [CGDisplayMode] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] ?? []
        return modes.filter {
            $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height && $0.isUsableForDesktopGUI()
        }
    }

    private static func setMainDisplay(_ target: CGDirectDisplayID) -> Bool {
        let online = onlineDisplays()
        guard online.contains(target) else { return false }
        if CGMainDisplayID() == target { return true }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let targetBounds = CGDisplayBounds(target)
        let targetWidth = Int32(max(1, targetBounds.width.rounded()))
        guard CGConfigureDisplayOrigin(config, target, 0, 0) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        var offsetX = targetWidth
        for other in online where other != target {
            let b = CGDisplayBounds(other)
            _ = CGConfigureDisplayOrigin(config, other, offsetX, 0)
            offsetX += Int32(max(1, b.width.rounded()))
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func applyMode(_ id: CGDirectDisplayID, size: Viewport) -> Bool {
        guard let mode = hidpiModes(for: id)
            .filter({ $0.width == size.width && $0.height == size.height })
            .min(by: { abs($0.refreshRate - 60) < abs($1.refreshRate - 60) }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func pushModes(_ handle: UnsafeMutableRawPointer, _ modes: [Viewport]) -> Bool {
        let widths = modes.map { UInt32($0.width) }
        let heights = modes.map { UInt32($0.height) }
        return widths.withUnsafeBufferPointer { wPtr in
            heights.withUnsafeBufferPointer { hPtr in
                UUVirtualDisplayApplyModes(handle, wPtr.baseAddress, hPtr.baseAddress, Int32(modes.count), 1) != 0
            }
        }
    }

    // MARK: - Activation

    @discardableResult
    func activateStandalone(allowPhysicalCoexist: Bool) -> Snapshot? {
        if let existing = snapshot {
            if Self.onlineDisplays().contains(existing.displayID) { return existing }
            deactivate(forceImmediate: true)
        }
        guard Self.isSupported else { return nil }

        let online = Self.onlineDisplays()
        let isHeadless = online.isEmpty || (online.count == 1 && Self.isHeadlessPlaceholder(online[0]))
        if !isHeadless && !allowPhysicalCoexist { return nil }

        let prevMain = CGMainDisplayID()
        let chosenOrigin: Origin = isHeadless ? .headless : .coexist(previousMain: prevMain)

        guard let created = createDisplay(initialExtra: nil) else { return nil }
        let (newHandle, newID, book) = created

        // Wait up to 2s for WindowServer to bring the display online with HiDPI modes.
        var onlineReady = false
        for _ in 0..<40 {
            if Self.onlineDisplays().contains(newID), !Self.hidpiModes(for: newID).isEmpty {
                onlineReady = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard onlineReady else {
            UUVirtualDisplayDestroy(newHandle)
            return nil
        }

        // Make our virtual display the temporary main display so UU captures it seamlessly.
        _ = Self.setMainDisplay(newID)
        for _ in 0..<20 {
            if CGMainDisplayID() == newID { break }
            Thread.sleep(forTimeInterval: 0.05)
        }

        lock.lock()
        handle = newHandle
        activeID = newID
        origin = chosenOrigin
        modeBook = book
        lock.unlock()
        return Snapshot(displayID: newID, origin: chosenOrigin)
    }

    // Seamlessly hands off from a BetterDisplay VirtualScreen (sole online display) to our
    // built-in CGVirtualDisplay so all subsequent resolution changes happen in-place (~25ms)
    // without BetterDisplay tearing down the virtual screen or breaking UURemoteServer's stream.
    @discardableResult
    func activateHandoff(from settings: DisplaySettings, guardDir: URL?) -> Snapshot? {
        if let existing = snapshot {
            if Self.onlineDisplays().contains(existing.displayID) { return existing }
            deactivate(forceImmediate: true)
        }
        guard Self.isSupported else { return nil }

        var lockFD: Int32 = -1
        defer { if lockFD >= 0 { close(lockFD) } }
        if let guardDir {
            guard VirtualResize.active(guardDir) else { return nil }
            let fd = open(guardDir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            lockFD = fd
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
            guard VirtualResize.active(guardDir) else { return nil }
        }

        let mainID = CGMainDisplayID()
        guard VirtualResize.onlyVirtual(mainID, settings: settings) else { return nil }
        let currentViewport: Viewport? = CGDisplayCopyDisplayMode(mainID).map { Viewport($0.width, $0.height) }

        guard let created = createDisplay(initialExtra: currentViewport) else { return nil }
        let (newHandle, newID, book) = created

        var onlineReady = false
        for _ in 0..<40 {
            if Self.onlineDisplays().contains(newID), !Self.hidpiModes(for: newID).isEmpty {
                onlineReady = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard onlineReady else {
            UUVirtualDisplayDestroy(newHandle)
            return nil
        }

        // Match the current resolution before taking over main display to keep the handoff calm.
        if let currentViewport, book.allModes.contains(currentViewport) {
            _ = Self.applyMode(newID, size: currentViewport)
        }
        _ = Self.setMainDisplay(newID)
        for _ in 0..<20 {
            if CGMainDisplayID() == newID { break }
            Thread.sleep(forTimeInterval: 0.05)
        }

        // Disconnect the BetterDisplay virtual screen so our built-in virtual screen is the sole display.
        guard VirtualModes.runCLI(["set", "-type=VirtualScreen", "-tagID=" + settings.virtualTag, "-connected=off"], timeoutSeconds: 5) != nil else {
            UUVirtualDisplayDestroy(newHandle)
            return nil
        }

        var soleReady = false
        for _ in 0..<40 {
            let online = Self.onlineDisplays()
            if online.count == 1 && online[0] == newID && CGMainDisplayID() == newID {
                soleReady = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard soleReady else {
            _ = VirtualModes.runCLI(["set", "-type=VirtualScreen", "-tagID=" + settings.virtualTag, "-connected=on"], timeoutSeconds: 5)
            Thread.sleep(forTimeInterval: 0.5)
            UUVirtualDisplayDestroy(newHandle)
            return nil
        }

        let chosenOrigin = Origin.handedOffBetterDisplay(tagID: settings.virtualTag, guardMode: guardDir != nil)
        lock.lock()
        handle = newHandle
        activeID = newID
        origin = chosenOrigin
        modeBook = book
        lock.unlock()
        return Snapshot(displayID: newID, origin: chosenOrigin)
    }

    private func createDisplay(initialExtra: Viewport?) -> (UnsafeMutableRawPointer, CGDirectDisplayID, BuiltInModeBook)? {
        var book = BuiltInModeBook()
        if let initialExtra { _ = book.include(initialExtra, current: nil) }
        guard let h = Self.displayName.withCString({ cstr in
            UUVirtualDisplayCreate(Self.vendorID, Self.modelID, Self.serialNum, cstr, Self.maxPixelsWide, Self.maxPixelsHigh)
        }) else { return nil }
        let id = UUVirtualDisplayGetID(h)
        guard id != 0, Self.pushModes(h, book.allModes) else {
            UUVirtualDisplayDestroy(h)
            return nil
        }
        return (h, id, book)
    }

    // MARK: - In-Place Hot Mode Update

    // Adds a new HiDPI mode to the existing CGVirtualDisplay without tearing down the display.
    // Returns true if applySettings: succeeded (or the mode was already registered).
    func ensureMode(_ desired: Viewport, current: Viewport?) -> Bool {
        lock.lock()
        guard let h = handle, activeID != 0 else {
            lock.unlock()
            return false
        }
        let changed = modeBook.include(desired, current: current)
        let modes = modeBook.allModes
        lock.unlock()

        if !changed { return true }
        return Self.pushModes(h, modes)
    }

    // MARK: - Safe Teardown / Handback

    // Releases the built-in virtual display cleanly:
    // - If guard.py is currently restoring physical displays and none have come online yet,
    //   wait until a physical display is back (unless forceImmediate is true, in which case
    //   we hand back to BetterDisplay's VirtualScreen first so the system is never left headless).
    func deactivate(forceImmediate: Bool = false) {
        lock.lock()
        guard let h = handle else {
            lock.unlock()
            return
        }
        let id = activeID
        let currentOrigin = origin
        lock.unlock()

        switch currentOrigin {
        case .headless, .none:
            break

        case .coexist(let previousMain):
            let online = Self.onlineDisplays()
            if online.contains(previousMain) && CGMainDisplayID() == id {
                _ = Self.setMainDisplay(previousMain)
                for _ in 0..<16 {
                    if CGMainDisplayID() == previousMain { break }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }

        case .handedOffBetterDisplay(let tagID, let guardMode):
            let online = Self.onlineDisplays()
            let othersOnline = online.filter { $0 != id && !Self.isHeadlessPlaceholder($0) }
            if !othersOnline.isEmpty {
                // Physical display(s) or BetterDisplay's screen are already online.
                if CGMainDisplayID() == id, let fallback = othersOnline.first {
                    _ = Self.setMainDisplay(fallback)
                    Thread.sleep(forTimeInterval: 0.1)
                }
            } else if guardMode && !forceImmediate {
                // guard.py is still restoring physical displays; keep our virtual display alive
                // until a physical display comes online so guard.py never sees a 0-display gap.
                return
            } else {
                // Hand back to BetterDisplay's VirtualScreen before destroying ours.
                _ = VirtualModes.runCLI(["set", "-type=VirtualScreen", "-tagID=" + tagID, "-connected=on"], timeoutSeconds: 5)
                for _ in 0..<40 {
                    let nowOnline = Self.onlineDisplays().filter { $0 != id && !Self.isHeadlessPlaceholder($0) }
                    if let bd = nowOnline.first {
                        _ = Self.setMainDisplay(bd)
                        Thread.sleep(forTimeInterval: 0.15)
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }

        lock.lock()
        guard handle == h else {
            lock.unlock()
            return
        }
        handle = nil
        activeID = 0
        origin = nil
        modeBook.reset()
        lock.unlock()

        UUVirtualDisplayDestroy(h)
    }
}
