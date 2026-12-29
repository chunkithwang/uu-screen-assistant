"""Exercise mode choice, debouncing and safety without touching a display."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
for name in ["WindowSync.swift","TailSync.swift","IPhoneDisplayProfile.swift"]:
    source=(root/name).read_text()
    assert "AXUIElementSetAttributeValue" not in source and "tail.autoFit" not in source
window_sync_source = (root/"WindowSync.swift").read_text()
assert "CGDisplaySetDisplayMode(" not in window_sync_source
assert "CGCompleteDisplayConfiguration(config, .forSession)" in window_sync_source
tests = """
import Foundation
import CoreGraphics
func role(_ n:Int?, _ out:Bool, _ pending:Bool=false, _ active:Bool=false, _ installed:Bool=true) -> SyncRole {
    SyncRole.resolve(incoming:n,outgoing:out,pending:pending,active:active,installed:installed)
}
precondition(role(0,true) == .send && role(nil,true,false,false,false) == .send)
precondition(role(0,false) == .idle && role(nil,false) == .idle)
precondition(role(1,false,true,true) == .receive)
precondition(role(1,true,true,true) == .mixed && SyncRole.mixed.wire == "receive")
precondition(role(2,true,true,true).wire == "idle")
precondition(role(1,true,true,false) == .pending && role(0,true,true,false) == .pending)
precondition(role(1,false,false,false,false) == .unavailable)
precondition(role(nil,true,true,true).wire == "idle")
let hd = Viewport(1920,1080), wide = Viewport(2560,1440), retina = Viewport(1440,900)
let options = [Viewport(800,450), hd, wide, retina, Viewport(1280,720)]
for target in [hd, wide, retina] {
    precondition(target.best(in: options,current:wide) == target)
}
precondition(Viewport(0,0).best(in:options,current:hd) == nil)
precondition(Viewport(2294,1290).best(in:options,current:wide) == wide)
precondition(hd.best(in:[],current:hd) == nil)
let viewport = Viewport(1893,1028)
let screen = Viewport(1293,808)
let old = [Viewport(5120,2880),wide,retina,hd]
let defaults = "[[Optional(5120), Optional(2880), Optional(0)], [Optional(2560), Optional(1440), Optional(0)], [Optional(1440), Optional(900), Optional(0)], [Optional(1920), Optional(1080), Optional(0)]]"
precondition(VirtualModes.parse(defaults) == old)
precondition(VirtualModes.parse("[[Optional(1828), Optional(1028)]]") == [Viewport(1828,1028)])
for bad in ["", "[[1234]]", "[[1024,768,60]]","[[0,0]]","[[1920,1080],null]","[]","bad"] {
    precondition(VirtualModes.parse(bad) == nil)
}
precondition(screen.best(in:old,current:hd) == retina)
precondition(viewport.best(in:old,current:hd) == hd)
for v in [screen,viewport,Viewport(1748,1003),Viewport(1828,1028)] {
    precondition(v.desktop == v)
    let plan = VirtualModes.extending(old,with:v,current:hd,history:nil)!
    precondition(plan.list == old + [v])
    precondition(v.best(in:plan.list,current:hd) == v)
    precondition(VirtualModes.extending(plan.list,with:v,current:hd,history:plan) == nil)
}
precondition(VirtualModes.extending([hd],with:screen,current:hd,history:nil) == nil)
precondition(VirtualModes.extending(old,with:Viewport(9999,2000),current:hd,history:nil) == nil)
precondition(Viewport(5120,2880).desktop == wide)
precondition(Viewport(640,400).desktop == Viewport(1024,640))
precondition(Viewport(0,0).desktop == nil)
var history = VirtualModes.History(list:old,generated:[])
for w in 1300...1350 {
    history = VirtualModes.extending(history.list,with:Viewport(w,820),current:Viewport(1300,820),history:history)!
    precondition(history.list.starts(with:old) && history.list.contains(Viewport(1300,820)))
    precondition(history.generated.count <= 16)
}
let custom = history.list + [Viewport(1800,988)]
precondition(VirtualModes.extending(custom,with:screen,current:hd,history:history)?.list == custom+[screen])
// Reordered list by BetterDisplay still preserves generated rotation
let reordered = Array(history.list.reversed())
let rotated = VirtualModes.extending(reordered,with:Viewport(1212,794),current:Viewport(1300,820),history:history)!
precondition(rotated.generated.count == 16 && rotated.list.contains(Viewport(1212,794)) && rotated.list.count == reordered.count)
// Refreshing an already-present mode toggles a harmless generated sentinel without touching user modes
let baseWithCustom = old + [Viewport(2274, 1177)]
let baseHistory = VirtualModes.History(list: baseWithCustom, generated: [Viewport(2274, 1177)])
precondition(VirtualModes.refreshing(baseWithCustom, keeping: wide, current: wide, history: baseHistory) == nil)
let ref1 = VirtualModes.refreshing(baseWithCustom, keeping: wide, current: Viewport(2274, 1177), history: baseHistory)!
precondition(ref1.list != baseWithCustom && ref1.list.contains(wide) && ref1.list.contains(Viewport(2274, 1177)))
precondition(old.allSatisfy { ref1.list.contains($0) })
let ref2 = VirtualModes.refreshing(ref1.list, keeping: Viewport(2274, 1177), current: wide, history: ref1)!
precondition(ref2.list == baseWithCustom && ref2.generated == [Viewport(2274, 1177)])
// If desired itself is 1024x640, refreshing picks an alternate sentinel instead of removing desired
let withTiny = old + [Viewport(1024, 640)]
let tinyHist = VirtualModes.History(list: withTiny, generated: [Viewport(1024, 640)])
let refTiny = VirtualModes.refreshing(withTiny, keeping: Viewport(1024, 640), current: wide, history: tinyHist)!
precondition(refTiny.list.contains(Viewport(1024, 640)) && refTiny.list.contains(Viewport(1024, 642)))
let applyOk = VirtualModes.ApplyState()
precondition(!applyOk.failed)
applyOk.finish(ok: true)
precondition(!applyOk.failed)
let applyErr = VirtualModes.ApplyState()
applyErr.finish(ok: false)
precondition(applyErr.failed)
let stamp = Date()
var attempts = VirtualResize.Attempts()
precondition(attempts.allow(viewport,session:stamp))
precondition(!attempts.allow(viewport,session:stamp))
precondition(attempts.allow(viewport,session:stamp.addingTimeInterval(1)))
precondition(attempts.canBuild(now:1))
precondition(!attempts.canBuild(now:2))
precondition(attempts.canBuild(now:4))
var drag = ViewportFilter()
precondition(drag.update(hd,at:0,dragging:true) == nil)
precondition(drag.update(viewport,at:3,dragging:true) == nil)
precondition(drag.update(viewport,at:5,dragging:true) == nil)
precondition(drag.update(viewport,at:5.1) == nil)
precondition(drag.update(viewport,at:6) == viewport)
precondition(drag.update(viewport,at:7) == nil)
precondition(drag.update(viewport,at:15) == viewport)
var filter = ViewportFilter()
precondition(filter.update(hd, at:0) == nil)
precondition(filter.update(wide, at:0.3) == nil)
precondition(filter.update(wide, at:0.6) == nil)
precondition(filter.update(wide, at:0.9) == nil)
precondition(filter.update(wide, at:1.1) == wide)
precondition(filter.update(wide, at:2) == nil)
precondition(filter.update(wide, at:9.2) == wide)
precondition(filter.update(nil, at:10) == nil)
precondition(filter.update(hd, at:10.1) == nil)
precondition(filter.update(hd, at:11.0) == hd)
let dir = URL(fileURLWithPath:CommandLine.arguments[1])
let fm = FileManager.default
func touch(_ name:String) { fm.createFile(atPath:dir.appendingPathComponent(name).path,contents:Data()) }
func sample(_ phase:String="active", _ controllers:Int=1, _ age:Double=0, _ trusted:Bool=true) {
    let data = try! JSONSerialization.data(withJSONObject:["controllers":controllers,"trusted":trusted,"phase":phase,"updatedAt":Date().timeIntervalSince1970-age])
    try! data.write(to:dir.appendingPathComponent("status.json"))
}
sample()
precondition(!VirtualResize.active(dir))
touch("session.json")
precondition(VirtualResize.active(dir))
sample("waiting",0); precondition(!VirtualResize.active(dir))
sample("restoring"); precondition(!VirtualResize.active(dir))
sample("active",2); precondition(!VirtualResize.active(dir))
sample("active",1,7); precondition(!VirtualResize.active(dir))
sample("active",1,0,false); precondition(!VirtualResize.active(dir))
sample(); touch("paused"); precondition(!VirtualResize.active(dir))
let identifiers = "{\\"UUID\\":\\"29D379A5-0473-4FAD-9609-2BC78B9E5B8B\\",\\"deviceType\\":\\"Display\\",\\"displayID\\":\\"3\\",\\"model\\":\\"44614\\",\\"name\\":\\"Studio Display\\",\\"tagID\\":\\"13\\",\\"vendor\\":\\"1552\\"},{\\"UUID\\":\\"UNKNOWN\\",\\"deviceType\\":\\"VirtualScreen\\",\\"displayID\\":\\"0\\",\\"model\\":\\"34415\\",\\"name\\":\\"Offline Virtual\\",\\"tagID\\":\\"35\\",\\"vendor\\":\\"2198\\"},{\\"UUID\\":\\"UNKNOWN\\",\\"deviceType\\":\\"VirtualScreen\\",\\"displayID\\":\\"7\\",\\"model\\":\\"34415\\",\\"name\\":\\"UU Remote Virtual\\",\\"tagID\\":\\"36\\",\\"vendor\\":\\"2198\\"}"
precondition(StandaloneVirtualProbe.parseIdentifiers(identifiers, displayID: 7, vendor: 2198, model: 34415) == DisplaySettings(virtualTag: "36", virtualVendor: 2198, virtualModel: 34415))
precondition(StandaloneVirtualProbe.parseIdentifiers(identifiers, displayID: 3, vendor: 1552, model: 44614) == nil)
precondition(StandaloneVirtualProbe.parseIdentifiers(identifiers, displayID: 0, vendor: 2198, model: 34415) == nil)
precondition(StandaloneVirtualProbe.parseIdentifiers(identifiers, displayID: 7, vendor: 2198, model: 99999) == nil)
precondition(StandaloneVirtualProbe.parseIdentifiers("not json", displayID: 7, vendor: 2198, model: 34415) == nil)
precondition(BuiltInVirtualDisplay.isSupported)
var book = BuiltInModeBook()
precondition(book.allModes.first == wide)
precondition(!book.include(wide, current: wide))
precondition(!book.include(Viewport(900, 500), current: wide))
precondition(!book.include(Viewport(3000, 1600), current: wide))
precondition(book.include(Viewport(1796, 956), current: wide))
precondition(!book.include(Viewport(1796, 956), current: wide))
for w in 1300..<1330 {
    _ = book.include(Viewport(w, 820), current: Viewport(1300, 820))
    precondition(book.generated.count <= BuiltInModeBook.maxGenerated)
    precondition(book.allModes.first == wide)
    precondition(book.generated.contains(Viewport(1300, 820)))
}
book.reset()
precondition(book.generated.isEmpty && book.allModes == BuiltInModeBook.baseModes)
// includeIfApplied must not mutate book when pushModes fails, and must retry cleanly next time
var pushCalls = 0
let failApply = book.includeIfApplied(Viewport(1796, 956), current: wide) { _ in
    pushCalls += 1
    return false
}
precondition(!failApply && pushCalls == 1 && !book.allModes.contains(Viewport(1796, 956)))
let okApply = book.includeIfApplied(Viewport(1796, 956), current: wide) { modes in
    pushCalls += 1
    return modes.contains(Viewport(1796, 956))
}
precondition(okApply && pushCalls == 2 && book.allModes.contains(Viewport(1796, 956)))
let cachedApply = book.includeIfApplied(Viewport(1796, 956), current: wide) { _ in
    pushCalls += 1
    return true
}
precondition(cachedApply && pushCalls == 2)
precondition(!book.includeIfApplied(Viewport(900, 500), current: wide) { _ in
    pushCalls += 1
    return true
} && pushCalls == 2)

