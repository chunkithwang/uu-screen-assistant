import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

struct Viewport: Equatable, Hashable, Codable {
    let width: Int
    let height: Int
    init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    var label: String { "\(width) × \(height)" }
    var isPortrait: Bool { height > width }
    var valid: Bool {
        let minSide = min(width, height)
        let maxSide = max(width, height)
        return (360...8192).contains(minSide) && (640...8192).contains(maxSide)
    }
    var isVirtualModeRange: Bool {
        guard valid else { return false }
        if isPortrait {
            return (480...1600).contains(width) && (800...1440).contains(height)
        }
        return (1024...2560).contains(width) && (640...1600).contains(height)
    }

    // Stay within a usable desktop range, preserving the requested aspect.
    var desktop: Viewport? {
        guard valid else { return nil }
        let minW: Double = isPortrait ? 480 : 1024
        let minH: Double = isPortrait ? 800 : 640
        let maxW: Double = isPortrait ? 1600 : 2560
        let maxH: Double = isPortrait ? 1440 : 1600
        let low = max(minW / Double(width), minH / Double(height))
        let high = min(maxW / Double(width), maxH / Double(height))
        guard low <= high else { return nil }
        let scale = min(high,max(1,low))
        return Viewport(Int((Double(width)*scale).rounded()),Int((Double(height)*scale).rounded()))
    }

    // Match the video area, never the outer UU window. Aspect mismatch causes
    // letterboxing, scale mismatch affects the apparent size of the remote UI.
    func best(in options: [Viewport], current: Viewport) -> Viewport? {
        guard valid else { return nil }
        let choices = options.filter {
            guard $0.valid else { return false }
            if isPortrait {
                return ($0.isPortrait && $0.width >= 480 && $0.height >= 800) || ($0.width >= 1024 && $0.height >= 640)
            }
            return $0.width >= 1024 && $0.height >= 640
        }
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
        guard size.isVirtualModeRange, list.contains(base), !list.contains(size) else { return nil }
        var next = list
        // Preserve auto-generated tracking even if BetterDisplay reorders the resolution list;
        // if entries were manually added or removed, treat every entry as user owned.
        let sameEntries = history.map { $0.list.count == list.count && Set($0.list) == Set(list) } ?? false
        var generated = sameEntries ? history?.generated ?? [] : []
        if generated.count >= 16 {
            guard let old = generated.first(where: { $0 != current && $0 != base && next.contains($0) }) else { return nil }
            next.removeAll { $0 == old }
            generated.removeAll { $0 == old }
        }
        guard next.count < 64 else { return nil }
        return History(list:next+[size], generated:generated+[size])
    }

    // Forces a clean BetterDisplay VirtualScreen rebuild (new displayID) when switching to an
    // already-present resolution so UURemoteServer's SCStream re-initializes at the new size
    // instead of keeping the old capture aspect ratio. Never removes user-owned entries.
    static func refreshing(_ list: [Viewport], keeping size: Viewport, current: Viewport,
                           history: History?) -> History? {
        let base = Viewport(2560, 1440)
        guard size.valid, list.contains(base), list.contains(size), size != current else { return nil }
        var next = list
        let sameEntries = history.map { $0.list.count == list.count && Set($0.list) == Set(list) } ?? false
        var generated = sameEntries ? history?.generated ?? [] : []
        let sentinels = [Viewport(1024, 640), Viewport(1024, 642), Viewport(1024, 644)]

        if let activeSentinel = sentinels.first(where: { $0 != size && $0 != current && generated.contains($0) && next.contains($0) }) {
            next.removeAll { $0 == activeSentinel }
            generated.removeAll { $0 == activeSentinel }
            return History(list: next, generated: generated)
        }
        if let sentinel = sentinels.first(where: { $0 != size && $0 != current && !next.contains($0) }) {
            if generated.count >= 16 || next.count >= 64 {
                guard let old = generated.first(where: { $0 != current && $0 != size && $0 != base && next.contains($0) }) else { return nil }
                next.removeAll { $0 == old }
                generated.removeAll { $0 == old }
            }
            guard next.count < 64 else { return nil }
            return History(list: next + [sentinel], generated: generated + [sentinel])
        }
        if let old = generated.first(where: { $0 != current && $0 != size && $0 != base && next.contains($0) }) {
            next.removeAll { $0 == old }
            generated.removeAll { $0 == old }
            return History(list: next, generated: generated)
        }
        return nil
    }

