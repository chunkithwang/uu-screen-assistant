"""Simulate a panel upgrade without granting permissions or touching a real reader."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
for name in ("WindowSync.swift","TailSync.swift","ReaderClient.swift","Panel.swift"):
    source = (root/name).read_text()
    assert "AXIsProcessTrusted" not in source and "AXUIElement" not in source
reader = (root/"WindowReader.swift").read_text()
assert "AXUIElementSetAttributeValue" not in reader and "AXUIElementPerformAction" not in reader

tests = """
import Foundation
let tmp = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let first = tmp.appendingPathComponent("first.zip")
let next = tmp.appendingPathComponent("next.zip")
let dir = tmp.appendingPathComponent("installed")
let another = tmp.appendingPathComponent("new-install")
let app = dir.appendingPathComponent(ReaderFiles.appName)
let exe = app.appendingPathComponent("Contents/MacOS/UUWindowReader")
func check(_ condition: Bool, _ line: Int = #line) {
    if !condition { fatalError("Failed at line \\(line)") }
}
check((try? ReaderInstall.prepare(in:dir,archive:first,pinned:nil,consent:false)) == nil)
check(!FileManager.default.fileExists(atPath:app.path))
let id = try ReaderInstall.prepare(in:dir,archive:first,pinned:nil,consent:true)
let inode = try FileManager.default.attributesOfItem(atPath:exe.path)[.systemFileNumber] as! NSNumber
let newer = try ReaderInstall.prepare(in:another,archive:next,pinned:nil,consent:true)
check(id != newer)
let old = try ReaderInstall.prepare(in:dir,archive:next,pinned:id,consent:false)
let afterwards = try FileManager.default.attributesOfItem(atPath:exe.path)[.systemFileNumber] as! NSNumber
check(old == id && afterwards == inode)
check((try? ReaderInstall.prepare(in:dir,archive:next,pinned:newer,consent:true)) == nil)
check((try? ReaderInstall.prepare(in:dir,archive:next,pinned:nil,consent:true)) == nil)
try Data("changed".utf8).write(to:app.appendingPathComponent("Contents/Resources/AppIcon.icns"))
check((try? ReaderInstall.prepare(in:dir,archive:next,pinned:id,consent:false)) == nil)
let uuid = UUID()
let r = ReaderFiles.Sample(session:uuid,updated:7,trusted:true,controllers:0,outbound:true,width:1748,height:1003,controllerNames:["iPhone 16 Pro"])
try ReaderFiles.save(r,to:dir.appendingPathComponent("sample.json"))
let copy = ReaderFiles.load(ReaderFiles.Sample.self,from:dir.appendingPathComponent("sample.json"))!
check(copy.valid(for:uuid,at:9) && copy.controllerNames == ["iPhone 16 Pro"])
check(!copy.valid(for:UUID(),at:9) && !copy.valid(for:uuid,at:11) && !copy.valid(for:uuid,at:6))
let bad = ReaderFiles.Sample(session:uuid,updated:7,trusted:false,controllers:nil,outbound:nil,width:1748,height:1003)
check(!bad.valid(for:uuid,at:9))
let badNames = ReaderFiles.Sample(session:uuid,updated:7,trusted:false,controllers:nil,outbound:nil,width:nil,height:nil,controllerNames:["iPhone 16 Pro"])
check(!badNames.valid(for:uuid,at:9))
let lease = ReaderFiles.Lease(session:uuid,pid:10,updated:7)
check(lease.current(at:9) && !lease.current(at:15))