// Multi-display layout restoration preserves negative X and vertical Y offsets
let savedLayout: [BuiltInVirtualDisplay.DisplayPlacement] = [
    .init(displayID: 10, x: 0, y: 0, width: 2560),
    .init(displayID: 20, x: -1440, y: 240, width: 1440),
    .init(displayID: 30, x: 0, y: -1080, width: 1920)
]
let restored = BuiltInVirtualDisplay.computeRestoredOrigins(
    online: [99, 10, 20, 30],
    previousMain: 10,
    savedLayout: savedLayout,
    widths: [99: 2560, 10: 2560, 20: 1440, 30: 1920]
)
let restoredMap = Dictionary(uniqueKeysWithValues: restored.map { ($0.0, ($0.1, $0.2)) })
precondition(restoredMap[10]! == (0, 0))
precondition(restoredMap[20]! == (-1440, 240))
precondition(restoredMap[30]! == (0, -1080))
precondition(restoredMap[99]!.0 >= 2560 && restoredMap[99]!.1 == 0)

// ControllerGrace holds .send across up to 5 transient missing samples, but drops immediately on
// explicit disconnect, incoming control, or explicit untrusted sample.
var grace = ControllerGrace()
for i in 1...ControllerGrace.maxTransientTicks {
    let d = grace.step(current: .send, rawNext: .idle, rawOutbound: nil, rawIncoming: nil, explicitUntrusted: false)
    precondition(d == .init(role: .send, inGrace: true) && grace.ticks == i)
}
let expired = grace.step(current: .send, rawNext: .idle, rawOutbound: nil, rawIncoming: nil, explicitUntrusted: false)
precondition(expired == .init(role: .idle, inGrace: false) && grace.ticks == 0)
precondition(grace.step(current: .send, rawNext: .idle, rawOutbound: false, rawIncoming: nil, explicitUntrusted: false) == .init(role: .idle, inGrace: false))
precondition(grace.step(current: .send, rawNext: .idle, rawOutbound: nil, rawIncoming: nil, explicitUntrusted: true) == .init(role: .idle, inGrace: false))
precondition(grace.step(current: .send, rawNext: .receive, rawOutbound: nil, rawIncoming: 1, explicitUntrusted: false) == .init(role: .receive, inGrace: false))

