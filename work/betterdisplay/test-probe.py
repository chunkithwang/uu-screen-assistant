"""Run the real Swift classifier without touching UU or any displays."""
from pathlib import Path
import subprocess
import tempfile

source = Path(__file__).with_name("UUConnectionStatus.swift")
cases = """
func check(_ windows: [[String]], _ count: Int?, _ outgoing: Bool?, line: UInt = #line) {
    var status = UUConnectionStatus()
    for window in windows { status.observe(window: window) }
    precondition(status.controllers == count && status.outbound == outgoing, "case at line \\(line)")
}

let idle = ["我的设备", "全部设备"]
let heading = ["本机被控中"]
let summary = ["当前有 1 台设备正在控制此电脑"]
let incoming = heading + summary
let outgoing = ["已建立远程连接", "远程控制", "连接时长"]
check([], nil, nil)
check([idle], 0, false)
check([idle + incoming], 1, false)
check([idle + incoming + ["断开所有远控"]], 1, false)
check([idle + heading + ["当前有 12 台设备正在控制此电脑"]], 12, false)
check([idle + outgoing], 0, true)
check([outgoing], nil, true)
check([idle + outgoing + incoming], 1, true)
check([idle + heading, summary], nil, false)
check([idle + summary], nil, false)
check([idle + heading], nil, false)
check([idle + heading + ["当前有 0 台设备正在控制此电脑"]], 0, false)
check([idle + incoming, heading + ["当前有 0 台设备正在控制此电脑"]], nil, false)
check([idle + heading + ["示例：当前有 1 台设备正在控制此电脑"]], nil, false)
print("UU window direction and collapsed controls passed")
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / "main.swift"
    script.write_text(source.read_text() + "\n" + cases)
    subprocess.run(["swift", "-module-cache-path", str(Path(tmp) / "cache"), str(script)], check=True)
