import SwiftUI
import Sparkle
import AppKit
import Combine
import CoreGraphics
import Foundation

@_silgen_name("UUCapsRead") func UUCapsRead(_ value: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("UUCapsSet") func UUCapsSet(_ value: Int32) -> Int32

// MARK: - Domain & UI Models

enum PanelTab: String, CaseIterable, Identifiable {
    case overview
    case sync

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "显示器"
        case .sync: return "窗口同步"
        }
    }
    var icon: String {
        switch self {
        case .overview: return "display.2"
        case .sync: return "rectangle.connected.to.line.below"
        }
    }
}

final class NavigationState: ObservableObject {
    @Published var tab: PanelTab = .overview
}

enum ConnectionDirection: Equatable {
    case unknown
    case idle
    case inbound(Int)
    case outbound
    case both

    var label: String {
        switch self {
        case .unknown: return "连接方向待确认"
        case .idle: return "当前无远程会话"
        case .inbound(let count): return count > 1 ? "\(count) 台设备控制本机" : "其他设备控制本机"
        case .outbound: return "本机控制其他设备"
        case .both: return "本机被控，同时控制其他设备"
        }
    }

    var icon: String {
        switch self {
        case .unknown: return "questionmark.circle"
        case .idle: return "minus.circle"
        case .inbound: return "arrow.down.left.circle.fill"
        case .outbound: return "arrow.up.right.circle.fill"
        case .both: return "arrow.left.arrow.right.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .unknown: return .secondary
        case .idle: return .secondary
        case .inbound: return .green
        case .outbound: return .accentColor
        case .both: return .orange
        }
    }
}

struct DisplayInfo: Identifiable, Equatable {
    let id: Int
    let name: String
    let icon: String
    let online: Bool
    let isMain: Bool
    let resolution: String?
    let isHiDPI: Bool

    static let placeholders: [DisplayInfo] = [
        DisplayInfo(id: 0, name: "Studio Display", icon: "display", online: false, isMain: false, resolution: nil, isHiDPI: false),
        DisplayInfo(id: 1, name: "U2790B", icon: "rectangle.portrait", online: false, isMain: false, resolution: nil, isHiDPI: false),
        DisplayInfo(id: 2, name: "UU 虚拟屏", icon: "rectangle.on.rectangle", online: false, isMain: false, resolution: nil, isHiDPI: false)
    ]
}

struct ActivityEvent: Identifiable, Equatable {
    enum Severity: Equatable {
        case info, success, warning

        var color: Color {
            switch self {
            case .info: return .secondary
            case .success: return .green
            case .warning: return .orange
            }
        }
    }

    let id: String
    let fullTimestamp: String
    let shortTimestamp: String
    let message: String
    let severity: Severity
}

// MARK: - Display Guard Model

