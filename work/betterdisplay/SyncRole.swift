import Foundation

enum SyncRole: String {
    case idle, send, receive, mixed, unavailable, pending, multiple
    var wire: String {
        switch self {
        case .send: return "send"
        case .receive, .mixed: return "receive"
        default: return "idle"
        }
    }
    var title: String {
        switch self {
        case .idle: return "等待 UU 连接"
        case .send: return "控制端 · 发送窗口尺寸"
        case .receive: return "被控端 · 接收窗口尺寸"
        case .mixed: return "双向连接 · 优先接收尺寸"
        case .pending: return "切换中 · 暂停同步"
        case .unavailable: return "被控端 · 虚拟屏未就绪"
        case .multiple: return "多台设备连入 · 暂停同步"
        }
    }
    static func resolve(incoming: Int?, outgoing: Bool, pending: Bool, active: Bool, installed: Bool) -> Self {
        if let n = incoming, n > 1 { return .multiple }
        if incoming == 1 {
            guard installed else { return .unavailable }
            guard active else { return .pending }
            return outgoing ? .mixed : .receive
        }
        if pending || active { return .pending }
        return outgoing ? .send : .idle
    }
}

// Holds controller `.send` briefly across transient missing samples without hiding explicit
// disconnects, incoming control, or revoked Accessibility authorization.
struct ControllerGrace {
    static let maxTransientTicks = 5
    private(set) var ticks = 0

    struct Decision: Equatable {
        let role: SyncRole
        let inGrace: Bool
    }

    mutating func step(
        current: SyncRole,
        rawNext: SyncRole,
        rawOutbound: Bool?,
        rawIncoming: Int?,
        explicitUntrusted: Bool
    ) -> Decision {
        if !explicitUntrusted
            && rawNext == .idle
            && current == .send
            && rawOutbound != false
            && rawIncoming == nil
            && ticks < Self.maxTransientTicks {
            ticks += 1
            return Decision(role: current, inGrace: true)
        }
        ticks = 0
        return Decision(role: rawNext, inGrace: false)
    }

    mutating func reset() {
        ticks = 0
    }
}

struct DisplaySettings: Decodable, Equatable {
    let virtualTag: String
    let virtualVendor, virtualModel: UInt32
    static let local: Self = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/UUDisplayGuard/displays.json")
        if let data = try? Data(contentsOf: url),
           let settings = try? JSONDecoder().decode(Self.self, from: data),
           settings.virtualTag.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil {
            return settings
        }
        return Self(virtualTag:"36",virtualVendor:2198,virtualModel:34415)
    }()
}