    private static let betterDisplayPath = "/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay"
    static var isBetterDisplayInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: betterDisplayPath)
    }

    private static func command(_ operation: String, _ arg: String, tag: String, timeoutSeconds: TimeInterval = 3) -> String? {
        runCLI([operation, "-type=VirtualScreen", "-tagID=" + tag, arg], timeoutSeconds: timeoutSeconds)
    }

    static func runCLI(_ arguments: [String], timeoutSeconds: TimeInterval = 3) -> String? {
        guard FileManager.default.isExecutableFile(atPath: betterDisplayPath) else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: betterDisplayPath)
        p.arguments = arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        guard p.terminationStatus == 0, let result = String(data: data, encoding: .utf8),
              !result.contains("Failed") else { return nil }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    final class ApplyState {
        private let lock = NSLock()
        private let group = DispatchGroup()
        private var entered = false
        private var done = false
        private var ok = false
        private var process: Process?
        private var cancelled = false

        func begin() {
            lock.lock()
            if !entered {
                entered = true
                group.enter()
            }
            lock.unlock()
        }

        func attach(_ p: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            process = p
            return true
        }

        func finish(ok: Bool) {
            lock.lock()
            self.ok = ok
            self.done = true
            self.process = nil
            let shouldLeave = entered
            entered = false
            lock.unlock()
            if shouldLeave { group.leave() }
        }

        func wait(timeout: TimeInterval) {
            _ = group.wait(timeout: .now() + timeout)
        }

        func cancelAndWait(timeout: TimeInterval) {
            lock.lock()
            cancelled = true
            let p = process
            lock.unlock()
            if let p, p.isRunning { p.terminate() }
            _ = group.wait(timeout: .now() + timeout)
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        var failed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return done && !ok
        }
    }

    struct Plan {
        let next: History
        let file: URL
        let settings: DisplaySettings
        func record() {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(next) {
                try? data.write(to:file,options:.atomic)
            }
        }
        func applyAsync() -> ApplyState {
            let state = ApplyState()
            let listArg = "-resolutionList=" + encode(next.list)
            let tag = settings.virtualTag
            let plan = self
            state.begin()
            DispatchQueue.global(qos: .userInitiated).async {
                guard FileManager.default.isExecutableFile(atPath: betterDisplayPath) else {
                    state.finish(ok: false)
                    return
                }
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: betterDisplayPath)
                p.arguments = ["set", "-type=VirtualScreen", "-tagID=" + tag, listArg]
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                guard state.attach(p) else {
                    state.finish(ok: false)
                    return
                }
                do { try p.run() } catch {
                    state.finish(ok: false)
                    return
                }
                if state.isCancelled && p.isRunning {
                    p.terminate()
                }
                let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timeout.cancel()
                let text = String(data: data, encoding: .utf8) ?? ""
                let ok = p.terminationStatus == 0 && !text.contains("Failed")
                if ok { plan.record() }
                state.finish(ok: ok)
            }
            return state
        }
    }

    enum PrepareResult {
        case ready(Plan)
        case skipped(String)
    }

    static func prepareRefresh(_ size: Viewport, current: Viewport, dir: URL, settings: DisplaySettings = .local) -> PrepareResult {
        let config = settings
        let file = dir.appendingPathComponent("virtual-modes-\(config.virtualTag).json")
        let history = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(History.self,from:$0) }
        guard command("get","-virtualScreenVendorNumber", tag: config.virtualTag) == String(config.virtualVendor),
              command("get","-virtualScreenModelNumber", tag: config.virtualTag) == String(config.virtualModel) else {
            return .skipped("虚拟屏标识不匹配或 BetterDisplay 未响应")
        }
        guard command("get","-useResolutionList", tag: config.virtualTag) == "on" else {
            return .skipped("BetterDisplay 未开启自定义分辨率列表")
        }
        guard command("get","-virtualScreenHiDPI", tag: config.virtualTag) == "on" else {
            return .skipped("BetterDisplay 未开启虚拟屏 HiDPI")
        }
        guard let raw = command("get","-resolutionList", tag: config.virtualTag), let list = parse(raw) else {
            return .skipped("无法读取 BetterDisplay 分辨率列表")
        }
        guard list.contains(Viewport(2560, 1440)), list.contains(size) else {
            return .skipped("自定义列表缺少目标模式")
        }
        guard let next = refreshing(list, keeping: size, current: current, history: history) else {
            return .skipped("无法构造虚拟屏刷新列表")
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let backup = dir.appendingPathComponent("virtual-modes-\(config.virtualTag)-original.txt")
        if !FileManager.default.fileExists(atPath:backup.path) {
            do { try Data(encode(list).utf8).write(to:backup,options:.withoutOverwriting) }
            catch { return .skipped("无法备份原始分辨率列表") }
        }
        return .ready(Plan(next:next,file:file,settings:config))
    }

    static func prepareDetailed(_ size: Viewport, current: Viewport, dir: URL, settings: DisplaySettings = .local) -> PrepareResult {
        let config = settings
        let file = dir.appendingPathComponent("virtual-modes-\(config.virtualTag).json")
        let history = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(History.self,from:$0) }
        guard command("get","-virtualScreenVendorNumber", tag: config.virtualTag) == String(config.virtualVendor),
              command("get","-virtualScreenModelNumber", tag: config.virtualTag) == String(config.virtualModel) else {
            return .skipped("虚拟屏标识不匹配或 BetterDisplay 未响应")
        }
        guard command("get","-useResolutionList", tag: config.virtualTag) == "on" else {
            return .skipped("BetterDisplay 未开启自定义分辨率列表")
        }
        guard command("get","-virtualScreenHiDPI", tag: config.virtualTag) == "on" else {
            return .skipped("BetterDisplay 未开启虚拟屏 HiDPI")
        }
        guard let raw = command("get","-resolutionList", tag: config.virtualTag), let list = parse(raw) else {
            return .skipped("无法读取 BetterDisplay 分辨率列表")
        }
        guard list.contains(Viewport(2560, 1440)) else {
            return .skipped("自定义列表中缺少 2560 × 1440")
        }
        if list.contains(size) {
            return .skipped("列表已有 \(size.label) 但系统未提供 2× HiDPI")
        }
        guard let next = extending(list,with:size,current:current,history:history) else {
            return .skipped(list.count >= 64 ? "自定义列表已达 64 项上限" : "尺寸超出动态生成范围")
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let backup = dir.appendingPathComponent("virtual-modes-\(config.virtualTag)-original.txt")
        if !FileManager.default.fileExists(atPath:backup.path) {
            do { try Data(encode(list).utf8).write(to:backup,options:.withoutOverwriting) }
            catch { return .skipped("无法备份原始分辨率列表") }
        }
        return .ready(Plan(next:next,file:file,settings:config))
    }
}