final class Model: ObservableObject {
    @Published var headline = "正在读取状态…"
    @Published var details = ""
    @Published var direction: ConnectionDirection = .unknown
    @Published var displayInfos: [DisplayInfo] = DisplayInfo.placeholders
    @Published var hasLoadedDisplays = false
    @Published var activityEvents: [ActivityEvent] = []
    @Published var guardAlive = false
    @Published var dogAlive = false
    @Published var error = ""
    @Published var paused = false
    @Published var busy = false
    @Published var busyAction: String? = nil
    @Published var login = false
    @Published var running = false
    @Published var caps: Bool? = nil
    @Published var capsFlag: Bool? = nil
    @Published var capsError = ""
    @Published var capsBusy = false
    @Published var isRefreshing = false
    @Published var lastRefreshed: Date? = nil

    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/UUDisplayGuard")
    let labels = ["local.uudisplay.guard", "local.uudisplay.watchdog", "local.uudisplay.panel"]
    var timer: Timer?
    private var refreshing = false
    private var capsGeneration = 0

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func command(_ executable: String, _ args: [String], timeout: Double = 15) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let killer = DispatchWorkItem {
                if p.isRunning { p.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    func refresh(manual: Bool = false) {
        guard !refreshing else { return }
        refreshing = true
        if manual {
            DispatchQueue.main.async { self.isRefreshing = true }
        }
        let dir = self.dir
        let labels = self.labels
        let generation = self.capsGeneration

        DispatchQueue.global(qos: .utility).async {
            var capsRaw: Int32 = 0
            let capsResult = UUCapsRead(&capsRaw)
            let capsState: Bool? = capsResult == 0 ? capsRaw != 0 : nil
            let capsFlag = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)

            let fm = FileManager.default
            let p = fm.fileExists(atPath: dir.appendingPathComponent("paused").path)
            let session = fm.fileExists(atPath: dir.appendingPathComponent("session.json").path)
            let h = (try? fm.attributesOfItem(atPath: dir.appendingPathComponent("heartbeat").path)[.modificationDate]) as? Date
            let fresh = h.map { Date().timeIntervalSince($0) < 30 } ?? false

            let guardStatus = self.command("/bin/launchctl", ["list", labels[0]])
            let dog = self.command("/bin/launchctl", ["list", labels[1]])
            let enabledResult = self.command("/bin/launchctl", ["print-disabled", "gui/\(getuid())"])
            let enabled = enabledResult.1
            let allEnabled = enabledResult.0 == 0 && labels.allSatisfy {
                !enabled.contains("\"\($0)\" => disabled")
                    && fm.fileExists(atPath: fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\($0).plist").path)
            }

            let log = (try? String(contentsOf: dir.appendingPathComponent("guard.log"), encoding: .utf8)) ?? ""
            let statusData = (try? Data(contentsOf: dir.appendingPathComponent("status.json"))) ?? Data()
            let status = (try? JSONSerialization.jsonObject(with: statusData)) as? [String: Any] ?? [:]
            let statusTime = status["updatedAt"] as? Double ?? 0
            let statusFresh = fresh && !p && Date().timeIntervalSince1970 - statusTime >= 0 && Date().timeIntervalSince1970 - statusTime < 30
            let trusted = statusFresh && status["trusted"] as? Bool == true
            let incoming: Int? = trusted ? status["controllers"] as? Int : nil
            let outbound: Bool? = trusted ? status["outbound"] as? Bool : nil
            let phase = statusFresh ? status["phase"] as? String : nil
            let reason = status["reason"] as? String

            let directionState: ConnectionDirection = {
                if !trusted { return .unknown }
                if (incoming ?? 0) > 0 && outbound == true { return .both }
                if let count = incoming, count > 0 { return .inbound(count) }
                if outbound == true { return .outbound }
                if incoming == 0 && outbound == false { return .idle }
                return .unknown
            }()

            let translations: [(String, String, ActivityEvent.Severity)] = [
                ("remote virtual session active", "远程会话已切换到虚拟屏", .success),
                ("physical displays restored", "实体屏已恢复", .success),
                ("displays sleeping after UU disconnect", "远程断开后显示器已休眠", .info),
                ("automation resumed", "自动切换已恢复", .success),
                ("restore incomplete", "显示器恢复未完成，正在等待处理", .warning),
                ("transition error", "自动切换遇到问题", .warning),
                ("recovering unfinished session", "正在恢复未完成的会话", .info)
            ]

            var occurrences: [String: Int] = [:]
            let parsedEvents: [ActivityEvent] = log.split(separator: "\n").compactMap { line -> ActivityEvent? in
                guard let match = translations.first(where: { line.contains($0.0) }) else { return nil }
                let fullTS = String(line.prefix(19))
                let shortTS = fullTS.count >= 19 ? String(fullTS.dropFirst(5)) : fullTS
                let key = "\(fullTS)\u{1f}\(match.1)"
                let seq = occurrences[key, default: 0]
                occurrences[key] = seq + 1
                return ActivityEvent(
                    id: "\(key)\u{1f}\(seq)",
                    fullTimestamp: fullTS,
                    shortTimestamp: shortTS,
                    message: match.1,
                    severity: match.2
                )
            }.suffix(8).reversed()

            var count: UInt32 = 0
            CGGetOnlineDisplayList(0, nil, &count)
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetOnlineDisplayList(count, &ids, &count)

            let entries: [(String, String, (CGDirectDisplayID) -> Bool)] = [
                ("Studio Display", "display", { CGDisplayVendorNumber($0) == 1552 && CGDisplayModelNumber($0) == 44614 }),
                ("U2790B", "rectangle.portrait", { CGDisplayVendorNumber($0) == 1507 && CGDisplayModelNumber($0) == 10128 }),
                ("UU 虚拟屏", "rectangle.on.rectangle", {
                    BuiltInVirtualDisplay.isBuiltIn($0)
                        || (CGDisplayVendorNumber($0) == DisplaySettings.local.virtualVendor
                            && CGDisplayModelNumber($0) == DisplaySettings.local.virtualModel)
                })
            ]

            let infos: [DisplayInfo] = entries.enumerated().map { index, entry in
                let (name, icon, matcher) = entry
                if let displayID = ids.first(where: matcher) {
                    let isMain = CGDisplayIsMain(displayID) != 0
                    var resolutionText: String? = nil
                    var isHiDPI = false
                    if let mode = CGDisplayCopyDisplayMode(displayID) {
                        resolutionText = "\(mode.width) × \(mode.height)"
                        isHiDPI = mode.pixelWidth == 2 * mode.width && mode.pixelHeight == 2 * mode.height
                    }
                    return DisplayInfo(
                        id: index,
                        name: name,
                        icon: icon,
                        online: true,
                        isMain: isMain,
                        resolution: resolutionText,
                        isHiDPI: isHiDPI
                    )
                }
                return DisplayInfo(
                    id: index,
                    name: name,
                    icon: icon,
                    online: false,
                    isMain: false,
                    resolution: nil,
                    isHiDPI: false
                )
            }

            let guardAlive = guardStatus.0 == 0 && guardStatus.1.contains("\"PID\"") && fresh
            let dogAlive = dog.0 == 0 && dog.1.contains("\"PID\"")
            let run = guardAlive && dogAlive
            let virtualOnline = ids.contains {
                BuiltInVirtualDisplay.isBuiltIn($0)
                    || (CGDisplayVendorNumber($0) == DisplaySettings.local.virtualVendor
                        && CGDisplayModelNumber($0) == DisplaySettings.local.virtualModel)
            }
            let title = !guardAlive && !dogAlive ? "未启动"
                : !run ? "需要处理"
                : p ? "已暂停"
                : session && phase == "restoring" ? "正在恢复显示器"
                : session && phase == "connecting" ? "正在切换显示器"
                : session && trusted && (incoming ?? 0) > 0 && virtualOnline ? "远程连接中"
                : session ? "连接状态待确认"
                : "运行中"

            let physicalOnline = ids.contains {
                (CGDisplayVendorNumber($0) == 1552 && CGDisplayModelNumber($0) == 44614)
                    || (CGDisplayVendorNumber($0) == 1507 && CGDisplayModelNumber($0) == 10128)
            }
            let info = !run ? "后台服务未运行或心跳已过期。"
                : p && reason == "transition_failed" ? "自动切换未完成，已暂停。可先恢复双屏后重试。"
                : p && reason == "restore_failed" ? "显示器恢复未完成，已暂停。请先恢复双屏。"
                : p ? "自动切换已暂停，可随时恢复。"
                : session && phase == "active" && virtualOnline && !physicalOnline ? "正在使用虚拟屏，实体屏已关闭。"
                : session ? "显示器切换或恢复正在进行。"
                : "正在等待其他设备控制本机。"

            DispatchQueue.main.async {
                self.refreshing = false
                self.isRefreshing = false
                self.lastRefreshed = Date()
                if !self.capsBusy && generation == self.capsGeneration {
                    self.caps = capsState
                    self.capsFlag = capsFlag
                }
                self.guardAlive = guardAlive
                self.dogAlive = dogAlive
                self.running = run
                self.paused = p
                self.headline = title
                self.details = info
                self.activityEvents = parsedEvents
                self.displayInfos = infos
                self.hasLoadedDisplays = true
                self.direction = directionState
                self.login = allEnabled
            }
        }
    }

    func action(_ name: String) {
        guard !busy else { return }
        busy = true
        busyAction = name
        error = ""

        DispatchQueue.global(qos: .userInitiated).async {
            var result: (Int32, String) = (0, "")
            if name == "restore" {
                let hasSnapshot = FileManager.default.fileExists(atPath: self.dir.appendingPathComponent("session.json").path)
                var count: UInt32 = 0
                CGGetOnlineDisplayList(0, nil, &count)
                var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
                CGGetOnlineDisplayList(count, &ids, &count)
                let anyPhysical = ids.contains {
                    (CGDisplayVendorNumber($0) == 1552 && CGDisplayModelNumber($0) == 44614)
                        || (CGDisplayVendorNumber($0) == 1507 && CGDisplayModelNumber($0) == 10128)
                }
                if !hasSnapshot && !anyPhysical {
                    result = (-1, "没有可用的恢复记录，请打开 BetterDisplay 重新连接实体屏。")
                } else {
                    result = self.command("/usr/bin/python3", [self.dir.appendingPathComponent("guard.py").path, "restore"], timeout: 240)
                }
            }
            if name == "resume" {
                let bd = "/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay"
                let setting = self.command("/usr/bin/defaults", ["read", "pro.betterdisplay.BetterDisplay", "displayAllowDisconnectAll"])
                let virtual = self.command(bd, ["get", "-tagID=" + DisplaySettings.local.virtualTag, "-identifiers"])
                var count: UInt32 = 0
                CGGetOnlineDisplayList(0, nil, &count)
                var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
                CGGetOnlineDisplayList(count, &ids, &count)
                let physical = ids.contains {
                    (CGDisplayVendorNumber($0) == 1552 && CGDisplayModelNumber($0) == 44614)
                        || (CGDisplayVendorNumber($0) == 1507 && CGDisplayModelNumber($0) == 10128)
                }
                let snapshot = FileManager.default.fileExists(atPath: self.dir.appendingPathComponent("session.json").path)
                if setting.0 != 0 || setting.1.trimmingCharacters(in: .whitespacesAndNewlines) != "1" || virtual.0 != 0 || (!physical && !snapshot) {
                    result = (-1, "请检查 BetterDisplay 的虚拟屏和连接设置。")
                } else {
                    result = self.command("/usr/bin/python3", [self.dir.appendingPathComponent("guard.py").path, "resume"], timeout: 240)
                }
            }
            if name == "start" {
                let domain = "gui/\(getuid())"
                let disabled = self.command("/bin/launchctl", ["print-disabled", domain]).1
                for label in self.labels.prefix(2) {
                    if self.command("/bin/launchctl", ["list", label]).1.contains("\"PID\"") { continue }
                    let wasDisabled = disabled.contains("\"\(label)\" => disabled")
                    if wasDisabled { _ = self.command("/bin/launchctl", ["enable", "\(domain)/\(label)"]) }
                    let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist").path
                    var r = self.command("/bin/launchctl", ["kickstart", "\(domain)/\(label)"])
                    if r.0 != 0 { r = self.command("/bin/launchctl", ["bootstrap", domain, path]) }
                    if wasDisabled { _ = self.command("/bin/launchctl", ["disable", "\(domain)/\(label)"]) }
                    if r.0 != 0 { result = r; break }
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                self.busyAction = nil
                if result.0 != 0 {
                    let message = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.error = message.isEmpty ? "操作未完成，请稍后重试。" : "操作未完成：\(message)"
                }
                self.refresh()
            }
        }
    }

    func changeCaps(_ toggle: Bool) {
        guard !capsBusy else { return }
        capsGeneration += 1
        capsBusy = true
        capsError = ""

        DispatchQueue.global(qos: .userInitiated).async {
            var raw: Int32 = 0
            let read = UUCapsRead(&raw)
            guard read == 0 else {
                DispatchQueue.main.async {
                    self.capsGeneration += 1
                    self.caps = nil
                    self.capsBusy = false
                    self.capsError = "无法读取本机大写锁定状态。"
                }
                return
            }
            let systemCaps = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
            let target: Int32 = toggle && systemCaps == (raw != 0) ? (raw == 0 ? 1 : 0) : 0
            let set = UUCapsSet(target)
            var confirmed = false
            var hid: Int32 = raw
            var flags = false
            if set == 0 {
                for _ in 0..<6 {
                    Thread.sleep(forTimeInterval: 0.15)
                    let r = UUCapsRead(&hid)
                    flags = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
                    if r == 0 && hid == target && flags == (target != 0) {
                        confirmed = true
                        break
                    }
                }
            }
            DispatchQueue.main.async {
                self.capsGeneration += 1
                self.capsBusy = false
                self.caps = confirmed ? target != 0 : nil
                self.capsFlag = flags
                if !confirmed {
                    self.capsError = "未能确认本机大写锁定已改变。"
                }
                self.refresh()
            }
        }
    }

    func setLogin(_ value: Bool) {
        guard !busy else { return }
        busy = true
        busyAction = "login"
        error = ""

        DispatchQueue.global(qos: .userInitiated).async {
            var errors = [String]()
            for label in self.labels {
                let r = self.command("/bin/launchctl", [value ? "enable" : "disable", "gui/\(getuid())/\(label)"])
                if r.0 != 0 { errors.append(r.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            DispatchQueue.main.async {
                self.busy = false
                self.busyAction = nil
                if !errors.isEmpty {
                    self.error = "登录设置未完成：\(errors.joined(separator: " "))"
                }
                self.refresh()
            }
        }
    }

    func openSupportFolder() {
        NSWorkspace.shared.open(dir)
    }
}

// MARK: - Shared Design System Components

struct PanelCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [tint.opacity(0.08), tint.opacity(0.02)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        tint?.opacity(0.24) ?? Color(nsColor: .separatorColor).opacity(0.38),
                        lineWidth: 1
                    )
            }
            .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)
    }
}

extension View {
    func panelCard(padding: CGFloat = 16, tint: Color? = nil) -> some View {
        modifier(PanelCardModifier(padding: padding, tint: tint))
    }
}

struct IconBadge: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 38
    var iconSize: CGFloat = 18

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var systemImage: String? = nil
    var showDot: Bool = true
    var pulsing: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            } else if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .opacity(pulsing ? 0.9 : 1)
            }
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.11), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.18), lineWidth: 0.5))
        .animation(reduceMotion ? .none : .snappy(duration: 0.2), value: text)
    }
}

