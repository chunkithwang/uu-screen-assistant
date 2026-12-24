"""Exercise mode choice, debouncing and safety without touching a display."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
tests = """
import Foundation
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
var filter = ViewportFilter()
precondition(filter.update(hd, at:0) == nil)
precondition(filter.update(wide, at:0.3) == nil)
precondition(filter.update(wide, at:0.6) == nil)
precondition(filter.update(wide, at:0.9) == wide)
precondition(filter.update(wide, at:2) == nil)
precondition(filter.update(wide, at:9) == wide)
precondition(filter.update(nil, at:10) == nil)
precondition(filter.update(hd, at:10.1) == nil)
precondition(filter.update(hd, at:10.7) == hd)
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
print("HiDPI selection, debounce and inbound session safeguards passed")
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / "main.swift"
    script.write_text(tests)
    binary = Path(tmp) / "test"
    subprocess.run(["swiftc","-module-cache-path",str(root/"cache"),str(root/"WindowSync.swift"),str(root/"SyncRole.swift"),str(root/"UUConnectionStatus.swift"),str(script),"-o",str(binary)],check=True)
    subprocess.run([str(binary),tmp],check=True)