// Identifies a BetterDisplay-managed VirtualScreen when no guard.py daemon is installed.
// Only matches when that VirtualScreen is the sole online main display.
struct StandaloneVirtualProbe {
    enum Result: Equatable {
        case matched(DisplaySettings)
        case multipleDisplays
        case notVirtual
        case betterDisplayMissing
    }

    private struct Identifier: Decodable {
        let deviceType: String?
        let displayID: String?
        let tagID: String?
        let vendor: String?
        let model: String?
    }

    private struct Cache {
        let displayID: CGDirectDisplayID
        let vendor: UInt32
        let model: UInt32
        let result: Result
        let updatedAt: Double
    }

    private var cache: Cache?

    static func parseIdentifiers(_ raw: String, displayID: CGDirectDisplayID, vendor: UInt32, model: UInt32) -> DisplaySettings? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count < 262_144 else { return nil }
        let wrapped = trimmed.hasPrefix("[") ? trimmed : "[\(trimmed)]"
        guard let data = wrapped.data(using: .utf8),
              let items = try? JSONDecoder().decode([Identifier].self, from: data) else { return nil }
        for item in items {
            guard item.deviceType == "VirtualScreen",
                  let tag = item.tagID, tag.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
                  let itemDisplay = item.displayID.flatMap({ UInt32($0) }), itemDisplay != 0, itemDisplay == displayID,
                  let itemVendor = item.vendor.flatMap({ UInt32($0) }), itemVendor == vendor,
                  let itemModel = item.model.flatMap({ UInt32($0) }), itemModel == model else { continue }
            return DisplaySettings(virtualTag: tag, virtualVendor: vendor, virtualModel: model)
        }
        return nil
    }

    mutating func detect(now: Double = ProcessInfo.processInfo.systemUptime) -> Result {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return .notVirtual }
        if count > 1 { return .multipleDisplays }
        guard count == 1 else { return .notVirtual }
        let mainID = CGMainDisplayID()
        guard CGDisplayIsMain(mainID) != 0 else { return .notVirtual }
        let vendor = CGDisplayVendorNumber(mainID)
        let model = CGDisplayModelNumber(mainID)
        if let cache, cache.displayID == mainID, cache.vendor == vendor, cache.model == model {
            let ttl: Double = {
                if case .matched = cache.result { return 30 }
                return 5
            }()
            if (0..<ttl).contains(now - cache.updatedAt) {
                return cache.result
            }
        }
        let result: Result
        if !FileManager.default.isExecutableFile(atPath: "/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay") {
            result = .betterDisplayMissing
        } else if let raw = VirtualModes.runCLI(["get", "-identifiers"]),
                  let matched = Self.parseIdentifiers(raw, displayID: mainID, vendor: vendor, model: model) {
            result = .matched(matched)
        } else {
            result = .notVirtual
        }
        cache = Cache(displayID: mainID, vendor: vendor, model: model, result: result, updatedAt: now)
        return result
    }

    mutating func reset() {
        cache = nil
    }
}

