"""Exercise mode choice, debouncing and safety without touching a display."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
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
let fitted = Viewport(1828,1028)
precondition(viewport.best(in:options,current:hd) == hd)
precondition(viewport.adjustment(for:hd) == fitted)
precondition(fitted.adjustment(for:hd) == nil)
precondition(Viewport(1800,1100).adjustment(for:hd) == Viewport(1800,1013))
precondition(Viewport(1800,1100).best(in:options,current:hd) == hd)
precondition(Viewport(1921,1080).adjustment(for:hd) == nil)
precondition(Viewport(2600,900).adjustment(for:hd) == nil)
precondition(Viewport(0,0).adjustment(for:hd) == nil)
precondition(Viewport(640,500).adjustment(for:retina) == nil)
precondition(Viewport(1900,1300).best(in:options,current:hd) == retina)
let screen = CGRect(x:0,y:0,width:1920,height:1080)
precondition(UUWindow.managedFrame(screen,visible:screen))
precondition(UUWindow.managedFrame(CGRect(x:8,y:8,width:948,height:1064),visible:screen))
precondition(UUWindow.managedFrame(CGRect(x:960,y:540,width:960,height:540),visible:screen))
precondition(!UUWindow.managedFrame(CGRect(x:12,y:0,width:1893,height:1068),visible:screen))
let stamp = Date()
for w in stride(from:800,through:3200,by:23) {
    for h in stride(from:600,through:2100,by:19) {
        let view = Viewport(w,h)
        for cur in [hd,wide,retina] {
            let modes = [hd,wide,retina]
            guard let chosen = view.best(in:modes,current:cur), let fit = view.adjustment(for:chosen) else { continue }
            precondition(fit.width <= w && fit.height <= h)
            precondition(fit.width == w || fit.height == h)
            precondition(fit.adjustment(for:chosen) == nil)
            var feedback = VirtualResize.Attempts()
            precondition(feedback.allow(view,session:stamp,current:cur))
            precondition(!feedback.allow(fit,session:stamp,current:chosen))
            precondition(!feedback.allow(fit,session:stamp,current:chosen))
        }
    }
}
var attempts = VirtualResize.Attempts()
precondition(attempts.allow(viewport,session:stamp,current:hd))
precondition(!attempts.allow(viewport,session:stamp,current:hd))
precondition(attempts.allow(viewport,session:stamp.addingTimeInterval(1),current:hd))
var drag = ViewportFilter()
precondition(drag.update(hd,at:0,dragging:true) == nil)
precondition(drag.update(viewport,at:3,dragging:true) == nil)
precondition(drag.update(viewport,at:5,dragging:true) == nil)
precondition(drag.update(viewport,at:5.1) == nil)
precondition(drag.update(viewport,at:6) == viewport)
drag.adjusted(to:fitted,at:6.5)
precondition(drag.update(fitted,at:8) == nil)
precondition(drag.update(fitted,at:15) == fitted)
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
print("HiDPI selection, debounce and inbound session safeguards passed")
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / "main.swift"
    script.write_text(tests)
    binary = Path(tmp) / "test"
    subprocess.run(["swiftc","-module-cache-path",str(root/"cache"),str(root/"WindowSync.swift"),str(root/"SyncRole.swift"),str(root/"UUConnectionStatus.swift"),str(script),"-o",str(binary)],check=True)
    subprocess.run([str(binary),tmp],check=True)