// Standalone inbound safeguard: untrusted or explicit non-1 counts must never be overridden by IOKit assertion
let sid = UUID()
let nowT = Date().timeIntervalSince1970
let untrustedSample = ReaderFiles.Sample(session: sid, updated: nowT, trusted: false, controllers: nil, outbound: nil, width: nil, height: nil)
precondition(!VirtualResize.evaluateStandaloneInbound(sample: untrustedSample, session: sid, now: nowT, allowTransientUnknown: false, hasDisplayAssertion: { true }))
precondition(!VirtualResize.evaluateStandaloneInbound(sample: untrustedSample, session: sid, now: nowT, allowTransientUnknown: true, hasDisplayAssertion: { true }))
let twoControllers = ReaderFiles.Sample(session: sid, updated: nowT, trusted: true, controllers: 2, outbound: false, width: nil, height: nil)
precondition(!VirtualResize.evaluateStandaloneInbound(sample: twoControllers, session: sid, now: nowT, allowTransientUnknown: true, hasDisplayAssertion: { true }))
let staleTwoControllers = ReaderFiles.Sample(session: sid, updated: nowT - 5, trusted: true, controllers: 2, outbound: false, width: nil, height: nil)
precondition(!VirtualResize.evaluateStandaloneInbound(sample: staleTwoControllers, session: sid, now: nowT, allowTransientUnknown: true, hasDisplayAssertion: { true }))
let closedWindow = ReaderFiles.Sample(session: sid, updated: nowT, trusted: true, controllers: nil, outbound: nil, width: nil, height: nil)
precondition(VirtualResize.evaluateStandaloneInbound(sample: closedWindow, session: sid, now: nowT, allowTransientUnknown: false, hasDisplayAssertion: { true }))
precondition(!VirtualResize.evaluateStandaloneInbound(sample: closedWindow, session: sid, now: nowT, allowTransientUnknown: false, hasDisplayAssertion: { false }))
let staleOneController = ReaderFiles.Sample(session: sid, updated: nowT - 5, trusted: true, controllers: 1, outbound: false, width: nil, height: nil)
precondition(!VirtualResize.evaluateStandaloneInbound(sample: staleOneController, session: sid, now: nowT, allowTransientUnknown: false, hasDisplayAssertion: { true }))
precondition(VirtualResize.evaluateStandaloneInbound(sample: staleOneController, session: sid, now: nowT, allowTransientUnknown: true, hasDisplayAssertion: { false }))
precondition(!VirtualResize.evaluateStandaloneInbound(sample: nil, session: sid, now: nowT, allowTransientUnknown: false, hasDisplayAssertion: { true }))
precondition(VirtualResize.evaluateStandaloneInbound(sample: nil, session: sid, now: nowT, allowTransientUnknown: true, hasDisplayAssertion: { true }))
// Portrait HiDPI support & iPhone model resolution matching
let iphone16Pro = IPhoneDisplayProfile.match(in: ["iPhone 16 Pro"])!
precondition(iphone16Pro.model == "iPhone 16 Pro" && iphone16Pro.viewport == Viewport(603, 1311))
precondition(iphone16Pro.viewport.isPortrait && iphone16Pro.viewport.valid && iphone16Pro.viewport.isVirtualModeRange)
precondition(iphone16Pro.viewport.desktop == Viewport(603, 1311))
let portraitPlan = VirtualModes.extending(old, with: iphone16Pro.viewport, current: wide, history: nil)!
precondition(portraitPlan.list == old + [Viewport(603, 1311)])
precondition(iphone16Pro.viewport.best(in: portraitPlan.list, current: wide) == Viewport(603, 1311))
precondition(VirtualModes.refreshing(portraitPlan.list, keeping: Viewport(603, 1311), current: wide, history: portraitPlan) != nil)
var portraitBook = BuiltInModeBook()
precondition(portraitBook.include(Viewport(603, 1311), current: wide))
precondition(!portraitBook.include(Viewport(400, 900), current: wide))
precondition(!portraitBook.include(Viewport(660, 1500), current: wide))