struct InlineNoticeBanner: View {
    let message: String
    let color: Color
    var icon: String = "exclamationmark.triangle.fill"
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 0.75))
    }
}

struct CopyValueButton: View {
    let value: String
    var label: String = "复制"
    var copiedLabel: String = "已复制"

    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                copied = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                    copied = false
                }
            }
        } label: {
            Label(copied ? copiedLabel : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.medium))
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("复制「\(value)」到剪贴板")
    }
}

final class UpdateAvailability: ObservableObject {
    @Published var canCheck = false
}

struct AppFooterView: View {
    let onCheckUpdates: () -> Void
    @EnvironmentObject private var updates: UpdateAvailability

    private var versionString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(versionString.isEmpty ? "UU 屏幕助手" : "UU 屏幕助手 v\(versionString)")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Button("检查更新…", action: onCheckUpdates)
                .buttonStyle(.link)
                .font(.caption)
                .disabled(!updates.canCheck)
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }
}

// MARK: - Main Shell & Overview

struct MainView: View {
    @ObservedObject var sync: TailSync
    @ObservedObject var model: Model
    @ObservedObject var nav: NavigationState
    let onCheckUpdates: () -> Void
    let onFit: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var syncBadgeColor: Color? {
        if sync.connected { return .green }
        if sync.login != nil || sync.needsPermission { return .orange }
        if sync.enabled { return .accentColor }
        return nil
    }

