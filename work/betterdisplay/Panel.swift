import SwiftUI
import Sparkle
import AppKit
import CoreGraphics
import Foundation
@_silgen_name("UUCapsRead") func UUCapsRead(_ value:UnsafeMutablePointer<Int32>)->Int32
@_silgen_name("UUCapsSet") func UUCapsSet(_ value:Int32)->Int32

final class Model: ObservableObject {
 @Published var headline="正在读取状态…"
 @Published var details=""
 @Published var activity=""
 @Published var displays=""
 @Published var services=""
 @Published var direction=""
 @Published var error=""
 @Published var paused=false
 @Published var busy=false
 @Published var login=false
 @Published var running=false
 @Published var caps:Bool? = nil
 @Published var capsFlag:Bool? = nil
 @Published var capsError=""
 @Published var capsBusy=false
 let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/UUDisplayGuard")
 let labels=["local.uudisplay.guard","local.uudisplay.watchdog","local.uudisplay.panel"]
 var timer: Timer?
 private var refreshing=false
 private var capsGeneration=0
 init(){ refresh(); timer=Timer.scheduledTimer(withTimeInterval: 4, repeats:true){ [weak self] _ in self?.refresh() } }
 func command(_ executable:String,_ args:[String],timeout:Double=15)->(Int32,String){
  let p=Process();p.executableURL=URL(fileURLWithPath:executable);p.arguments=args;let pipe=Pipe();p.standardOutput=pipe;p.standardError=pipe
  do {try p.run();let killer=DispatchWorkItem { if p.isRunning {p.terminate()} };DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:killer);let data=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit();killer.cancel();return(p.terminationStatus,String(data:data,encoding:.utf8) ?? "") } catch{return(-1,error.localizedDescription)}
 }
 func refresh(){
  guard !refreshing else{return};refreshing=true
  let dir=self.dir, labels=self.labels, generation=self.capsGeneration
  DispatchQueue.global(qos:.utility).async {
   var capsRaw:Int32=0; let capsResult=UUCapsRead(&capsRaw)
   let capsState:Bool? = capsResult == 0 ? capsRaw != 0 : nil
   let capsFlag=CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
   let fm=FileManager.default, p=fm.fileExists(atPath:dir.appendingPathComponent("paused").path), session=fm.fileExists(atPath:dir.appendingPathComponent("session.json").path)
   let h=(try? fm.attributesOfItem(atPath:dir.appendingPathComponent("heartbeat").path)[.modificationDate]) as? Date
   let fresh=h.map{Date().timeIntervalSince($0)<30} ?? false
   let guardStatus=self.command("/bin/launchctl",["list",labels[0]]), dog=self.command("/bin/launchctl",["list",labels[1]])
   let enabledResult=self.command("/bin/launchctl",["print-disabled","gui/\(getuid())"])
   let enabled=enabledResult.1
   let allEnabled=enabledResult.0 == 0 && labels.allSatisfy { !enabled.contains("\"\($0)\" => disabled") && fm.fileExists(atPath:fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\($0).plist").path) }
   let log=(try? String(contentsOf:dir.appendingPathComponent("guard.log"),encoding:.utf8)) ?? ""
   let statusData=(try? Data(contentsOf:dir.appendingPathComponent("status.json"))) ?? Data()
   let status=(try? JSONSerialization.jsonObject(with:statusData)) as? [String:Any] ?? [:]
   let statusTime=status["updatedAt"] as? Double ?? 0
   let statusFresh=fresh && !p && Date().timeIntervalSince1970-statusTime >= 0 && Date().timeIntervalSince1970-statusTime < 30
   let trusted = statusFresh && status["trusted"] as? Bool == true
   let incoming: Int? = trusted ? status["controllers"] as? Int : nil
   let outbound: Bool? = trusted ? status["outbound"] as? Bool : nil
   let phase = statusFresh ? status["phase"] as? String : nil
   let reason = status["reason"] as? String
   let directionText = !trusted ? "连接方向：待确认" : (incoming ?? 0)>0 && outbound == true ? "连接方向：本机被控，同时控制其他设备" : (incoming ?? 0)>0 ? "连接方向：其他设备控制本机" : outbound == true ? "连接方向：本机控制其他设备" : incoming == 0 && outbound == false ? "连接方向：当前无远程会话" : "连接方向：待确认"
   let translations:[(String,String)] = [("remote virtual session active","远程会话已切换到虚拟屏"),("physical displays restored","实体屏已恢复"),("displays sleeping after UU disconnect","远程断开后显示器已休眠"),("automation resumed","自动切换已恢复"),("restore incomplete","显示器恢复未完成，正在等待处理"),("transition error","自动切换遇到问题"),("recovering unfinished session","正在恢复未完成的会话")]
   let lines=log.split(separator:"\n").compactMap { line -> String? in
    guard let pair=translations.first(where:{line.contains($0.0)}) else{return nil}; return "\(line.prefix(19))  \(pair.1)"
   }.suffix(5).joined(separator:"\n")
   var count:UInt32=0; CGGetOnlineDisplayList(0,nil,&count); var ids=[CGDirectDisplayID](repeating:0,count:Int(count)); CGGetOnlineDisplayList(count,&ids,&count)
   let entries=[(1552 as UInt32,44614 as UInt32,"Studio"),(1507,10128,"竖屏"),(DisplaySettings.local.virtualVendor,DisplaySettings.local.virtualModel,"虚拟屏")]
   let displayText=entries.map { vendor,model,name in
    if let id=ids.first(where:{CGDisplayVendorNumber($0)==vendor && CGDisplayModelNumber($0)==model}) {return "\(name)：在线\(CGDisplayIsMain(id) != 0 ? " · 主屏" : "")"};return "\(name)：未连接"
   }.joined(separator:"    ")
   let guardAlive=guardStatus.0==0 && guardStatus.1.contains("\"PID\"") && fresh
   let dogAlive=dog.0==0 && dog.1.contains("\"PID\"")
   let run=guardAlive && dogAlive
   let serviceText="自动切换：\(guardAlive ? "运行中" : "未运行")    恢复保护：\(dogAlive ? "运行中" : "未运行")"
   let virtualOnline=ids.contains{CGDisplayVendorNumber($0)==DisplaySettings.local.virtualVendor && CGDisplayModelNumber($0)==DisplaySettings.local.virtualModel}
   let title = !guardAlive && !dogAlive ? "未启动" : !run ? "需要处理" : p ? "已暂停" : session && phase == "restoring" ? "正在恢复显示器" : session && phase == "connecting" ? "正在切换显示器" : session && trusted && (incoming ?? 0)>0 && virtualOnline ? "远程连接中" : session ? "连接状态待确认" : "运行中"
   let physicalOnline=ids.contains{(CGDisplayVendorNumber($0)==1552 && CGDisplayModelNumber($0)==44614) || (CGDisplayVendorNumber($0)==1507 && CGDisplayModelNumber($0)==10128)}
   let info = !run ? "后台服务未运行或心跳已过期。" : p && reason == "transition_failed" ? "自动切换未完成，已暂停。可先恢复双屏后重试。" : p && reason == "restore_failed" ? "显示器恢复未完成，已暂停。请先恢复双屏。" : p ? "自动切换已暂停，可随时恢复。" : session && phase == "active" && virtualOnline && !physicalOnline ? "正在使用虚拟屏，实体屏已关闭。" : session ? "显示器切换或恢复正在进行。" : "正在等待其他设备控制本机。"
   DispatchQueue.main.async {self.refreshing=false;if !self.capsBusy && generation == self.capsGeneration {self.caps=capsState;self.capsFlag=capsFlag};self.running=run;self.paused=p;self.headline=title;self.details=info;self.activity=lines;self.displays=displayText;self.services=serviceText;self.direction=directionText;self.login=allEnabled}
  }
 }
 func action(_ name:String){
  guard !busy else{return};busy=true;error=""
  DispatchQueue.global(qos:.userInitiated).async {
   var result:(Int32,String)=(0,"")
   if name=="restore" {
    let hasSnapshot=FileManager.default.fileExists(atPath:self.dir.appendingPathComponent("session.json").path)
    var count:UInt32=0;CGGetOnlineDisplayList(0,nil,&count);var ids=[CGDirectDisplayID](repeating:0,count:Int(count));CGGetOnlineDisplayList(count,&ids,&count)
    let anyPhysical=ids.contains{(CGDisplayVendorNumber($0)==1552 && CGDisplayModelNumber($0)==44614) || (CGDisplayVendorNumber($0)==1507 && CGDisplayModelNumber($0)==10128)}
    if !hasSnapshot && !anyPhysical {result=(-1,"没有可用的恢复记录，请打开 BetterDisplay 重新连接实体屏。")}
    else {result=self.command("/usr/bin/python3",[self.dir.appendingPathComponent("guard.py").path,"restore"],timeout:240)}
   }
   if name=="resume" {
    let bd="/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay"
    let setting=self.command("/usr/bin/defaults",["read","pro.betterdisplay.BetterDisplay","displayAllowDisconnectAll"])
    let virtual=self.command(bd,["get","-tagID="+DisplaySettings.local.virtualTag,"-identifiers"])
    var count:UInt32=0;CGGetOnlineDisplayList(0,nil,&count);var ids=[CGDirectDisplayID](repeating:0,count:Int(count));CGGetOnlineDisplayList(count,&ids,&count)
    let physical=ids.contains{(CGDisplayVendorNumber($0)==1552 && CGDisplayModelNumber($0)==44614) || (CGDisplayVendorNumber($0)==1507 && CGDisplayModelNumber($0)==10128)}
    let snapshot=FileManager.default.fileExists(atPath:self.dir.appendingPathComponent("session.json").path)
    if setting.0 != 0 || setting.1.trimmingCharacters(in:.whitespacesAndNewlines) != "1" || virtual.0 != 0 || (!physical && !snapshot) {result=(-1,"请检查 BetterDisplay 的虚拟屏和连接设置。")}
    else {result=self.command("/usr/bin/python3",[self.dir.appendingPathComponent("guard.py").path,"resume"],timeout:240)}
   }
   if name=="start" {
    let domain="gui/\(getuid())";let disabled=self.command("/bin/launchctl",["print-disabled",domain]).1
    for label in self.labels.prefix(2) {
     if self.command("/bin/launchctl",["list",label]).1.contains("\"PID\"") {continue}
     let wasDisabled=disabled.contains("\"\(label)\" => disabled")
     if wasDisabled {_ = self.command("/bin/launchctl",["enable","\(domain)/\(label)"])}
     let path=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist").path
     var r=self.command("/bin/launchctl",["kickstart","\(domain)/\(label)"])
     if r.0 != 0 {r=self.command("/bin/launchctl",["bootstrap",domain,path])}
     if wasDisabled {_ = self.command("/bin/launchctl",["disable","\(domain)/\(label)"])}
     if r.0 != 0 {result=r;break}
    }
   }
   DispatchQueue.main.async {self.busy=false;if result.0 != 0 {self.error="操作未完成：\(result.1)"};self.refresh()}
  }
 }
 func changeCaps(_ toggle:Bool) {
  guard !capsBusy else{return};capsGeneration+=1;capsBusy=true;capsError=""
  DispatchQueue.global(qos:.userInitiated).async {
   var raw:Int32=0;let read=UUCapsRead(&raw)
   guard read==0 else {DispatchQueue.main.async {self.capsGeneration+=1;self.caps=nil;self.capsBusy=false;self.capsError="无法读取本机大写锁定状态。"};return}
   let systemCaps=CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
   let target:Int32 = toggle && systemCaps == (raw != 0) ? (raw == 0 ? 1 : 0) : 0
   let set=UUCapsSet(target)
   var confirmed=false;var hid:Int32=raw;var flags=false
   if set==0 {
    for _ in 0..<6 {
     Thread.sleep(forTimeInterval:0.15)
     let r=UUCapsRead(&hid)
     flags=CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
     if r==0 && hid==target && flags == (target != 0) {confirmed=true;break}
    }
   }
   DispatchQueue.main.async {
    self.capsGeneration+=1;self.capsBusy=false;self.caps = confirmed ? target != 0 : nil;self.capsFlag = flags
    if !confirmed {self.capsError="未能确认本机大写锁定已改变。"}
    self.refresh()
   }
  }
 }
 func setLogin(_ value:Bool){
  guard !busy else{return};busy=true;error=""
  DispatchQueue.global(qos:.userInitiated).async {
   var errors=[String]()
   for label in self.labels {let r=self.command("/bin/launchctl",[value ? "enable":"disable","gui/\(getuid())/\(label)"]);if r.0 != 0 {errors.append(r.1)}}
   DispatchQueue.main.async {self.busy=false;if !errors.isEmpty {self.error="登录设置未完成：\(errors.joined(separator:" "))"};self.refresh()}
  }
 }
}
struct MainView:View {
 @ObservedObject var sync:TailSync
 @State private var showSync = false
 @ObservedObject var model:Model
 private var accent:Color { Color.accentColor }
 private var stateColor:Color { model.headline == "正在读取状态…" ? .secondary : !model.running || model.paused || model.headline.contains("待确认") ? .orange : .green }
 private var shortState:String { model.headline == "正在读取状态…" ? "读取中" : model.headline == "未启动" ? "未启动" : !model.running ? "需要处理" : model.paused ? "已暂停" : model.headline.contains("待确认") ? "状态待确认" : "自动切换运行中" }
 private var stateIcon:String { !model.running ? "exclamationmark.circle" : model.paused ? "pause.circle" : model.headline.contains("恢复") || model.headline.contains("切换") ? "arrow.triangle.2.circlepath" : "display" }
 private var capsText:String { model.caps == nil ? "状态未知" : model.caps != model.capsFlag ? "状态不同步" : model.caps == true ? "已开启" : "已关闭" }
 private var displayItems:[String] {
  let values=model.displays.components(separatedBy:"    ")
  return (0..<3).map { $0 < values.count && !values[$0].isEmpty ? values[$0] : ["Studio：读取中","竖屏：读取中","虚拟屏：读取中"][$0] }
 }
 private var activityLines:[ActivityRow] {
  var occurrences:[String:Int]=[:]
  return model.activity.split(separator:"\n").map { line in
   let text=String(line), number=occurrences[text,default:0];occurrences[text]=number+1
   return ActivityRow(id:"\(text)\u{1f}\(number)",text:text)
  }
 }
 var body:some View {
  ScrollView {
   VStack(alignment:.leading,spacing:14) {
    HStack(alignment:.center,spacing:12) {
     Image(systemName:"display.2").font(.system(size:20,weight:.medium)).foregroundStyle(accent).frame(width:40,height:40).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
     VStack(alignment:.leading,spacing:3) { Text("UU 屏幕助手").font(.system(size:20,weight:.semibold)); Text("远程连接 · 显示器管理").font(.caption).foregroundStyle(.secondary) }
     Spacer()
     Button {showSync = true} label: {Label("窗口同步",systemImage:"rectangle.connected.to.line.below")}.accessibilityLabel("窗口同步").help("按 UU 会话自动识别控制端与被控端")
      .sheet(isPresented:$showSync) {
       VStack(spacing:0) {
        SyncSettings(sync:sync)
        HStack {Spacer(); Button("完成"){showSync=false}.keyboardShortcut(.defaultAction)}.padding([.bottom,.horizontal],20)
       }
      }
     Label(shortState,systemImage:model.running ? "circle.fill" : "exclamationmark.triangle.fill").font(.caption.weight(.medium)).foregroundStyle(stateColor).padding(.horizontal,10).padding(.vertical,6).background(stateColor.opacity(0.10),in:Capsule())
    }
    VStack(alignment:.leading,spacing:12) {
     HStack(alignment:.top,spacing:12) {
      Image(systemName:stateIcon).font(.system(size:22)).foregroundStyle(model.running ? accent : .orange).frame(width:30)
      VStack(alignment:.leading,spacing:5) {
       Text(model.headline).font(.system(size:22,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
       Text(model.details.isEmpty ? "正在读取状态…" : model.details).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
       Text(model.direction.isEmpty ? "连接方向：待确认" : model.direction).font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength:0)
     }
     Divider()
     HStack(spacing:8) {
      if model.running && !model.paused {
       Button("暂停并恢复双屏"){model.action("restore")}.buttonStyle(.borderedProminent).disabled(model.busy)
      } else {
       Button("暂停并恢复双屏"){model.action("restore")}.buttonStyle(.bordered).disabled(model.busy)
      }
      if model.running && model.paused {
       Button("恢复自动切换"){model.action("resume")}.buttonStyle(.borderedProminent).disabled(model.busy || !model.paused || !model.running)
      } else {
       Button("恢复自动切换"){model.action("resume")}.buttonStyle(.bordered).disabled(model.busy || !model.paused || !model.running)
      }
      if !model.running { Button("启动服务"){model.action("start")}.buttonStyle(.borderedProminent).disabled(model.busy) }
     }.controlSize(.regular)
     if model.busy { ProgressView("正在处理…").controlSize(.small) }
     if !model.error.isEmpty { Text(model.error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
    }.panelCard()
    VStack(alignment:.leading,spacing:10) {
     SectionLabel(title:"显示器",subtitle:"连接与主屏状态")
     HStack(spacing:10) {
      ForEach(Array(displayItems.enumerated()),id:\.offset) { index, item in DisplayTile(text:item, index:index) }
     }
    }
    VStack(alignment:.leading,spacing:14) {
     HStack(alignment:.center,spacing:10) {
      Image(systemName:"capslock").font(.system(size:17,weight:.medium)).foregroundStyle(.secondary).frame(width:30)
      VStack(alignment:.leading,spacing:3) {Text("本机大写锁定").font(.subheadline.weight(.medium));Text(capsText).font(.caption).foregroundStyle(.secondary)}
      Spacer(minLength:0)
      Button("切换大小写"){model.changeCaps(true)}.buttonStyle(.bordered).disabled(model.capsBusy || model.caps == nil)
      Button("解除锁定"){model.changeCaps(false)}.buttonStyle(.bordered).disabled(model.capsBusy).accessibilityLabel("解除大写锁定").help("解除本机大写锁定")
     }
     if model.caps != nil && model.caps != model.capsFlag {Text("设备锁状态与系统输入状态不同步。切换将先尝试解除锁定。").font(.caption).foregroundStyle(.orange)}
     Text("这里控制本机大写锁定；远程输入也可能受控制端影响。").font(.caption).foregroundStyle(.secondary)
     if !model.capsError.isEmpty {Text(model.capsError).font(.caption).foregroundStyle(.red)}
    }.panelCard()
    VStack(alignment:.leading,spacing:12) {
     HStack(alignment:.center,spacing:12) {
      Image(systemName:"power").foregroundStyle(.secondary).frame(width:30)
      VStack(alignment:.leading,spacing:3) { Text("登录后自动启动").font(.subheadline.weight(.medium)); Text("下次登录时生效，后台助手和状态窗口共用。").font(.caption).foregroundStyle(.secondary) }
      Spacer(minLength:0)
      Toggle("登录后自动启动",isOn:Binding(get:{model.login},set:{model.setLogin($0)})).toggleStyle(.switch).tint(.accentColor).labelsHidden().disabled(model.busy)
     }
    }.panelCard()
    HStack(spacing:8) {Image(systemName:"gearshape").foregroundStyle(.secondary);Text(model.services.isEmpty ? "服务状态：读取中" : model.services).foregroundStyle(.secondary)}.font(.caption)
    DisclosureGroup("最近活动") {
     if activityLines.isEmpty {Text("暂无记录").foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.top,10)}
     else {VStack(alignment:.leading,spacing:8) {ForEach(activityLines) { row in
      HStack(alignment:.firstTextBaseline,spacing:12) {Text(String(row.text.prefix(19))).foregroundStyle(.secondary).monospacedDigit();Text(String(row.text.dropFirst(min(19,row.text.count))).trimmingCharacters(in:.whitespaces)).frame(maxWidth:.infinity,alignment:.leading)}
     }}.font(.caption).padding(.top,10)}
    }.font(.subheadline.weight(.medium)).textSelection(.enabled).panelCard()
   }.padding(20).frame(maxWidth:760,alignment:.leading).frame(maxWidth:.infinity)
  }.frame(minWidth:540,minHeight:540).background(Color(nsColor:.windowBackgroundColor))
 }
}
struct ActivityRow:Identifiable { let id:String;let text:String }
struct SectionLabel:View {
 let title:String;let subtitle:String?
 var body:some View {HStack(alignment:.firstTextBaseline){Text(title).font(.headline);Spacer();if let subtitle {Text(subtitle).font(.caption).foregroundStyle(.secondary)}}}
}
struct DisplayTile:View {
 let text:String;let index:Int
 private var parts:[String] {text.components(separatedBy:"：")}
 private var name:String { ["Studio Display","U2790B","UU 虚拟屏"][min(max(index,0),2)] }
 private var status:String {parts.count>1 ? parts.dropFirst().joined(separator:"：") : "读取中"}
 private var online:Bool {status.hasPrefix("在线")}
 var body:some View {VStack(alignment:.leading,spacing:9) {
  Image(systemName:index==2 ? "rectangle.on.rectangle" : index==1 ? "rectangle.portrait" : "display").font(.system(size:18)).foregroundStyle(online ? Color.accentColor : Color.secondary)
  Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
  Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
 }.frame(maxWidth:.infinity,minHeight:68,alignment:.leading).padding(12).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).stroke(Color(nsColor:.separatorColor).opacity(0.45)))}
}
extension View {
 func panelCard()->some View {self.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(Color(nsColor:.separatorColor).opacity(0.45)))}
}
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate,NSMenuDelegate {
 let sync=TailSync()
 private let updates = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
 lazy var model=Model()
 var statusItem:NSStatusItem!
 var window:NSWindow?
 func applicationWillTerminate(_ notification:Notification) { sync.finishReader() }
 func applicationDidFinishLaunching(_ notification:Notification) {
  signal(SIGPIPE,SIG_IGN)
  if !CommandLine.arguments.contains("--verify-sync") { updates.startUpdater() }
  installMainMenu()
  statusItem=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
  statusItem.button?.image=NSImage(systemSymbolName:"display.2",accessibilityDescription:"UU 屏幕助手")
  let menu=NSMenu();menu.autoenablesItems=false;menu.delegate=self;statusItem.menu=menu
  if !CommandLine.arguments.contains("--background") { showWindow() }
 }
 func installMainMenu() {
  let root=NSMenu()
  let appItem=NSMenuItem();root.addItem(appItem)
  let appMenu=NSMenu(title:"UU 屏幕助手")
  let check = appMenu.addItem(withTitle:"检查更新…",action:#selector(checkUpdates),keyEquivalent:"")
  check.target=self
  appMenu.addItem(.separator())
  appMenu.addItem(withTitle:"隐藏 UU 屏幕助手",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
  appMenu.addItem(.separator())
  appMenu.addItem(withTitle:"退出 UU 屏幕助手",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
  appItem.submenu=appMenu
  let editItem=NSMenuItem();root.addItem(editItem);let edit=NSMenu(title:"编辑")
  edit.addItem(withTitle:"撤销",action:Selector(("undo:")),keyEquivalent:"z")
  let redo=edit.addItem(withTitle:"重做",action:Selector(("redo:")),keyEquivalent:"Z");redo.keyEquivalentModifierMask=[.command,.shift]
  edit.addItem(.separator())
  edit.addItem(withTitle:"剪切",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
  edit.addItem(withTitle:"复制",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
  edit.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
  edit.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
  editItem.submenu=edit
  let windowItem=NSMenuItem();root.addItem(windowItem);let windowMenu=NSMenu(title:"窗口")
  windowMenu.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
  windowMenu.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
  windowItem.submenu=windowMenu;NSApp.windowsMenu=windowMenu;NSApp.mainMenu=root
 }
 func menuWillOpen(_ menu:NSMenu) {
  menu.removeAllItems()
  if sync.standalone {
   let status=NSMenuItem(title:sync.state, action:nil, keyEquivalent:"");status.isEnabled=false;menu.addItem(status)
   add(menu,"窗口同步设置",#selector(openWindow));menu.addItem(.separator())
   addUpdate(menu)
   add(menu,"退出助手",#selector(quit))
   return
  }
  let status=NSMenuItem(title:model.headline,action:nil,keyEquivalent:"");status.isEnabled=false;menu.addItem(status)
  add(menu,"打开屏幕助手",#selector(openWindow))
  menu.addItem(.separator())
  let restore=add(menu,"暂停并恢复双屏",#selector(restoreScreens));restore.isEnabled = !model.busy
  let resume=add(menu,"恢复自动切换",#selector(resumeSwitching));resume.isEnabled = !model.busy && model.paused && model.running
  menu.addItem(.separator())
  let caps=NSMenuItem(title:"本机大写锁定：\(model.caps == nil ? "状态未知" : model.caps != model.capsFlag ? "状态不同步" : model.caps == true ? "已开启" : "已关闭")",action:nil,keyEquivalent:"");caps.isEnabled=false;menu.addItem(caps)
  if !model.capsError.isEmpty {let error=NSMenuItem(title:model.capsError,action:nil,keyEquivalent:"");error.isEnabled=false;menu.addItem(error)}
  let toggle=add(menu,"切换大小写",#selector(toggleCaps));toggle.isEnabled = !model.capsBusy && model.caps != nil
  let unlock=add(menu,"解除大写锁定",#selector(unlockCaps));unlock.isEnabled = !model.capsBusy
  menu.addItem(.separator())
  addUpdate(menu)
  add(menu,"退出应用（后台继续运行）",#selector(quit))
 }
 @discardableResult func add(_ menu:NSMenu,_ title:String,_ action:Selector)->NSMenuItem {
  let item=NSMenuItem(title:title,action:action,keyEquivalent:"");item.target=self;menu.addItem(item);return item
 }
 private func addUpdate(_ menu:NSMenu) {
  let release = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
  let item = add(menu,"检查更新…  v" + release,#selector(checkUpdates))
  item.isEnabled = updates.updater.canCheckForUpdates
 }
 @objc func checkUpdates() {
  if updates.updater.canCheckForUpdates { updates.checkForUpdates(nil) }
 }
 @objc func openWindow(){showWindow()}
 func showWindow(){
  NSApp.setActivationPolicy(.regular)
  if window == nil {
   let w=NSWindow(contentRect:NSRect(x:0,y:0,width:620,height:700),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
   w.title="UU 屏幕助手";w.minSize=NSSize(width:540,height:540);w.isReleasedWhenClosed=false;w.delegate=self
   if sync.standalone {
    w.minSize=NSSize(width:500,height:360)
    w.contentView=NSHostingView(rootView:ScrollView { SyncSettings(sync:sync).frame(maxWidth:.infinity) })
    w.setContentSize(NSSize(width:520,height:590))
   } else {
    w.contentView=NSHostingView(rootView:MainView(sync:sync,model:model))
   }
   w.center();window=w
  }
  window?.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
 }
 func windowWillClose(_ notification:Notification) {
  guard let closing=notification.object as? NSWindow, closing === window else{return}
  DispatchQueue.main.async { [weak self] in
   guard let self, self.window?.isVisible != true else{return}
   NSApp.setActivationPolicy(.accessory)
  }
 }
 func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {showWindow();return false}
 @objc func restoreScreens(){model.action("restore")}
 @objc func resumeSwitching(){model.action("resume")}
 @objc func toggleCaps(){model.changeCaps(true)}
 @objc func unlockCaps(){model.changeCaps(false)}
 @objc func quit(){NSApp.terminate(nil)}
}
@main struct ScreenAssistant {
 static func main(){
  let app=NSApplication.shared
  app.setActivationPolicy(.accessory)
  let delegate=AppDelegate();app.delegate=delegate
  withExtendedLifetime(delegate){app.run()}
 }
}