// Multi-window device name extraction and paired-device filtering
check(UUViewerMatcher.extractDeviceName(headerTexts:["显示屏1 (UU Remote Virtual)","Mac mini M4 Pro"]) == "Mac mini M4 Pro")
check(UUViewerMatcher.extractDeviceName(headerTexts:["超级屏","16F-PC47"]) == "16F-PC47")
check(UUViewerMatcher.extractDeviceName(headerTexts:["控制中心"],windowTitle:"Fallback Mac") == "Fallback Mac")
let w1 = ReaderFiles.WindowSample(name:"Mac mini M4 Pro",width:2032,height:1013)
let w2 = ReaderFiles.WindowSample(name:"16F-PC47",width:1896,height:1028)
let multi = ReaderFiles.Sample(session:uuid,updated:7,trusted:true,controllers:0,outbound:true,width:nil,height:nil,windows:[w1,w2])
check(multi.valid(for:uuid,at:9))
check(UUViewerMatcher.resolve(sample:multi,targetName:"mac mini m4 pro") == .matched(width:2032,height:1013,name:"Mac mini M4 Pro"))
check(UUViewerMatcher.resolve(sample:multi,targetName:"16F-PC47") == .matched(width:1896,height:1028,name:"16F-PC47"))
check(UUViewerMatcher.resolve(sample:multi,targetName:"") == .ambiguousMultiple(available:["Mac mini M4 Pro","16F-PC47"]))
check(UUViewerMatcher.resolve(sample:multi,targetName:"Studio") == .missingTarget(target:"Studio",available:["Mac mini M4 Pro","16F-PC47"]))
let single = ReaderFiles.Sample(session:uuid,updated:7,trusted:true,controllers:0,outbound:true,width:2032,height:1013,windows:[w1])
check(UUViewerMatcher.resolve(sample:single,targetName:"") == .matched(width:2032,height:1013,name:"Mac mini M4 Pro"))
check(UUViewerMatcher.resolve(sample:single,targetName:"16F-PC47") == .missingTarget(target:"16F-PC47",available:["Mac mini M4 Pro"]))
let dup = ReaderFiles.Sample(session:uuid,updated:7,trusted:true,controllers:0,outbound:true,width:nil,height:nil,windows:[w1,w1])
check(UUViewerMatcher.resolve(sample:dup,targetName:"Mac mini M4 Pro") == .ambiguousTarget(target:"Mac mini M4 Pro",count:2))
// Fullscreen collapsed viewer fallback name extraction & disambiguation
let mainItems: [(role: String, value: String, desc: String)] = [
    ("AXStaticText", "我的设备", ""),
    ("AXStaticText", "在线", ""),
    ("AXStaticText", "无关标签", ""),
    ("AXImage", "", "icon device macos 20 on"),
    ("AXStaticText", "公司电脑", ""),
    ("AXImage", "", "icon device controlling count "),
    ("AXStaticText", "1", ""),
    ("AXImage", "", "icon device win 20 on"),
    ("AXStaticText", "16F-PC47", ""),
    ("AXStaticText", "已建立远程连接", ""),
    ("AXStaticText", "显示远控窗口", ""),
    ("AXStaticText", "本机", ""),
    ("AXStaticText", "在线", ""),
    ("AXStaticText", "公司电脑", "")
]
let parsedMain = UUViewerMatcher.extractActiveControlledDevices(from: mainItems)
check(parsedMain.active == ["公司电脑"] && parsedMain.localSelected == "公司电脑")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: "公司电脑", knownWindowNames: [], mainWindowActive: [], localSelected: nil, unnamedFullscreenCount: 2) == "公司电脑")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: nil, knownWindowNames: [], mainWindowActive: ["公司电脑"], localSelected: nil, unnamedFullscreenCount: 1) == "公司电脑")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: nil, knownWindowNames: ["16F-PC47"], mainWindowActive: ["公司电脑", "16F-PC47"], localSelected: nil, unnamedFullscreenCount: 1) == "公司电脑")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: nil, knownWindowNames: [], mainWindowActive: ["公司电脑", "16F-PC47"], localSelected: "公司电脑", unnamedFullscreenCount: 1) == "公司电脑")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: nil, knownWindowNames: [], mainWindowActive: ["公司电脑", "16F-PC47"], localSelected: nil, unnamedFullscreenCount: 1) == "")
check(UUViewerMatcher.resolveFullscreenFallbackName(cached: nil, knownWindowNames: [], mainWindowActive: ["公司电脑"], localSelected: "公司电脑", unnamedFullscreenCount: 2) == "")

// Legacy reader without windows field
check(UUViewerMatcher.resolve(sample:r,targetName:"") == .matched(width:1748,height:1003,name:""))
check(UUViewerMatcher.resolve(sample:r,targetName:"Mac mini M4 Pro") == .legacyNeedsUpgrade(target:"Mac mini M4 Pro"))
// Explicit upgrade replaces modified/older reader cleanly
let upgraded = try ReaderInstall.replace(in:dir,archive:next)
check(upgraded.identity == newer && !upgraded.keptGrant)
check((try ReaderInstall.prepare(in:dir,archive:next,pinned:upgraded.identity,consent:false)) == newer)

