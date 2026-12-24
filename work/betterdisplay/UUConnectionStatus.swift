import Foundation

struct UUConnectionStatus {
    private var idleVisible = false
    private var outgoing = false
    private var partialInbound = false
    private var counts = Set<Int>()

    var outbound: Bool? { idleVisible || outgoing ? outgoing : nil }

    var controllers: Int? {
        if counts.count == 1 { return counts.first }
        if partialInbound || !counts.isEmpty { return nil }
        return idleVisible ? 0 : nil
    }

    mutating func observe(window texts: [String]) {
        if texts.contains("我的设备") && texts.contains("全部设备") { idleVisible = true }
        if texts.contains("已建立远程连接") || texts.contains("显示远控窗口") { outgoing = true }

        // UU 4.50 can collapse the controls while the inbound summary stays visible.
        // Both markers must belong to this window. A generic remote row works in either direction.
        let heading = texts.contains("本机被控中")
        let summaries = texts.filter { $0.contains("台设备正在控制此电脑") }
        guard heading && !summaries.isEmpty else {
            if heading || !summaries.isEmpty { partialInbound = true }
            return
        }
        for summary in summaries {
            let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.range(of: #"^当前有\s*[0-9]+\s*台设备正在控制此电脑[。.]?$"#,
                             options: .regularExpression) != nil,
                  let count = Int(text.filter({ $0.isNumber })) else {
                partialInbound = true
                continue
            }
            counts.insert(count)
        }
    }
}
