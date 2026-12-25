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
let r = ReaderFiles.Sample(session:uuid,updated:7,trusted:true,controllers:0,outbound:true,width:1748,height:1003)
try ReaderFiles.save(r,to:dir.appendingPathComponent("sample.json"))
let copy = ReaderFiles.load(ReaderFiles.Sample.self,from:dir.appendingPathComponent("sample.json"))!
check(copy.valid(for:uuid,at:9))
check(!copy.valid(for:UUID(),at:9) && !copy.valid(for:uuid,at:11) && !copy.valid(for:uuid,at:6))
let bad = ReaderFiles.Sample(session:uuid,updated:7,trusted:false,controllers:nil,outbound:nil,width:1748,height:1003)
check(!bad.valid(for:uuid,at:9))
let lease = ReaderFiles.Lease(session:uuid,pid:10,updated:7)
check(lease.current(at:9) && !lease.current(at:15))
print("Reader install consent, update identity/inode, modified bundle rejection, stale lease and sample validation passed")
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
    script = tmp / "main.swift"
    script.write_text(tests)
    run("swiftc","-target","arm64-apple-macosx14.0","-module-cache-path",root/"cache",root/"ReaderClient.swift",root/"ReaderProtocol.swift",script,"-o",tmp/"test")
    run(tmp/"test",tmp)