    private var stateColor: Color {
        if model.headline == "正在读取状态…" { return .secondary }
        if !model.running || model.paused || model.headline.contains("待确认") { return .orange }
        return .green
    }

    private var shortState: String {
        if model.headline == "正在读取状态…" { return "读取中" }
        if model.headline == "未启动" { return "未启动" }
        if !model.running { return "需要处理" }
        if model.paused { return "已暂停" }
        if model.headline.contains("待确认") { return "待确认" }
        return model.headline == "远程连接中" ? "远程连接中" : "运行中"
    }

    var body: some View {
        FittedScroll(onFit: onFit) {
            topNavigationBar
            Divider().opacity(0.6)
        } content: {
            Group {
                switch nav.tab {
                case .overview:
                    OverviewContentView(
                        model: model,
                        sync: sync,
                        onOpenSync: {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                                nav.tab = .sync
                            }
                        },
                        onCheckUpdates: onCheckUpdates
                    )
                case .sync:
                    VStack(alignment: .leading, spacing: 14) {
                        SyncSettings(sync: sync, embedded: true, onCheckUpdates: nil)
                        AppFooterView(onCheckUpdates: onCheckUpdates)
                    }
                    .padding(18)
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
        }
    }

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(PanelTab.allCases) { tab in
                    tabButton(for: tab)
                }
            }
            .padding(3)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.75))

            Spacer()

            StatusPill(
                text: shortState,
                color: stateColor,
                systemImage: model.running ? nil : "exclamationmark.triangle.fill",
                showDot: model.running
            )

            Button {
                model.refresh(manual: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .rotationEffect(.degrees(model.isRefreshing ? 360 : 0))
                    .animation(reduceMotion ? .none : (model.isRefreshing ? .linear(duration: 0.6).repeatForever(autoreverses: false) : .default), value: model.isRefreshing)
                    .frame(width: 28, height: 28)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.75))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: .command)
            .help("立即刷新状态 (⌘R)")
            .accessibilityLabel("刷新状态")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func tabButton(for tab: PanelTab) -> some View {
        let selected = nav.tab == tab
        return Button {
            withAnimation(reduceMotion ? .none : .snappy(duration: 0.2)) {
                nav.tab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.system(size: 11, weight: .medium))
                Text(tab.title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                if tab == .sync, let dotColor = syncBadgeColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
                        )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(tab == .overview ? "1" : "2", modifiers: .command)
    }
}