// Verify key iPhone models, variants, hardware IDs, custom names, and non-iPhone exclusions
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 16 Pro Max")?.viewport == Viewport(660, 1434))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 17 Pro Max")?.viewport == Viewport(660, 1434))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 18 Pro Max")?.viewport == Viewport(660, 1434))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 17")?.viewport == Viewport(603, 1311))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 17 Pro")?.viewport == Viewport(603, 1311))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 18 Pro")?.viewport == Viewport(603, 1311))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone Air")?.viewport == Viewport(630, 1368))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 17 Air")?.viewport == Viewport(630, 1368))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 16 Plus")?.viewport == Viewport(645, 1398))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 16")?.viewport == Viewport(590, 1278))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 16e")?.viewport == Viewport(585, 1266))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 17e")?.viewport == Viewport(585, 1266))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 15 Pro")?.viewport == Viewport(590, 1278))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 15 Pro Max")?.viewport == Viewport(645, 1398))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 14 Plus")?.viewport == Viewport(642, 1389))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 13 mini")?.viewport == Viewport(540, 1170))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone XS Max")?.viewport == Viewport(621, 1344))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone X")?.viewport == Viewport(562, 1218))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone 11")?.viewport == Viewport(540, 1169))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone SE (3rd generation)")?.viewport == Viewport(540, 960))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone Duo")?.viewport == Viewport(700, 1018))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone17,1")?.viewport == Viewport(603, 1311))
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone17,2")?.viewport == Viewport(660, 1434))
precondition(IPhoneDisplayProfile.match(deviceName: "Chunkit 的 iPhone16ProMax")?.viewport == Viewport(660, 1434))
precondition(IPhoneDisplayProfile.match(deviceName: "我的 iPhone")?.viewport == IPhoneDisplayProfile.genericFallback.viewport)
precondition(IPhoneDisplayProfile.match(deviceName: "MacBook Pro") == nil)
precondition(IPhoneDisplayProfile.match(deviceName: "iPad Pro") == nil)
precondition(IPhoneDisplayProfile.match(deviceName: "iPhone-Dev-MacBook") == nil)
precondition(IPhoneDisplayProfile.match(in: ["iPhone 16 Pro", "MacBook Pro"]) == nil)
precondition(IPhoneDisplayProfile.match(in: []) == nil)

print("HiDPI selection, debounce, built-in virtual display, iPhone portrait matching and inbound session safeguards passed")
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / "main.swift"
    script.write_text(tests)
    bridge_obj = Path(tmp) / "VirtualDisplayBridge.o"
    subprocess.run(["clang","-fobjc-arc","-target","arm64-apple-macosx14.0","-c",str(root/"VirtualDisplayBridge.m"),"-o",str(bridge_obj)],check=True)
    binary = Path(tmp) / "test"
    subprocess.run(["swiftc","-module-cache-path",str(root/"cache"),"-framework","IOKit",str(root/"WindowSync.swift"),str(root/"IPhoneDisplayProfile.swift"),str(root/"ReaderProtocol.swift"),str(root/"BuiltInVirtualDisplay.swift"),str(root/"SyncRole.swift"),str(root/"UUConnectionStatus.swift"),str(script),str(bridge_obj),"-o",str(binary)],check=True)
    subprocess.run([str(binary),tmp],check=True)
