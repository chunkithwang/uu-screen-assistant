import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@main
enum UUDisplayProbe {
    static func main() {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        let overlay: Any = windows.map { $0.contains { ($0[kCGWindowOwnerName as String] as? String) == "UURemoteServer" } } as Any? ?? NSNull()
        var result: [String: Any] = ["overlay": overlay, "trusted": AXIsProcessTrusted(), "controllers": NSNull()]
        func attr(_ e: AXUIElement, _ name: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
        func walk(_ e: AXUIElement, _ depth: Int, _ out: inout [AXUIElement]) { guard depth < 20 && out.count < 5000 else { return }; out.append(e); for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, depth+1, &out) } }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote")
        if apps.isEmpty { result["controllers"] = 0; result["outbound"] = false }
        if AXIsProcessTrusted(), let app = apps.first {
         let a = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(a, 0.4)
         if CommandLine.arguments.contains("--open"), let bar = attr(a, kAXExtrasMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
          var items: [AXUIElement] = []; walk(bar as! AXUIElement, 0, &items)
          if let item = items.first(where: { (attr($0, kAXIdentifierAttribute) as? String) == "showWindow" }) { AXUIElementPerformAction(item, kAXPressAction as CFString); Thread.sleep(forTimeInterval: 2) }
         }
         if let wins = attr(a, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty {
          var status = UUConnectionStatus()
          for w in wins {
           var all: [AXUIElement] = []; walk(w, 0, &all)
           let texts = all.compactMap { attr($0, kAXValueAttribute) as? String }
           status.observe(window: texts)
          }
          if let outbound = status.outbound { result["outbound"] = outbound }
          if let n = status.controllers { result["controllers"] = n }
          if !status.controllerNames.isEmpty { result["controllerNames"] = status.controllerNames }
         }
        }
        if let d = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) { print(s) }
    }
}
