import Foundation

// Version 1 stays compatible with the separately installed reader across panel updates.
enum ReaderFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/UUDisplayGuard/WindowReader",isDirectory:true)
    static let appName = "UU 窗口读取器.app"
    static let bundleID = "local.uudisplay.windowreader"

    struct Lease: Codable {
        let session: UUID
        let pid: Int32
        let updated: TimeInterval
        func current(at now: TimeInterval) -> Bool { (0...7).contains(now-updated) }
    }

    struct Sample: Codable {
        let session: UUID
        let updated: TimeInterval
        let trusted: Bool
        let controllers: Int?
        let outbound: Bool?
        let width: Int?
        let height: Int?

        func valid(for id: UUID, at now: TimeInterval) -> Bool {
            guard session == id, (0...3).contains(now-updated),
                  (controllers ?? 0) >= 0, (width == nil) == (height == nil) else { return false }
            if !trusted { return controllers == nil && outbound == nil && width == nil }
            if let width, let height { return (640...8192).contains(width) && (360...8192).contains(height) }
            return true
        }
    }

    static func load<T:Decodable>(_ type:T.Type, from url:URL) -> T? {
        guard let data = try? Data(contentsOf:url), data.count < 2048 else { return nil }
        return try? JSONDecoder().decode(type,from:data)
    }

    static func save<T:Encodable>(_ value:T, to url:URL) throws {
        try JSONEncoder().encode(value).write(to:url,options:.atomic)
    }
}
