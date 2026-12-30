import AppKit
import Security

enum ReaderInstall {
    enum Problem: LocalizedError {
        case invalid, changed, missing
        var errorDescription: String? {
            switch self {
            case .invalid: return "读取器签名或文件异常，已停止启动。"
            case .changed: return "读取器与首次安装版本不一致，已保留原文件。请在访达检查。"
            case .missing: return "读取器已移除。请重新启用并授权。"
            }
        }
    }

    static func identity(of app: URL) throws -> Data {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard (try? app.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink == false,
              SecStaticCodeCreateWithPath(app as CFURL,[],&code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),nil) == errSecSuccess,
              SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info) == errSecSuccess,
              let fields = info as? [String:Any],
              fields[kSecCodeInfoIdentifier as String] as? String == ReaderFiles.bundleID,
              let identity = fields[kSecCodeInfoUnique as String] as? Data, !identity.isEmpty else { throw Problem.invalid }
        return identity
    }

    // Never replace a previously authorized app, even when the new panel
    // ships a different copy of the bootstrap ZIP.
    static func prepare(in dir:URL, archive:URL, pinned:Data?, consent:Bool) throws -> Data {
        let fm = FileManager.default
        let target = dir.appendingPathComponent(ReaderFiles.appName)
        if fm.fileExists(atPath:target.path) {
            let id = try identity(of:target)
            guard pinned == id else { throw Problem.changed }
            return id
        }
        guard consent else { throw Problem.missing }
        return try unpack(archive,in:dir) { app in
            let id = try identity(of:app)
            try fm.moveItem(at:app,to:target)
            return id
        }
    }

    // Explicit user-triggered upgrade replaces the installed reader with the bundled copy.
    static func replace(in dir:URL, archive:URL) throws -> (identity:Data, keptGrant:Bool) {
        let target = dir.appendingPathComponent(ReaderFiles.appName)
        return try unpack(archive,in:dir) { app in
            let id = try identity(of:app)
            let kept = keepsGrant(installed:target,candidate:app)
            try swap(app,into:target)
            return (id,kept)
        }
    }

    // Without asking: only swap in a newer bundled reader when macOS will treat it as the same
    // app, so the Accessibility grant survives. Ad-hoc builds are identified by cdhash and never
    // qualify. Returns nil when the installed copy stays.
    static func refresh(in dir:URL, archive:URL, pinned:Data) -> Data? {
        let target = dir.appendingPathComponent(ReaderFiles.appName)
        guard let installed = try? identity(of:target), installed == pinned,
              let requirement = designatedRequirement(of:target), !isHashBound(requirement) else { return nil }
        return try? unpack(archive,in:dir) { app -> Data? in
            let id = try identity(of:app)
            guard build(of:app) > build(of:target), keepsGrant(installed:target,candidate:app) else { return nil }
            try swap(app,into:target)
            return id
        }
    }

    // Accessibility grants are stored against the designated requirement of the granted app.
    static func keepsGrant(installed:URL, candidate:URL) -> Bool {
        guard let requirement = designatedRequirement(of:installed) else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL,[],&code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),requirement) == errSecSuccess
    }

    private static func designatedRequirement(of app:URL) -> SecRequirement? {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL,[],&code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code,[],&requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func isHashBound(_ requirement:SecRequirement) -> Bool {
        var text: CFString?
        guard SecRequirementCopyString(requirement,[],&text) == errSecSuccess, let text = text as String? else { return true }
        return text.hasPrefix("cdhash ")
    }

    private static func build(of app:URL) -> Int {
        let info = NSDictionary(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        return Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    private static func swap(_ app:URL, into target:URL) throws {
        if FileManager.default.fileExists(atPath:target.path) {
            _ = try FileManager.default.replaceItemAt(target,withItemAt:app,options:.usingNewMetadataOnly)
        } else {
            try FileManager.default.moveItem(at:app,to:target)
        }
    }

    private static func unpack<T>(_ archive:URL, in dir:URL, _ body:(URL) throws -> T) throws -> T {
        let fm = FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let tmp = dir.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:tmp) }
        let extraction = Process()
        extraction.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
        extraction.arguments = ["-x","-k",archive.path,tmp.path]
        try extraction.run()
        extraction.waitUntilExit()
        guard extraction.terminationStatus == 0 else { throw Problem.invalid }
        return try body(tmp.appendingPathComponent(ReaderFiles.appName))
    }
}

enum ReaderState: Equatable {
    case notInstalled
    case connecting
    case needsGrant
    case ready
    case failed(String, reinstall: Bool)

    // Connecting is routine after a launch or update. Do not present it as a lost permission.
    var needsAttention: Bool {
        switch self {
        case .connecting, .ready: return false
        case .notInstalled, .needsGrant, .failed: return true
        }
    }
}

// Relaunch pacing for a reader that has not reported yet.
struct ReaderRetry {
    static let quickAttempts = 3
    private(set) var attempts = 0
    var exhausted: Bool { attempts >= Self.quickAttempts }

    mutating func due(silentFor seconds: TimeInterval) -> Bool {
        guard seconds > (exhausted ? 15 : 3) else { return false }
        attempts += 1
        return true
    }
    mutating func reset() { attempts = 0 }
}