private struct OverviewContentView: View {
    @ObservedObject var model: Model
    @ObservedObject var sync: TailSync
    let onOpenSync: () -> Void
    let onCheckUpdates: () -> Void

    @State private var showActivity = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heroColor: Color {
        if model.headline == "正在读取状态…" { return .secondary }
        if !model.running || model.paused || model.headline.contains("待确认") { return .orange }
        return model.headline == "远程连接中" ? .green : .accentColor
    }

    private var stateIcon: String {
        if !model.running { return "exclamationmark.triangle.fill" }
        if model.paused { return "pause.circle.fill" }
        if model.headline.contains("恢复") || model.headline.contains("切换") { return "arrow.triangle.2.circlepath" }
        if model.headline == "远程连接中" { return "display.2" }
        return "display"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heroStatusCard
            displaysSection
            syncQuickBridgeCard
            capsLockCard
            systemAndServicesCard
            recentActivityCard
            AppFooterView(onCheckUpdates: onCheckUpdates)
        }
        .padding(18)
    }

    private var heroStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 13) {
                IconBadge(systemName: stateIcon, color: heroColor, size: 44, iconSize: 20)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(model.headline)
                            .font(.system(size: 19, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        StatusPill(
                            text: model.direction.label,
                            color: model.direction.color,
                            systemImage: model.direction.icon,
                            showDot: false
                        )
                    }
                    Text(model.details.isEmpty ? "正在读取状态…" : model.details)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider().opacity(0.6)

            HStack(spacing: 8) {
                if !model.running {
                    actionButton(
                        title: model.busyAction == "start" ? "正在启动服务…" : "启动服务",
                        icon: "play.fill",
                        prominent: true,
                        loading: model.busyAction == "start",
                        disabled: model.busy
                    ) {
                        model.action("start")
                    }
                }

                actionButton(
                    title: model.busyAction == "restore" ? "正在恢复双屏…" : "暂停并恢复双屏",
                    icon: "pause.fill",
                    prominent: model.running && !model.paused,
                    loading: model.busyAction == "restore",
                    disabled: model.busy
                ) {
                    model.action("restore")
                }

                if model.paused || model.busyAction == "resume" {
                    actionButton(
                        title: model.busyAction == "resume" ? "正在恢复切换…" : "恢复自动切换",
                        icon: "arrow.clockwise",
                        prominent: model.running && model.paused,
                        loading: model.busyAction == "resume",
                        disabled: model.busy || !model.paused || !model.running
                    ) {
                        model.action("resume")
                    }
                }

                Spacer(minLength: 0)
            }
            .controlSize(.regular)

            if !model.error.isEmpty {
                InlineNoticeBanner(message: model.error, color: .red) {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.18)) {
                        model.error = ""
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .panelCard(padding: 16, tint: heroColor)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: model.error.isEmpty)
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: model.headline)
    }

    @ViewBuilder
    private func actionButton(
        title: String,
        icon: String,
        prominent: Bool,
        loading: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let label = HStack(spacing: 6) {
            if loading {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 12, height: 12)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(title)
        }
        if prominent {
            Button(action: action) { label }
                .buttonStyle(.borderedProminent)
                .disabled(disabled)
        } else {
            Button(action: action) { label }
                .buttonStyle(.bordered)
                .disabled(disabled)
        }
    }

    private var displaysSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("显示器")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                let onlineCount = model.displayInfos.filter(\.online).count
                Text(model.hasLoadedDisplays ? "\(onlineCount) / \(model.displayInfos.count) 在线" : "正在检测…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 2)

            HStack(spacing: 10) {
                ForEach(model.displayInfos) { item in
                    DisplayTile(info: item, loaded: model.hasLoadedDisplays)
                }
            }
        }
    }

    private var syncQuickBridgeCard: some View {
        SyncQuickBridgeCard(sync: sync, onOpenSync: onOpenSync)
    }

    private var capsLockCard: some View {
        let isOn = model.caps == true
        let isOutOfSync = model.caps != nil && model.caps != model.capsFlag
        let statusLabel = model.caps == nil ? "状态未知" : isOutOfSync ? "状态不同步" : isOn ? "已开启" : "已关闭"
        let statusColor: Color = model.caps == nil ? .secondary : isOutOfSync ? .orange : isOn ? .orange : .secondary
        let unlockDisabled = model.capsBusy || (model.caps == false && model.capsFlag == false)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                IconBadge(
                    systemName: isOn ? "capslock.fill" : "capslock",
                    color: isOn || isOutOfSync ? .orange : .secondary,
                    size: 34,
                    iconSize: 15
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("本机大写锁定")
                            .font(.subheadline.weight(.medium))
                        StatusPill(text: statusLabel, color: statusColor, showDot: isOn || isOutOfSync)
                    }
                    Text("仅控制本机状态；远程输入也可能受控制端影响")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if model.capsBusy {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 4)
                }
                Button("切换") { model.changeCaps(true) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.capsBusy || model.caps == nil)
                    .help("切换本机大写锁定")
                Button("解除锁定") { model.changeCaps(false) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(unlockDisabled)
                    .accessibilityLabel("解除大写锁定")
                    .help("强制解除本机大写锁定")
            }

            if isOutOfSync {
                InlineNoticeBanner(
                    message: "设备锁状态与系统输入状态不同步，点击「切换」或「解除锁定」将尝试复位。",
                    color: .orange
                )
            }

            if !model.capsError.isEmpty {
                InlineNoticeBanner(message: model.capsError, color: .red) {
                    model.capsError = ""
                }
            }
        }
        .panelCard(padding: 14)
    }

    private var systemAndServicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                IconBadge(systemName: "power", color: model.login ? .accentColor : .secondary, size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录后自动启动")
                        .font(.subheadline.weight(.medium))
                    Text("下次登录时生效，后台助手与状态面板共用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if model.busyAction == "login" {
                    ProgressView().controlSize(.small)
                }
                Toggle("登录后自动启动", isOn: Binding(get: { model.login }, set: { model.setLogin($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(.accentColor)
                    .labelsHidden()
                    .disabled(model.busy)
            }

            Divider().opacity(0.6)

            HStack(spacing: 12) {
                Label("后台服务", systemImage: "gearshape.2")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                serviceStatusPill(name: "自动切换", alive: model.guardAlive)
                serviceStatusPill(name: "恢复保护", alive: model.dogAlive)
            }
        }
        .panelCard(padding: 14)
    }

    private func serviceStatusPill(name: String, alive: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(alive ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text("\(name)：\(alive ? "运行中" : "未运行")")
                .font(.caption)
                .foregroundStyle(alive ? Color.secondary : Color.orange)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((alive ? Color.secondary : Color.orange).opacity(0.08), in: Capsule())
    }

    private var recentActivityCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.22)) {
                        showActivity.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showActivity ? 90 : 0))
                        Text("最近活动")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if !model.activityEvents.isEmpty {
                            Text("\(model.activityEvents.count)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    model.openSupportFolder()
                } label: {
                    Label("日志目录", systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("在访达中打开支持目录与 guard.log")
            }

            if showActivity {
                Divider()
                    .opacity(0.6)
                    .padding(.vertical, 10)

                if model.activityEvents.isEmpty {
                    Text("暂无切换记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.activityEvents) { event in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle()
                                    .fill(event.severity.color)
                                    .frame(width: 6, height: 6)
                                    .offset(y: -1)
                                Text(event.shortTimestamp)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .help(event.fullTimestamp)
                                Text(event.message)
                                    .font(.caption)
                                    .foregroundStyle(event.severity == .warning ? Color.orange : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .panelCard(padding: 14)
    }
}

private struct SyncQuickBridgeCard: View {
    @ObservedObject var sync: TailSync
    let onOpenSync: () -> Void
    @State private var hovered = false

    private var accentColor: Color {
        if sync.connected { return .green }
        if sync.login != nil || sync.needsPermission { return .orange }
        if sync.enabled { return .accentColor }
        return .secondary
    }

    private var summaryText: String {
        if !sync.enabled { return "未启用 · 开启后可自动同步远程窗口分辨率" }
        if sync.login != nil { return "需要在浏览器登录 Tailscale 网络" }
        if sync.needsPermission { return "窗口读取器需要处理，点击查看" }
        if sync.connected {
            return sync.activity.isEmpty ? "双方在线 · \(sync.role.title)" : sync.activity
        }
        return "\(sync.state) · 点击选择配对设备"
    }

    var body: some View {
        Button(action: onOpenSync) {
            HStack(spacing: 12) {
                IconBadge(
                    systemName: "rectangle.connected.to.line.below",
                    color: accentColor,
                    size: 34,
                    iconSize: 15
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("窗口同步")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        StatusPill(
                            text: sync.enabled ? sync.state : "未启用",
                            color: accentColor,
                            showDot: sync.enabled
                        )
                    }
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .offset(x: hovered ? 2 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .panelCard(padding: 14, tint: hovered ? accentColor : nil)
        .onHover { isHovering in
            withAnimation(.snappy(duration: 0.16)) {
                hovered = isHovering
            }
        }
        .help("打开窗口同步配置 (⌘2)")
    }
}

struct DisplayTile: View {
    let info: DisplayInfo
    let loaded: Bool

    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: info.icon)
                    .font(.system(size: 16, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(info.online ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        (info.online ? Color.accentColor : Color.secondary).opacity(info.online ? 0.12 : 0.08),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                Spacer(minLength: 2)

                if info.isMain {
                    Text("主屏")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                } else {
                    Circle()
                        .fill(info.online ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 7, height: 7)
                        .help(info.online ? "在线" : "未连接")
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(info.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(info.online ? .primary : .secondary)
                    .lineLimit(1)

                if !loaded {
                    Text("读取中…")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else if info.online {
                    HStack(spacing: 4) {
                        Text(info.resolution ?? "在线")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                        if info.isHiDPI {
                            Text("HiDPI")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                } else {
                    Text("未连接")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    info.isMain
                        ? Color.accentColor.opacity(hovered ? 0.48 : 0.32)
                        : Color(nsColor: .separatorColor).opacity(hovered ? 0.55 : 0.38),
                    lineWidth: info.isMain ? 1.2 : 1
                )
        }
        .shadow(color: Color.black.opacity(hovered ? 0.06 : 0.03), radius: hovered ? 5 : 2, x: 0, y: 1)
        .onHover { isHovering in
            withAnimation(.snappy(duration: 0.16)) {
                hovered = isHovering
            }
        }
    }
}

// Reports the height at which everything fits. The scroll view only matters on small screens.
struct FittedScroll<Header: View, Content: View>: View {
    let onFit: (CGFloat) -> Void
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) { header }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { headerHeight = $0; report() }
            ScrollView {
                content
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0; report() }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func report() {
        if contentHeight > 0 { onFit(headerHeight + contentHeight) }
    }
}

// Keeps the window exactly as tall as its content, up to the height of the screen.
final class WindowHeightFitter {
    weak var window: NSWindow?
    private let minWidth: CGFloat
    private var wanted: CGFloat = 0
    private var scheduled = false

    init(minWidth: CGFloat) { self.minWidth = minWidth }

    // As the window's own content view, a hosting view resets the window's size limits.
    static func contain<Root: View>(_ root: Root) -> NSView {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let container = NSView(frame: host.frame)
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        return container
    }

    // Grows and shrinks from the top edge, moving up only when the bottom would leave the screen.
    static func frame(for current: NSRect, height: CGFloat, in visible: NSRect) -> NSRect {
        var next = current
        next.size.height = min(height.rounded(.up), visible.height)
        next.origin.y = min(max(current.maxY - next.height, visible.minY), visible.maxY - next.height)
        return next
    }

    func fit(_ height: CGFloat) {
        wanted = height
        // The report arrives during layout, so resize afterwards.
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.apply()
        }
    }

    func apply() {
        guard wanted > 0, let window, !window.inLiveResize,
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let chrome = window.frame.height - window.contentLayoutRect.height
        let next = Self.frame(for: window.frame, height: wanted + chrome, in: visible)
        window.contentMinSize = NSSize(width: minWidth, height: next.height - chrome)
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: next.height - chrome)
        guard abs(next.height - window.frame.height) >= 1 else { return }
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.setFrame(next, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(next, display: true)
        }
    }
}

// Clicking outside a text field ends editing, which AppKit does not do by itself.
enum FieldEditing {
    static func endOnOutsideClick() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let window = event.window,
               let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
               let field = editor.delegate as? NSView,
               !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                DispatchQueue.main.async {
                    if window.firstResponder === editor { window.makeFirstResponder(nil) }
                }
            }
            return event
        }
    }
}

// MARK: - AppDelegate & Menu Bar

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let sync = TailSync()
    let nav = NavigationState()
    private let updates = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    private let updateAvailability = UpdateAvailability()
    lazy var model = Model()
    var statusItem: NSStatusItem!
    var window: NSWindow?
    private var clickMonitor: Any?
    private var heightFitter: WindowHeightFitter?
    private var statusCancellables = Set<AnyCancellable>()

    func applicationWillTerminate(_ notification: Notification) {
        sync.shutdown()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        if !CommandLine.arguments.contains("--verify-sync") {
            updates.startUpdater()
        }
        installMainMenu()
        clickMonitor = FieldEditing.endOnOutsideClick()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarAppearance()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu

        bindStatusBarUpdates()

        if !CommandLine.arguments.contains("--background") {
            showWindow()
        }
    }

    private func bindStatusBarUpdates() {
        updates.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateAvailability.canCheck = $0 }
            .store(in: &statusCancellables)

        sync.$state.combineLatest(sync.$enabled)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.updateStatusBarAppearance() }
            .store(in: &statusCancellables)

        if !sync.standalone {
            model.$headline.combineLatest(model.$paused, model.$running)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _, _, _ in self?.updateStatusBarAppearance() }
                .store(in: &statusCancellables)
        }
    }

    private func updateStatusBarAppearance() {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        let tooltip: String
        if sync.standalone {
            symbolName = sync.enabled ? "rectangle.connected.to.line.below" : "display.2"
            tooltip = "UU 屏幕助手 · 窗口同步：\(sync.state)"
        } else {
            if !model.running && model.headline != "正在读取状态…" {
                symbolName = "display.trianglebadge.exclamationmark"
            } else if model.paused {
                symbolName = "pause.circle"
            } else {
                symbolName = "display.2"
            }
            let syncPart = sync.enabled ? " · 同步：\(sync.state)" : ""
            tooltip = "UU 屏幕助手 · \(model.headline)\(syncPart)"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "UU 屏幕助手")
            ?? NSImage(systemSymbolName: "display.2", accessibilityDescription: "UU 屏幕助手")
        image?.isTemplate = true
        button.image = image
        button.toolTip = tooltip
    }

    func installMainMenu() {
        let root = NSMenu()
        let appItem = NSMenuItem()
        root.addItem(appItem)
        let appMenu = NSMenu(title: "UU 屏幕助手")
        let check = appMenu.addItem(withTitle: "检查更新…", action: #selector(checkUpdates), keyEquivalent: "")
        check.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 UU 屏幕助手", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 UU 屏幕助手", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        root.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let windowItem = NSMenuItem()
        root.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = root
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        if sync.standalone {
            let status = NSMenuItem(title: "窗口同步：\(sync.state)", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
            if sync.enabled {
                let roleItem = NSMenuItem(title: sync.role.title, action: nil, keyEquivalent: "")
                roleItem.isEnabled = false
                menu.addItem(roleItem)
            }
            menu.addItem(.separator())
            add(menu, "打开窗口同步设置…", #selector(openSyncWindow), symbol: "rectangle.connected.to.line.below")
            menu.addItem(.separator())
            addUpdate(menu)
            add(menu, "退出助手", #selector(quit), symbol: "power")
            return
        }

        let status = NSMenuItem(title: "状态：\(model.headline)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if sync.enabled {
            let syncStatus = NSMenuItem(title: "窗口同步：\(sync.state)", action: nil, keyEquivalent: "")
            syncStatus.isEnabled = false
            menu.addItem(syncStatus)
        }
        menu.addItem(.separator())

        add(menu, "打开屏幕助手", #selector(openOverviewWindow), symbol: "display.2")
        add(menu, "窗口同步设置…", #selector(openSyncWindow), symbol: "rectangle.connected.to.line.below")
        menu.addItem(.separator())

        let restore = add(menu, "暂停并恢复双屏", #selector(restoreScreens), symbol: "pause.circle")
        restore.isEnabled = !model.busy
        let resume = add(menu, "恢复自动切换", #selector(resumeSwitching), symbol: "arrow.clockwise")
        resume.isEnabled = !model.busy && model.paused && model.running
        menu.addItem(.separator())

        let capsLabel = model.caps == nil ? "状态未知" : model.caps != model.capsFlag ? "状态不同步" : model.caps == true ? "已开启" : "已关闭"
        let caps = NSMenuItem(title: "本机大写锁定：\(capsLabel)", action: nil, keyEquivalent: "")
        caps.isEnabled = false
        menu.addItem(caps)
        if !model.capsError.isEmpty {
            let error = NSMenuItem(title: model.capsError, action: nil, keyEquivalent: "")
            error.isEnabled = false
            menu.addItem(error)
        }
        let toggle = add(menu, "切换大小写", #selector(toggleCaps), symbol: "capslock")
        toggle.isEnabled = !model.capsBusy && model.caps != nil
        let unlock = add(menu, "解除大写锁定", #selector(unlockCaps), symbol: "lock.open")
        unlock.isEnabled = !model.capsBusy && !(model.caps == false && model.capsFlag == false)
        menu.addItem(.separator())

        addUpdate(menu)
        add(menu, "退出应用（后台继续运行）", #selector(quit), symbol: "power")
    }

    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ action: Selector, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        menu.addItem(item)
        return item
    }

    private func addUpdate(_ menu: NSMenu) {
        let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let title = release.isEmpty ? "检查更新…" : "检查更新…  v\(release)"
        let item = add(menu, title, #selector(checkUpdates), symbol: "arrow.down.circle")
        item.isEnabled = updates.updater.canCheckForUpdates
    }

    @objc func checkUpdates() {
        if updates.updater.canCheckForUpdates {
            updates.checkForUpdates(nil)
        }
    }

    @objc func openWindow() {
        showWindow()
    }

    @objc func openOverviewWindow() {
        nav.tab = .overview
        showWindow()
    }

    @objc func openSyncWindow() {
        nav.tab = .sync
        showWindow()
    }

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.title = "UU 屏幕助手"
            w.titlebarAppearsTransparent = true
            w.backgroundColor = .windowBackgroundColor
            w.collectionBehavior.insert(.fullScreenNone)
            w.isReleasedWhenClosed = false
            w.delegate = self

            let fitter = WindowHeightFitter(minWidth: sync.standalone ? 500 : 540)
            fitter.window = w
            heightFitter = fitter
            let content: NSView
            if sync.standalone {
                w.setContentSize(NSSize(width: 540, height: 600))
                let root = FittedScroll(onFit: { [weak fitter] in fitter?.fit($0) }) {
                    EmptyView()
                } content: {
                    SyncSettings(
                        sync: sync,
                        embedded: false,
                        onCheckUpdates: { [weak self] in self?.checkUpdates() }
                    )
                    .frame(maxWidth: 620, alignment: .leading)
                }
                content = WindowHeightFitter.contain(root.environmentObject(updateAvailability))
            } else {
                let root = MainView(
                    sync: sync,
                    model: model,
                    nav: nav,
                    onCheckUpdates: { [weak self] in self?.checkUpdates() },
                    onFit: { [weak fitter] in fitter?.fit($0) }
                )
                content = WindowHeightFitter.contain(root.environmentObject(updateAvailability))
            }
            w.contentView = content
            // Reopen where the user left it, already at the right height.
            let frameName = sync.standalone ? "sync" : "main"
            let restored = w.setFrameUsingName(frameName)
            content.layoutSubtreeIfNeeded()
            fitter.apply()
            if !restored { w.center() }
            w.setFrameAutosaveName(frameName)
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidEndLiveResize(_ notification: Notification) { heightFitter?.apply() }
    func windowDidChangeScreen(_ notification: Notification) { heightFitter?.apply() }
    func applicationDidChangeScreenParameters(_ notification: Notification) { heightFitter?.apply() }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    @objc func restoreScreens() { model.action("restore") }
    @objc func resumeSwitching() { model.action("resume") }
    @objc func toggleCaps() { model.changeCaps(true) }
    @objc func unlockCaps() { model.changeCaps(false) }
    @objc func quit() { NSApp.terminate(nil) }
}

@main struct ScreenAssistant {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
