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
        let app = tmp.appendingPathComponent(ReaderFiles.appName)
        let id = try identity(of:app)
        try fm.moveItem(at:app,to:target)
        return id
    }

    // Explicit user-triggered upgrade replaces the installed reader with the bundled copy.
    static func replace(in dir:URL, archive:URL) throws -> Data {
        let fm = FileManager.default
        let target = dir.appendingPathComponent(ReaderFiles.appName)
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
        let app = tmp.appendingPathComponent(ReaderFiles.appName)
        let id = try identity(of:app)
        if fm.fileExists(atPath:target.path) {
            try fm.removeItem(at:target)
        }
        try fm.moveItem(at:app,to:target)
        return id
    }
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
    private var launched = -Double.infinity
    private(set) var message = ""
    var currentSession: UUID? { session }
    var configured: Bool { defaults.data(forKey:pinKey) != nil }
    var installed: Bool { FileManager.default.fileExists(atPath:app.path) }
    private var app: URL { dir.appendingPathComponent(ReaderFiles.appName) }
    private var leaseURL: URL { dir.appendingPathComponent("lease.json") }
    private var sampleURL: URL { dir.appendingPathComponent("sample.json") }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([app])
        if let settings = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }

    func start(consent: Bool = false) {
        guard configured || consent else { return }
        if session != nil && consent { reveal(); return }
        let archive = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/WindowReader.zip")
        do {
            let pin = try ReaderInstall.prepare(in:dir,archive:archive,pinned:defaults.data(forKey:pinKey),consent:consent)
            if consent { defaults.set(pin,forKey:pinKey) }
            let id = UUID()
            session = id
            launched = Date().timeIntervalSince1970
            try renew(id,now:launched)
            message = "正在连接窗口读取器…"
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.arguments = consent ? ["--authorize"] : []
            NSWorkspace.shared.openApplication(at:app,configuration:config) { [weak self] running, error in
                DispatchQueue.main.async {
                    guard let self, self.session == id else { return }
                    if error != nil || running?.bundleURL?.standardizedFileURL.path != self.app.standardizedFileURL.path {
                        self.stop()
                        self.message = "窗口读取器启动失败，请在访达中检查。"
                    }
                }
            }
        } catch { stop(); message = error.localizedDescription }
    }

    private func renew(_ id: UUID, now: TimeInterval) throws {
        try ReaderFiles.save(ReaderFiles.Lease(session:id,pid:getpid(),updated:now),to:leaseURL)
        renewed = now
    }

    func read() -> ReaderFiles.Sample? {
        guard let session else { return nil }
        let now = Date().timeIntervalSince1970
        if !(0..<2).contains(now-renewed) {
            do { try renew(session,now:now) }
            catch { stop(); message = "无法更新读取器连接"; return nil }
        }
        guard let sample = ReaderFiles.load(ReaderFiles.Sample.self,from:sampleURL),
              sample.valid(for:session,at:now) else {
            if now-launched > 8 {
                stop()
                start()
            }
            return nil
        }
        message = sample.trusted ? "已授权" : "请在「辅助功能」中开启「UU 窗口读取器」"
        return sample
    }

    func stop() {
        if let session, ReaderFiles.load(ReaderFiles.Lease.self,from:leaseURL)?.session == session {
            try? FileManager.default.removeItem(at:leaseURL)
            try? FileManager.default.removeItem(at:sampleURL)
        }
        session = nil
        message = ""
    }

    func upgrade() {
        stop()
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: ReaderFiles.bundleID) {
            running.terminate()
        }
        let archive = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/WindowReader.zip")
        do {
            let pin = try ReaderInstall.replace(in: dir, archive: archive)
            defaults.set(pin, forKey: pinKey)
            start(consent: true)
        } catch {
            stop()
            message = error.localizedDescription
        }
    }
}