enum VirtualResize {
    struct Status: Decodable {
        let updatedAt: Double
        let trusted: Bool
        let controllers: Int?
        let outbound: Bool?
        let phase: String
        let controllerNames: [String]?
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

    static func uuInboundDisplayAssertion() -> Bool {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let dict = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        for (_, list) in dict {
            for item in list {
                let proc = item["Process Name"] as? String ?? ""
                let type = item["AssertType"] as? String ?? ""
                let name = item["AssertName"] as? String ?? ""
                if proc.contains("UURemoteServer")
                    && type == "PreventUserIdleDisplaySleep"
                    && name.contains("UURemote Disable Display Sleep") {
                    return true
                }
            }
        }
        return false
    }

    static func evaluateStandaloneInbound(
        sample: ReaderFiles.Sample?,
        session: UUID?,
        now: TimeInterval,
        allowTransientUnknown: Bool,
        hasDisplayAssertion: () -> Bool
    ) -> Bool {
        if let session, let sample, sample.session == session {
            guard sample.trusted else { return false }
            if sample.valid(for: session, at: now) {
                if let controllers = sample.controllers { return controllers == 1 }
                return allowTransientUnknown || hasDisplayAssertion()
            }
            if (0...8).contains(now - sample.updated) {
                if let controllers = sample.controllers {
                    return allowTransientUnknown && controllers == 1
                }
                return allowTransientUnknown || hasDisplayAssertion()
            }
        }
        return allowTransientUnknown && hasDisplayAssertion()
    }

    static func onlyVirtual(_ id: CGDirectDisplayID, settings: DisplaySettings = .local) -> Bool {
        var count: UInt32 = 0
        return CGGetOnlineDisplayList(0, nil, &count) == .success && count == 1
            && CGDisplayIsMain(id) != 0 && CGDisplayVendorNumber(id) == settings.virtualVendor && CGDisplayModelNumber(id) == settings.virtualModel
    }

