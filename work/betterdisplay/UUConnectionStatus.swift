import Foundation

struct UUConnectionStatus {
    private var idleVisible = false
    private var outgoing = false
    private var partialInbound = false
    private var counts = Set<Int>()
    private var rawControllerNames: [String] = []
    private var seenControllerKeys = Set<String>()

    var outbound: Bool? { idleVisible || outgoing ? outgoing : nil }

    var controllers: Int? {
        if counts.count == 1 { return counts.first }
        if partialInbound || !counts.isEmpty { return nil }
        return idleVisible ? 0 : nil
    }

    var controllerNames: [String] {
        guard let count = controllers, count > 0 else { return [] }
        return rawControllerNames
    }

    private static let ignoredInboundLabels: Set<String> = [
        "本机被控中", "本账号设备", "其他账号设备", "其他设备", "临时设备", "临时连接",
        "断开所有远控", "断开", "断开连接", "查看详情", "收起", "展开",
        "|", "｜", "·", "我的设备", "全部设备", "在线", "本机", "已建立远程连接", "显示远控窗口"
    ]

    private static let inboundScanStopLabels: Set<String> = [
        "我的设备", "全部设备", "已建立远程连接", "显示远控窗口"
    ]

    private static func isTimerText(_ text: String) -> Bool {
        text.range(of: #"^\d{1,3}:\d{2}:\d{2}$"#, options: .regularExpression) != nil
    }

    private static func isControllerRowMarker(_ text: String) -> Bool {
        text.contains("远程控制") || text.contains("连接时长")
    }

    private mutating func recordControllerNames(in texts: [String], afterSummaryIndex summaryIndex: Int) {
        guard summaryIndex + 1 < texts.count else { return }
        var lastCandidate: String? = nil
        for raw in texts[(summaryIndex + 1)...] {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if Self.inboundScanStopLabels.contains(text) { break }
            if Self.isControllerRowMarker(text) {
                if let candidate = lastCandidate {
                    let clamped = candidate.count <= 120 ? candidate : String(candidate.prefix(120))
                    let key = clamped.lowercased()
                    if rawControllerNames.count < 16 && seenControllerKeys.insert(key).inserted {
                        rawControllerNames.append(clamped)
                    }
                    lastCandidate = nil
                }
                continue
            }
            if Self.ignoredInboundLabels.contains(text)
                || Self.isTimerText(text)
                || text.contains("台设备正在控制此电脑")
                || text.contains("\n") {
                continue
            }
            lastCandidate = text
        }
    }

    mutating func observe(window texts: [String]) {
        if texts.contains("我的设备") && texts.contains("全部设备") { idleVisible = true }
        if texts.contains("已建立远程连接") || texts.contains("显示远控窗口") { outgoing = true }

        // UU 4.50 can collapse the controls while the inbound summary stays visible.
        // Both markers must belong to this window. A generic remote row works in either direction.
        let heading = texts.contains("本机被控中")
        let summaryIndices = texts.indices.filter { texts[$0].contains("台设备正在控制此电脑") }
        guard heading && !summaryIndices.isEmpty else {
            if heading || !summaryIndices.isEmpty { partialInbound = true }
            return
        }
        var validSummaryIndex: Int?
        for idx in summaryIndices {
            let text = texts[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.range(of: #"^当前有\s*[0-9]+\s*台设备正在控制此电脑[。.]?$"#,
                             options: .regularExpression) != nil,
                  let count = Int(text.filter({ $0.isNumber })) else {
                partialInbound = true
                continue
            }
            counts.insert(count)
            if count > 0, validSummaryIndex == nil {
                validSummaryIndex = idx
            }
        }
        if let validSummaryIndex, counts.count == 1, !partialInbound {
            recordControllerNames(in: texts, afterSummaryIndex: validSummaryIndex)
        }
    }
}