// Ad-hoc readers are bound to their hash: an update never replaces them silently
let adhoc = tmp.appendingPathComponent("adhoc")
let adhocID = try ReaderInstall.prepare(in:adhoc,archive:first,pinned:nil,consent:true)
check(ReaderInstall.refresh(in:adhoc,archive:next,pinned:adhocID) == nil)
check((try ReaderInstall.prepare(in:adhoc,archive:next,pinned:adhocID,consent:false)) == adhocID)
// A stable signing requirement lets a newer build take over and keep the grant
let stableFirst = tmp.appendingPathComponent("stable-first.zip"), stableNext = tmp.appendingPathComponent("stable-next.zip")
let stable = tmp.appendingPathComponent("stable")
let stableID = try ReaderInstall.prepare(in:stable,archive:stableFirst,pinned:nil,consent:true)
check(ReaderInstall.refresh(in:stable,archive:stableNext,pinned:adhocID) == nil)
check(ReaderInstall.refresh(in:stable,archive:stableFirst,pinned:stableID) == nil)
let refreshed = ReaderInstall.refresh(in:stable,archive:stableNext,pinned:stableID)
check(refreshed != nil && refreshed != stableID)
check((try ReaderInstall.prepare(in:stable,archive:stableNext,pinned:refreshed,consent:false)) == refreshed)
check(ReaderInstall.refresh(in:stable,archive:stableFirst,pinned:refreshed!) == nil)
check((try ReaderInstall.replace(in:stable,archive:stableNext)).keptGrant)
check((try FileManager.default.contentsOfDirectory(atPath:stable.path)) == [ReaderFiles.appName])

// Reconnecting is not reported as a missing permission, and retries never give up
check(!ReaderState.connecting.needsAttention && !ReaderState.ready.needsAttention)
check(ReaderState.needsGrant.needsAttention && ReaderState.notInstalled.needsAttention)
var retry = ReaderRetry()
check(!retry.due(silentFor:2) && retry.due(silentFor:3.5) && retry.due(silentFor:3.5) && !retry.exhausted)
check(retry.due(silentFor:3.5) && retry.exhausted && !retry.due(silentFor:14) && retry.due(silentFor:16))
retry.reset()
check(!retry.exhausted)
print("Reader install consent, update identity/inode, modified bundle rejection, stale lease, sample validation and multi-window matching passed")
"""
def run(*args):
    subprocess.run(args, check=True)

with tempfile.TemporaryDirectory() as name:
    tmp = Path(name)
    app = tmp / 'UU 窗口读取器.app'
    (app/'Contents/MacOS').mkdir(parents=True)
    (app/'Contents/Resources').mkdir()
    (app/'Contents/Resources/AppIcon.icns').write_bytes((root/'AppIcon.icns').read_bytes())
    (app/'Contents/Info.plist').write_bytes((root/'Reader.Info.plist').read_bytes())
    run("swiftc","-target","arm64-apple-macosx14.0","-module-cache-path",root/"cache","-parse-as-library",root/"WindowReader.swift",
        root/"ReaderProtocol.swift",root/"UUConnectionStatus.swift","-o",app/"Contents/MacOS/UUWindowReader")
    for tag,build in [("first",1),("next",2)]:
        run("plutil","-replace","CFBundleVersion","-string",str(build),app/"Contents/Info.plist")
        run("codesign","--force","--sign","-",app)
        run("ditto","-c","-k","--norsrc","--keepParent",app,tmp/(tag+".zip"))
        # Same identifier-only requirement in both builds stands in for a shared certificate.
        run("codesign","--force","--sign","-","-r=designated => identifier \"local.uudisplay.windowreader\"",app)
        run("ditto","-c","-k","--norsrc","--keepParent",app,tmp/("stable-"+tag+".zip"))
    script = tmp / "main.swift"
    script.write_text(tests)
    run("swiftc","-target","arm64-apple-macosx14.0","-module-cache-path",root/"cache",root/"ReaderClient.swift",root/"ReaderProtocol.swift",script,"-o",tmp/"test")
    run(tmp/"test",tmp)