    enum Authority {
        case guardService
        case standaloneVirtual(
            settings: DisplaySettings,
            sessionStamp: Date,
            isInbound: (_ allowTransientUnknown: Bool) -> Bool
        )
        case builtInVirtual(
            manager: BuiltInVirtualDisplay,
            snapshot: BuiltInVirtualDisplay.Snapshot,
            sessionStamp: Date,
            guardDir: URL?,
            isInbound: (_ allowTransientUnknown: Bool) -> Bool
        )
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

    private static func setDisplayMode(_ id: CGDirectDisplayID, mode: CGDisplayMode) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        // Use session scope instead of CGDisplaySetDisplayMode (kCGSConfigureForAppOnly)
        // so macOS does not snap the virtual screen back to 2560x1440 when the panel restarts.
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    static func apply(_ size: Viewport, in dir: URL, attempts: inout Attempts, authority: Authority = .guardService, sourceLabel: String = "窗口", resolved: (Viewport) -> Void, beforeChange: () -> Bool = { true }) -> String {
        let waiting = "等待单台设备通过 UU 连入，且虚拟屏已接管"
        let settings: DisplaySettings?
        let builtInManager: BuiltInVirtualDisplay?
        let builtInSnapshot: BuiltInVirtualDisplay.Snapshot?
        let sessionStamp: Date
        let isPermitted: (_ allowTransientUnknown: Bool) -> Bool
        var lockFD: Int32 = -1
        func releaseLock() {
            if lockFD >= 0 {
                close(lockFD)
                lockFD = -1
            }
        }
        defer { releaseLock() }

        switch authority {
        case .guardService:
            guard size.valid, active(dir) else { return waiting }
            let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { return waiting }
            lockFD = fd
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return "正在切换显示器，稍后重试" }
            guard let stamp = try? dir.appendingPathComponent("session.json").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return waiting }
            settings = .local
            builtInManager = nil
            builtInSnapshot = nil
            sessionStamp = stamp
            isPermitted = { _ in active(dir) }
        case .standaloneVirtual(let target, let stamp, let isInbound):
            guard size.valid, isInbound(false) else { return waiting }
            settings = target
            builtInManager = nil
            builtInSnapshot = nil
            sessionStamp = stamp
            isPermitted = isInbound
        case .builtInVirtual(let manager, let snapshot, let stamp, let guardDir, let isInbound):
            guard size.valid else { return waiting }
            if let guardDir {
                guard active(guardDir) else { return waiting }
                let fd = open(guardDir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
                guard fd >= 0 else { return waiting }
                lockFD = fd
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return "正在切换显示器，稍后重试" }
                guard active(guardDir) else { return waiting }
            } else {
                guard isInbound(false) else { return waiting }
            }
            settings = nil
            builtInManager = manager
            builtInSnapshot = snapshot
            sessionStamp = stamp
            isPermitted = guardDir != nil ? { _ in active(guardDir!) } : isInbound
        }

        var activeBuiltInSnapshot = builtInSnapshot
        func displayValid(_ candidate: CGDirectDisplayID) -> Bool {
            if let snap = activeBuiltInSnapshot {
                guard candidate == snap.displayID, BuiltInVirtualDisplay.isBuiltIn(candidate) else { return false }
                let online = BuiltInVirtualDisplay.onlineDisplays()
                guard online.contains(candidate) else { return false }
                if snap.requireSoleDisplay {
                    return online.count == 1 && CGMainDisplayID() == candidate
                }
                return true
            }
            guard let settings else { return false }
            return onlyVirtual(candidate, settings: settings)
        }

