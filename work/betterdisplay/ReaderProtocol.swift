import Foundation

// Version 1 stays compatible with the separately installed reader across panel updates.
enum ReaderFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/UUDisplayGuard/WindowReader", isDirectory: true)
    static let appName = "UU 窗口读取器.app"
    static let bundleID = "local.uudisplay.windowreader"
    static let currentReaderVersion = 3

    struct Lease: Codable {
        let session: UUID
        let pid: Int32
        let updated: TimeInterval
        func current(at now: TimeInterval) -> Bool { (0...7).contains(now - updated) }
    }

    struct WindowSample: Codable, Equatable {
        let name: String
        let width: Int
        let height: Int

        var valid: Bool {
            name.count <= 120 && (640...8192).contains(width) && (360...8192).contains(height)
        }
    }

    struct Sample: Codable {
        let session: UUID
        let updated: TimeInterval
        let trusted: Bool
        let controllers: Int?
        let outbound: Bool?
        let width: Int?
        let height: Int?
        let windows: [WindowSample]?
        let controllerNames: [String]?
        let readerVersion: Int?

        init(
            session: UUID,
            updated: TimeInterval,
            trusted: Bool,
            controllers: Int?,
            outbound: Bool?,
            width: Int?,
            height: Int?,
            windows: [WindowSample]? = nil,
            controllerNames: [String]? = nil,
            readerVersion: Int? = nil
        ) {
            self.session = session
            self.updated = updated
            self.trusted = trusted
            self.controllers = controllers
            self.outbound = outbound
            self.width = width
            self.height = height
            self.windows = windows
            self.controllerNames = controllerNames
            self.readerVersion = readerVersion
        }

        func valid(for id: UUID, at now: TimeInterval) -> Bool {
            guard session == id, (0...3).contains(now - updated),
                  (controllers ?? 0) >= 0, (width == nil) == (height == nil) else { return false }
            if !trusted {
                return controllers == nil && outbound == nil && width == nil
                    && (windows == nil || windows?.isEmpty == true)
                    && (controllerNames == nil || controllerNames?.isEmpty == true)
            }
            if let width, let height {
                guard (640...8192).contains(width) && (360...8192).contains(height) else { return false }
            }
            if let windows {
                guard windows.count <= 16 && windows.allSatisfy(\.valid) else { return false }
            }
            if let controllerNames {
                guard controllerNames.count <= 16 && controllerNames.allSatisfy({ $0.count <= 120 }) else { return false }
            }
            return true
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url), data.count < 4096 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let data = try JSONEncoder().encode(value)
        FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}

enum UUViewerMatcher {
    enum Resolution: Equatable {
        case matched(width: Int, height: Int, name: String)
        case none
        case missingTarget(target: String, available: [String])
        case ambiguousTarget(target: String, count: Int)
        case ambiguousMultiple(available: [String])
        case legacyNeedsUpgrade(target: String)
    }

    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the remote device name from direct static texts appearing before the session timer.
    /// In UU Remote macOS viewer windows, the top strip contains the screen label followed by the
    /// remote device name (e.g. `["显示屏1 (UU Remote Virtual)", "Mac mini M4 Pro"]` or `["超级屏", "16F-PC47"]`).
    static func extractDeviceName(headerTexts: [String], windowTitle: String? = nil) -> String {
        let candidates = headerTexts
            .map(normalize)
            .filter { !$0.isEmpty && !$0.contains("\n") && $0 != "控制中心" }
        let raw = candidates.last ?? normalize(windowTitle ?? "")
        if raw.count <= 120 { return raw }
        return String(raw.prefix(120))
    }

    static func uniqueNames(in windows: [ReaderFiles.WindowSample]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in windows {
            let trimmed = normalize(item.name)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Parses the UU main window's AX items to find devices currently marked as controlled
    /// (`icon device controlling count`) and, when the detail pane shows an active local session
    /// (`已建立远程连接` + `本机`), the selected device name.
    static func extractActiveControlledDevices(
        from items: [(role: String, value: String, desc: String)]
    ) -> (active: [String], localSelected: String?) {
        var active: [String] = []
        var seen = Set<String>()
        var lastStaticText: String?
        var seenConnectedBanner = false
        var seenLocalController = false
        var sawOnlineLabel = false
        var selectedName: String?

        for item in items {
            if item.role == "AXStaticText" {
                let text = normalize(item.value)
                guard !text.isEmpty else { continue }
                if text == "已建立远程连接" {
                    seenConnectedBanner = true
                } else if text == "本机" {
                    seenLocalController = true
                } else if seenConnectedBanner && text == "在线" {
                    sawOnlineLabel = true
                } else if sawOnlineLabel {
                    selectedName = text
                    sawOnlineLabel = false
                }
                lastStaticText = text
            } else if item.role == "AXImage" {
                if item.desc.localizedCaseInsensitiveContains("icon device controlling count"),
                   let name = lastStaticText, !name.isEmpty {
                    let key = name.lowercased()
                    if seen.insert(key).inserted {
                        active.append(name)
                    }
                }
            }
        }

        let localSelected: String? = (seenConnectedBanner && seenLocalController) ? selectedName : nil
        return (active, localSelected)
    }

    static func resolveFullscreenFallbackName(
        cached: String?,
        knownWindowNames: [String],
        mainWindowActive: [String],
        localSelected: String?,
        unnamedFullscreenCount: Int
    ) -> String {
        if let cached = cached.map(normalize), !cached.isEmpty {
            return cached
        }
        guard unnamedFullscreenCount == 1 else { return "" }
        let remaining = mainWindowActive.filter { candidate in
            !knownWindowNames.contains { $0.localizedCaseInsensitiveCompare(candidate) == .orderedSame }
        }
        if remaining.count == 1 {
            return remaining[0]
        }
        if let sel = localSelected.map(normalize), !sel.isEmpty,
           remaining.contains(where: { $0.localizedCaseInsensitiveCompare(sel) == .orderedSame }) {
            return sel
        }
        return ""
    }

    static func resolve(sample: ReaderFiles.Sample, targetName: String) -> Resolution {
        let target = normalize(targetName)

        // New reader always populates `windows` (possibly empty) when trusted.
        if let windows = sample.windows {
            guard !windows.isEmpty else {
                return target.isEmpty ? .none : .missingTarget(target: target, available: [])
            }
            if !target.isEmpty {
                let matched = windows.filter {
                    normalize($0.name).localizedCaseInsensitiveCompare(target) == .orderedSame
                }
                if matched.count == 1, let win = matched.first {
                    return .matched(width: win.width, height: win.height, name: normalize(win.name))
                }
                if matched.count > 1 {
                    return .ambiguousTarget(target: target, count: matched.count)
                }
                return .missingTarget(target: target, available: uniqueNames(in: windows))
            }
            if windows.count == 1, let win = windows.first {
                return .matched(width: win.width, height: win.height, name: normalize(win.name))
            }
            return .ambiguousMultiple(available: uniqueNames(in: windows))
        }

        // Legacy reader (v1.2.4) only populates width/height without window names.
        if !target.isEmpty {
            return .legacyNeedsUpgrade(target: target)
        }
        if let width = sample.width, let height = sample.height {
            return .matched(width: width, height: height, name: "")
        }
        return .none
    }
}
