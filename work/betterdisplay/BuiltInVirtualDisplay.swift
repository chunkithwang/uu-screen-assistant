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
        guard size.isVirtualModeRange else { return false }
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

    // Commits the new mode only if `apply` succeeds, preventing book/display desync on failure.
    mutating func includeIfApplied(_ size: Viewport, current: Viewport?, apply: ([Viewport]) -> Bool) -> Bool {
        if allModes.contains(size) { return true }
        var candidate = self
        guard candidate.include(size, current: current) else { return false }
        guard apply(candidate.allModes) else { return false }
        self = candidate
        return true
    }

    mutating func reset() {
        generated = []
    }
}

// Manages an in-process CGVirtualDisplay for Macs without BetterDisplay, recreating with a fresh
// displayID on resolution changes so UURemoteServer's SCStream restarts at exact 1:1 HiDPI size.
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

    struct DisplayPlacement: Equatable {
        let displayID: CGDirectDisplayID
        let x: Int32
        let y: Int32
        let width: Int32
    }

    enum Origin: Equatable {
        case headless
        case coexist(previousMain: CGDirectDisplayID, savedLayout: [DisplayPlacement])
    }

    struct Snapshot: Equatable {
        let displayID: CGDirectDisplayID
        let origin: Origin
        var requireSoleDisplay: Bool {
            switch origin {
            case .coexist: return false
            case .headless: return true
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

    // Pure geometry helper: restores original relative origins around `previousMain` at (0, 0),
    // placing any newly attached display or the outgoing virtual display cleanly to the right.
    static func computeRestoredOrigins(
        online: [CGDirectDisplayID],
        previousMain: CGDirectDisplayID,
        savedLayout: [DisplayPlacement],
        widths: [CGDirectDisplayID: Int32]
    ) -> [(CGDirectDisplayID, Int32, Int32)] {
        guard online.contains(previousMain) else { return [] }
        let savedByID = Dictionary(uniqueKeysWithValues: savedLayout.map { ($0.displayID, $0) })
        let anchorX = savedByID[previousMain]?.x ?? 0
        let anchorY = savedByID[previousMain]?.y ?? 0

        var result: [(CGDirectDisplayID, Int32, Int32)] = [(previousMain, 0, 0)]
        var rightEdge = max(1, widths[previousMain] ?? savedByID[previousMain]?.width ?? 1920)

        for id in online where id != previousMain {
            if let saved = savedByID[id] {
                let rx = saved.x - anchorX
                let ry = saved.y - anchorY
                result.append((id, rx, ry))
                let w = max(1, widths[id] ?? saved.width)
                rightEdge = max(rightEdge, rx + w)
            }
        }
        for id in online where id != previousMain && savedByID[id] == nil {
            result.append((id, rightEdge, 0))
            rightEdge += max(1, widths[id] ?? 1920)
        }
        return result
    }

    // Serializes all handle creation, mode updates, and teardown so handle is never freed while in use.
    private let lifecycleQueue = DispatchQueue(label: "local.uudisplay.builtin.lifecycle", qos: .userInitiated)
    private let stateLock = NSLock()
    private var closed = false
    private var serialSequence: UInt32 = 0
    private var handle: UnsafeMutableRawPointer?
    private var activeID: CGDirectDisplayID = 0
    private var origin: Origin?
    private var modeBook = BuiltInModeBook()

    var snapshot: Snapshot? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard handle != nil, activeID != 0, let origin else { return nil }
        return Snapshot(displayID: activeID, origin: origin)
    }

    var isActive: Bool { snapshot != nil }

    private var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    deinit {
        if let h = handle {
            handle = nil
            activeID = 0
            origin = nil
            UUVirtualDisplayDestroy(h)
        }
    }

    // MARK: - CoreGraphics Helpers

    private static func hidpiModes(for id: CGDirectDisplayID, includeNarrow: Bool = false) -> [CGDisplayMode] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] ?? []
        return modes.filter {
            guard $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height else { return false }
            if $0.isUsableForDesktopGUI() { return true }
            return includeNarrow && $0.width >= 480 && $0.height >= 800
        }
    }

    private static func captureLayout(for displays: [CGDirectDisplayID]) -> [DisplayPlacement] {
        displays.map { id in
            let b = CGDisplayBounds(id)
            return DisplayPlacement(
                displayID: id,
                x: Int32(b.origin.x.rounded()),
                y: Int32(b.origin.y.rounded()),
                width: Int32(max(1, b.width.rounded()))
            )
        }
    }

    private static func promoteVirtualDisplay(
        _ target: CGDirectDisplayID,
        savedLayout: [DisplayPlacement],
        mode: CGDisplayMode? = nil,
        targetWidthOverride: Int32? = nil
    ) -> Bool {
        let online = onlineDisplays()
        guard online.contains(target) else { return false }
        if mode == nil && CGMainDisplayID() == target { return true }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        if let mode {
            guard CGConfigureDisplayWithDisplayMode(config, target, mode, nil) == .success else {
                CGCancelDisplayConfiguration(config)
                return false
            }
        }
        let targetWidth = max(1, targetWidthOverride ?? Int32(CGDisplayBounds(target).width.rounded()))
        guard CGConfigureDisplayOrigin(config, target, 0, 0) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        // Shift existing physical displays right of the virtual display while preserving their relative layout.
        let minSavedX = savedLayout.map(\.x).min() ?? 0
        let shiftX = targetWidth - minSavedX
        let savedByID = Dictionary(uniqueKeysWithValues: savedLayout.map { ($0.displayID, $0) })
        var fallbackX = Int(targetWidth) + savedLayout.reduce(0) { max($0, Int($1.x - minSavedX + $1.width)) }
        for other in online where other != target {
            if let saved = savedByID[other] {
                _ = CGConfigureDisplayOrigin(config, other, saved.x + shiftX, saved.y)
            } else {
                let w = Int(max(1, CGDisplayBounds(other).width.rounded()))
                _ = CGConfigureDisplayOrigin(config, other, Int32(fallbackX), 0)
                fallbackX += w
            }
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func restoreLayout(previousMain: CGDirectDisplayID, savedLayout: [DisplayPlacement]) -> Bool {
        let online = onlineDisplays()
        guard online.contains(previousMain) else { return false }
        var widths: [CGDirectDisplayID: Int32] = [:]
        for id in online {
            widths[id] = Int32(max(1, CGDisplayBounds(id).width.rounded()))
        }
        let origins = computeRestoredOrigins(
            online: online,
            previousMain: previousMain,
            savedLayout: savedLayout,
            widths: widths
        )
        guard !origins.isEmpty else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for (id, x, y) in origins {
            if id == previousMain {
                guard CGConfigureDisplayOrigin(config, id, x, y) == .success else {
                    CGCancelDisplayConfiguration(config)
                    return false
                }
            } else {
                _ = CGConfigureDisplayOrigin(config, id, x, y)
            }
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
        lifecycleQueue.sync {
            guard !isClosed else { return nil }
            if let existing = snapshot {
                if Self.onlineDisplays().contains(existing.displayID) { return existing }
                deactivateLocked()
            }
            guard Self.isSupported else { return nil }

            let online = Self.onlineDisplays()
            let isHeadless = online.isEmpty || (online.count == 1 && Self.isHeadlessPlaceholder(online[0]))
            if !isHeadless && !allowPhysicalCoexist { return nil }

            let prevMain = CGMainDisplayID()
            let savedLayout = Self.captureLayout(for: online)
            let chosenOrigin: Origin = isHeadless ? .headless : .coexist(previousMain: prevMain, savedLayout: savedLayout)

            guard let created = createDisplay() else { return nil }
            let (newHandle, newID, book) = created

            // Wait up to 2s for WindowServer to bring the display online with HiDPI modes.
            var onlineReady = false
            for _ in 0..<40 {
                if isClosed {
                    UUVirtualDisplayDestroy(newHandle)
                    return nil
                }
                if Self.onlineDisplays().contains(newID), !Self.hidpiModes(for: newID).isEmpty {
                    onlineReady = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard onlineReady, !isClosed else {
                UUVirtualDisplayDestroy(newHandle)
                return nil
            }

            // Make our virtual display the temporary main display so UU captures it seamlessly.
            _ = Self.promoteVirtualDisplay(newID, savedLayout: savedLayout)
            for _ in 0..<20 {
                if isClosed { break }
                if CGMainDisplayID() == newID { break }
                Thread.sleep(forTimeInterval: 0.05)
            }

            if isClosed {
                if case .coexist(let prev, let layout) = chosenOrigin {
                    _ = Self.restoreLayout(previousMain: prev, savedLayout: layout)
                }
                UUVirtualDisplayDestroy(newHandle)
                return nil
            }

            stateLock.lock()
            handle = newHandle
            activeID = newID
            origin = chosenOrigin
            modeBook = book
            stateLock.unlock()
            return Snapshot(displayID: newID, origin: chosenOrigin)
        }
    }

    private func createDisplay(book: BuiltInModeBook = BuiltInModeBook()) -> (UnsafeMutableRawPointer, CGDirectDisplayID, BuiltInModeBook)? {
        let serial = Self.serialNum &+ serialSequence
        serialSequence &+= 1
        guard let h = Self.displayName.withCString({ cstr in
            UUVirtualDisplayCreate(Self.vendorID, Self.modelID, serial, cstr, Self.maxPixelsWide, Self.maxPixelsHigh)
        }) else { return nil }
        let id = UUVirtualDisplayGetID(h)
        guard id != 0, Self.pushModes(h, book.allModes) else {
            UUVirtualDisplayDestroy(h)
            return nil
        }
        return (h, id, book)
    }

    // MARK: - Swap-Recreate & In-Place Mode Update

    // Creates a fresh CGVirtualDisplay with a new displayID, applies the target 2x HiDPI mode,
    // promotes it to main, and destroys the previous virtual display (~150ms). Changing displayID
    // forces UURemoteServer's SCStream to restart at the exact new resolution with zero black borders.
    func recreateForMode(_ desired: Viewport, current: Viewport?) -> Snapshot? {
        lifecycleQueue.sync {
            guard !isClosed, let oldHandle = handle, activeID != 0, let currentOrigin = origin else { return nil }
            let oldID = activeID
            var nextBook = modeBook
            if !nextBook.allModes.contains(desired) {
                guard nextBook.include(desired, current: current) else { return nil }
            }
            guard let created = createDisplay(book: nextBook) else { return nil }
            let (newHandle, newID, updatedBook) = created
            guard newID != activeID else {
                UUVirtualDisplayDestroy(newHandle)
                return nil
            }

            var targetMode: CGDisplayMode?
            for _ in 0..<40 {
                if isClosed {
                    UUVirtualDisplayDestroy(newHandle)
                    return nil
                }
                if Self.onlineDisplays().contains(newID) {
                    let modes = Self.hidpiModes(for: newID, includeNarrow: desired.isPortrait || desired.width < 800)
                    if let matched = modes.filter({ $0.width == desired.width && $0.height == desired.height })
                        .min(by: { a, b in
                            if a.isUsableForDesktopGUI() != b.isUsableForDesktopGUI() {
                                return a.isUsableForDesktopGUI()
                            }
                            return abs(a.refreshRate - 60) < abs(b.refreshRate - 60)
                        }) {
                        targetMode = matched
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard let mode = targetMode, !isClosed else {
                UUVirtualDisplayDestroy(newHandle)
                return nil
            }

            let savedLayout: [DisplayPlacement] = {
                if case .coexist(_, let layout) = currentOrigin { return layout }
                return []
            }()
            // Configure target 2x HiDPI mode and promote newID to main in one atomic transaction.
            _ = Self.promoteVirtualDisplay(
                newID,
                savedLayout: savedLayout,
                mode: mode,
                targetWidthOverride: Int32(desired.width)
            )
            for _ in 0..<20 {
                if isClosed { break }
                if CGMainDisplayID() == newID { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard !isClosed else {
                if case .coexist(let prev, let layout) = currentOrigin {
                    _ = Self.restoreLayout(previousMain: prev, savedLayout: layout)
                }
                UUVirtualDisplayDestroy(newHandle)
                return nil
            }

            stateLock.lock()
            handle = newHandle
            activeID = newID
            modeBook = updatedBook
            stateLock.unlock()

            UUVirtualDisplayDestroy(oldHandle)
            // Wait briefly for WindowServer to remove the old virtual display from onlineDisplays().
            for _ in 0..<20 {
                if !Self.onlineDisplays().contains(oldID) { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return Snapshot(displayID: newID, origin: currentOrigin)
        }
    }

    // Adds a new HiDPI mode to the existing CGVirtualDisplay without tearing down the display.
    // Serialized with lifecycle teardown so the CGVirtualDisplay handle can never be freed mid-call.
    func ensureMode(_ desired: Viewport, current: Viewport?) -> Bool {
        lifecycleQueue.sync {
            guard !isClosed, let h = handle, activeID != 0 else { return false }
            return modeBook.includeIfApplied(desired, current: current) { modes in
                Self.pushModes(h, modes)
            }
        }
    }

    // MARK: - Safe Teardown / Handback

    // Releases the built-in virtual display cleanly and restores the previous main display & layout.
    func deactivate() {
        lifecycleQueue.sync {
            deactivateLocked()
        }
    }

    // Permanent teardown on app exit: aborts any in-flight activation poll immediately.
    func shutdown() {
        stateLock.lock()
        closed = true
        stateLock.unlock()
        lifecycleQueue.sync {
            deactivateLocked()
        }
    }

    private func deactivateLocked() {
        guard let h = handle else { return }
        let id = activeID
        let currentOrigin = origin

        switch currentOrigin {
        case .headless, .none:
            break

        case .coexist(let previousMain, let savedLayout):
            let online = Self.onlineDisplays()
            if online.contains(previousMain) && (CGMainDisplayID() == id || online.count > 1) {
                _ = Self.restoreLayout(previousMain: previousMain, savedLayout: savedLayout)
                for _ in 0..<16 {
                    if CGMainDisplayID() == previousMain { break }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }

        stateLock.lock()
        handle = nil
        activeID = 0
        origin = nil
        modeBook.reset()
        stateLock.unlock()

        UUVirtualDisplayDestroy(h)
    }
}