        var id = activeBuiltInSnapshot?.displayID ?? CGMainDisplayID()
        guard isPermitted(false), displayValid(id), var previous = CGDisplayCopyDisplayMode(id) else { return waiting }
        let desired = size.desktop ?? size
        let allowNarrowModes = desired.isPortrait || desired.width < 800
        func points(_ m: CGDisplayMode) -> Viewport { Viewport(m.width, m.height) }
        func hidpi(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
            let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
            let modes = CGDisplayCopyAllDisplayModes(display, opts) as? [CGDisplayMode] ?? []
            return modes.filter {
                guard $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height else { return false }
                if $0.isUsableForDesktopGUI() { return true }
                return allowNarrowModes && $0.width >= 480 && $0.height >= 800
            }
        }
        var matches = hidpi(id)
        guard !matches.isEmpty else { return waiting }
        let fresh = attempts.allow(size, session: sessionStamp)
        var announced = false
        func begin() -> Bool {
            guard isPermitted(false), displayValid(id) else { return false }
            if !announced {
                guard beforeChange() else { return false }
                announced = true
                Thread.sleep(forTimeInterval:0.06)
            }
            return isPermitted(false) && displayValid(id)
        }
        func runBetterDisplayRebuild(_ plan: VirtualModes.Plan, requireNewDisplayID: Bool) -> Bool? {
            let applyState = plan.applyAsync()
            // The transient WindowServer/UU fallback display must never receive mode writes.
            // Poll at 50ms concurrently with the BetterDisplay CLI (up to 8s, since BetterDisplay
            // virtual screen rebuilds can take 4-5s on some machines) so we switch off its default
            // 2560x1440 as soon as the rebuilt display appears.
            let originalID = id
            var ready = 0
            for tick in 0..<160 {
                Thread.sleep(forTimeInterval:0.05)
                guard isPermitted(true) else {
                    applyState.cancelAndWait(timeout: 0.6)
                    return nil
                }
                let candidate = CGMainDisplayID()
                guard onlyVirtual(candidate, settings: settings!), let observed = CGDisplayCopyDisplayMode(candidate) else {
                    ready = 0
                    continue
                }
                if requireNewDisplayID && candidate == originalID {
                    ready = 0
                    if applyState.failed && tick >= 20 { break }
                    continue
                }
                let available = hidpi(candidate)
                guard available.contains(where:{ points($0) == desired }) else {
                    ready = 0
                    // Only bail early if the CLI explicitly failed AND the display never rebuilt.
                    if applyState.failed && candidate == originalID && tick >= 20 { break }
                    continue
                }
                ready = candidate == id ? ready+1 : 1
                id = candidate
                previous = observed
                matches = available
                if ready >= 2 { break }
            }
            guard ready >= 2 else {
                applyState.wait(timeout: 2.0)
                return false
            }
            applyState.wait(timeout: 1.5)
            plan.record()
            return true
        }
        var skipReason: String? = nil
        var rebuilt = false
        let modeChanged = points(previous) != desired
        if fresh, size.desktop != nil {
            if let manager = builtInManager {
                if modeChanged {
                    // Swap to a freshly created CGVirtualDisplay (new displayID) so UURemoteServer's
                    // SCStream restarts cleanly at the exact target dimensions instead of keeping
                    // the previous aspect ratio and producing black borders.
                    guard begin() else { attempts.lastDeferred(); return waiting }
                    if let newSnap = manager.recreateForMode(desired, current: points(previous)) {
                        activeBuiltInSnapshot = newSnap
                        id = newSnap.displayID
                        matches = hidpi(id)
                        if let observed = CGDisplayCopyDisplayMode(id) { previous = observed }
                        rebuilt = true
                    } else if !matches.contains(where: { points($0) == desired }) {
                        // Fallback to in-place mode registration if swap creation fails.
                        if manager.ensureMode(desired, current: points(previous)) {
                            var found = false
                            for _ in 0..<60 {
                                Thread.sleep(forTimeInterval: 0.025)
                                guard isPermitted(true), displayValid(id) else { return waiting }
                                let available = hidpi(id)
                                if available.contains(where: { points($0) == desired }) {
                                    matches = available
                                    if let observed = CGDisplayCopyDisplayMode(id) { previous = observed }
                                    found = true
                                    break
                                }
                            }
                            if !found {
                                skipReason = "内置虚拟屏未能提供 \(desired.label) 2× HiDPI"
                            }
                        } else {
                            skipReason = "内置虚拟屏无法写入自定义模式"
                        }
                    }
                }
            } else if let settings {
                let hasDesired = matches.contains(where: { points($0) == desired })
                if !hasDesired {
                    guard attempts.canBuild(now:ProcessInfo.processInfo.systemUptime) else {
                        attempts.lastDeferred()
                        return "等待窗口尺寸稳定后再创建虚拟屏模式"
                    }
                    switch VirtualModes.prepareDetailed(desired,current:points(previous),dir:dir,settings:settings) {
                    case .skipped(let reason):
                        skipReason = reason
                    case .ready(let plan):
                        guard begin() else { attempts.lastDeferred(); return waiting }
                        guard let ok = runBetterDisplayRebuild(plan, requireNewDisplayID: false) else { return waiting }
                        guard ok else { return "未确认新增模式，保留当前画面，不重复重建" }
                        rebuilt = true
                    }
                } else if modeChanged {
                    // Target mode already exists, but UURemoteServer's SCStream does not update its
                    // capture dimensions on an in-place CGDisplayMode change. Trigger a clean
                    // BetterDisplay VirtualScreen refresh (new displayID) so SCStream re-initializes
                    // at 1:1 native resolution without 4-sided black borders or stale-frame flicker.
                    guard attempts.canBuild(now: ProcessInfo.processInfo.systemUptime) else {
                        attempts.lastDeferred()
                        return "等待窗口尺寸稳定后再切换虚拟屏模式"
                    }
                    if case .ready(let plan) = VirtualModes.prepareRefresh(desired, current: points(previous), dir: dir, settings: settings) {
                        guard begin() else { attempts.lastDeferred(); return waiting }
                        guard let ok = runBetterDisplayRebuild(plan, requireNewDisplayID: true) else { return waiting }
                        if ok { rebuilt = true }
                    }
                }
            }
        }
        guard let target = desired.best(in: matches.map(points), current: points(previous)),
              let mode = matches.filter({ points($0) == target }).min(by: { a, b in
                  if a.isUsableForDesktopGUI() != b.isUsableForDesktopGUI() {
                      return a.isUsableForDesktopGUI()
                  }
                  return abs(a.refreshRate - 60) < abs(b.refreshRate - 60)
              }) else {
            return "没有可用的 HiDPI 模式"
        }
        let reasonSuffix = (target != desired && skipReason != nil) ? " · \(skipReason!)" : ""
        let label = "\(sourceLabel) \(size.label) → 虚拟屏 \(target.label) HiDPI" + (target == size ? "（精确）" : "（近似）") + reasonSuffix
        func holdForStreamRefitIfRebuilt() {
            guard rebuilt else { return }
            // After a virtual screen rebuild/swap, UURemoteServer's SCStream stops with
            // frameStatus=7 and restarts at the new display resolution (~2-2.5s total).
            for _ in 0..<14 {
                Thread.sleep(forTimeInterval: 0.10)
                if !isPermitted(true) { break }
            }
        }
        if points(previous) == target && previous.pixelWidth == mode.pixelWidth {
            releaseLock()
            holdForStreamRefitIfRebuilt()
            resolved(target)
            return label
        }
        // On periodic heartbeats, don't rebuild virtual screen modes, but do switch
        // if an exact matching HiDPI mode is already available (e.g. finished rebuilding slightly late).
        if !fresh && target != desired {
            resolved(points(previous))
            return "\(sourceLabel) \(size.label) · 保留虚拟屏 \(points(previous).label)，等待窗口尺寸变化"
        }
        guard begin() else { return waiting }
        guard setDisplayMode(id, mode: mode) else { return "虚拟屏模式切换失败" }
        var confirmed = 0
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.10)
            guard isPermitted(true), displayValid(id) else { return waiting }
            if let after = CGDisplayCopyDisplayMode(id), points(after) == target && after.pixelWidth == mode.pixelWidth {
                confirmed += 1
                if confirmed == 2 {
                    // Mode is confirmed and no further display writes will happen; release the guard
                    // lock before the StarFlight refit hold so disconnect recovery is never delayed.
                    releaseLock()
                    holdForStreamRefitIfRebuilt()
                    resolved(target)
                    return label
                }
            } else { confirmed = 0 }
        }
        // A slow or stale read must not cause a second display reconfiguration.
        return "分辨率尚未稳定，稍后重新读取"
    }
}