// Accessed on the main queue. Launch Services gives the separate app its
// own user-visible identity. Only an explicit setup click asks for permission.
final class ReaderClient {
    private let dir = ReaderFiles.directory
    private let pinKey = "reader.installedIdentity.v1"
    private let defaults = UserDefaults.standard
    private let sessionLock = NSLock()
    private var _session: UUID?
    private var session: UUID? {
        get {
            sessionLock.lock()
            defer { sessionLock.unlock() }
            return _session
        }
        set {
            sessionLock.lock()
            _session = newValue
            sessionLock.unlock()
        }
    }
    private var renewed = -Double.infinity
    private var lastContact = -Double.infinity
    private var restartAt: TimeInterval?
    private var retry = ReaderRetry()
    private var authorizing = false
    private var checkedBundledCopy = false
    private(set) var state = ReaderState.notInstalled
    var currentSession: UUID? { session }
    private var configured: Bool { defaults.data(forKey:pinKey) != nil }
    private var app: URL { dir.appendingPathComponent(ReaderFiles.appName) }
    private var archive: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/WindowReader.zip") }
    private var leaseURL: URL { dir.appendingPathComponent("lease.json") }
    private var sampleURL: URL { dir.appendingPathComponent("sample.json") }

    func openSettings() {
        if let settings = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([app])
    }

    // User-triggered: install if needed, then let the reader show the system prompt.
    func setUp() {
        stop()
        retry.reset()
        start(consent:true)
    }

    func start(consent: Bool = false) {
        restartAt = nil
        guard configured || consent else { state = .notInstalled; return }
        do {
            if let pinned = defaults.data(forKey:pinKey), !checkedBundledCopy {
                checkedBundledCopy = true
                if let updated = ReaderInstall.refresh(in:dir,archive:archive,pinned:pinned) {
                    defaults.set(updated,forKey:pinKey)
                    terminateRunning()
                }
            }
            let pin = try ReaderInstall.prepare(in:dir,archive:archive,pinned:defaults.data(forKey:pinKey),consent:consent)
            if consent { defaults.set(pin,forKey:pinKey) }
            let id = UUID()
            session = id
            authorizing = consent
            try renew(id,now:Date().timeIntervalSince1970)
            state = .connecting
            launch(id)
        } catch ReaderInstall.Problem.missing {
            stop()
            state = .notInstalled
        } catch {
            stop()
            state = .failed(error.localizedDescription,reinstall:error is ReaderInstall.Problem)
        }
    }

    // Safe to repeat for one session: Launch Services returns an already running reader.
    private func launch(_ id: UUID) {
        lastContact = Date().timeIntervalSince1970
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.arguments = authorizing ? ["--authorize"] : []
        NSWorkspace.shared.openApplication(at:app,configuration:config) { [weak self] running, _ in
            DispatchQueue.main.async {
                guard let self, self.session == id, let running,
                      running.bundleURL?.standardizedFileURL.path != self.app.standardizedFileURL.path else { return }
                // Another copy answered. Dropping the lease makes it exit before the next attempt.
                self.restart(after:2)
            }
        }
    }

    private func restart(after delay: TimeInterval) {
        stop()
        state = .connecting
        restartAt = Date().timeIntervalSince1970 + delay
    }

    private func renew(_ id: UUID, now: TimeInterval) throws {
        try ReaderFiles.save(ReaderFiles.Lease(session:id,pid:getpid(),updated:now),to:leaseURL)
        renewed = now
    }

    func read() -> ReaderFiles.Sample? {
        let now = Date().timeIntervalSince1970
        guard let session else {
            if let restartAt, now >= restartAt { start() }
            return nil
        }
        if !(0..<2).contains(now-renewed) {
            do { try renew(session,now:now) }
            catch { restart(after:5); return nil }
        }
        guard let sample = ReaderFiles.load(ReaderFiles.Sample.self,from:sampleURL),
              sample.valid(for:session,at:now) else {
            if retry.due(silentFor:abs(now-lastContact)) {
                state = retry.exhausted ? .failed("窗口读取器没有响应，正在继续重试。",reinstall:false) : .connecting
                launch(session)
            }
            return nil
        }
        lastContact = now
        retry.reset()
        authorizing = false
        state = sample.trusted ? .ready : .needsGrant
        return sample
    }

    func stop() {
        if let session, ReaderFiles.load(ReaderFiles.Lease.self,from:leaseURL)?.session == session {
            try? FileManager.default.removeItem(at:leaseURL)
            try? FileManager.default.removeItem(at:sampleURL)
        }
        session = nil
        restartAt = nil
    }

    private func terminateRunning() {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: ReaderFiles.bundleID) {
            running.terminate()
        }
    }

    func upgrade() {
        stop()
        terminateRunning()
        do {
            let result = try ReaderInstall.replace(in: dir, archive: archive)
            defaults.set(result.identity, forKey: pinKey)
            // The old entry would stay switched on in System Settings without applying to the
            // new code. Clear it so the reader can ask again.
            if !result.keptGrant { clearStaleGrant() }
            retry.reset()
            start(consent: true)
        } catch {
            stop()
            state = .failed(error.localizedDescription, reinstall: true)
        }
    }

    private func clearStaleGrant() {
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "Accessibility", ReaderFiles.bundleID]
        reset.standardOutput = FileHandle.nullDevice
        reset.standardError = FileHandle.nullDevice
        guard (try? reset.run()) != nil else { return }
        reset.waitUntilExit()
    }
}
