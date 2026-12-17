import AppKit
import Network
import CoreImage

let port = 48627
let defaults = UserDefaults.standard
let page = try! Data(contentsOf: Bundle.main.url(forResource:"index",withExtension:"html")!)
let strings: [String:String] = {
    guard let url = Bundle.main.url(forResource:"desktop",withExtension:"json"),
          let data = try? Data(contentsOf:url),
          let all = try? JSONDecoder().decode([String:[String:String]].self,from:data) else {return [:]}
    for raw in Locale.preferredLanguages {
        let lower = raw.lowercased()
        if lower.hasPrefix("zh") {
            let k = (lower.contains("tw") || lower.contains("hk") || lower.contains("mo") || lower.contains("hant")) ? "zh-TW" : "zh"
            if let hit = all[k] {return hit}
        }
        let base = String(lower.split(separator:"-").first ?? "")
        if let hit = all[base] {return hit}
    }
    return all["en"] ?? [:]
}()
func t(_ k:String,_ fallback:String)->String {strings[k] ?? fallback}
func address() -> String {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head)==0 else {return ""}
    defer {freeifaddrs(head)}
    var fallback=""
    var item=head
    while let node=item {
        defer {item=node.pointee.ifa_next}
        let name=String(cString:node.pointee.ifa_name)
        let flags=Int32(node.pointee.ifa_flags)
        guard name.hasPrefix("en"),
              (flags & IFF_UP) != 0,
              (flags & IFF_RUNNING) != 0,
              let addr=node.pointee.ifa_addr, addr.pointee.sa_family==AF_INET else {continue}
        var host=[CChar](repeating:0,count:64)
        getnameinfo(addr,socklen_t(addr.pointee.sa_len),&host,64,nil,0,NI_NUMERICHOST)
        let ip=String(cString:host)
        let parts=ip.split(separator:".")
        let isPrivate=ip.hasPrefix("10.") || ip.hasPrefix("192.168.") || (ip.hasPrefix("172.") && parts.count>=2 && (16...31).contains(Int(parts[1]) ?? 0))
        guard isPrivate else {continue}
        if name=="en0" {return ip}
        if fallback.isEmpty {fallback=ip}
    }
    return fallback
}
let logURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/VoiceBridge.log")
func vlog(_ line:String){
    let f=DateFormatter();f.dateFormat="HH:mm:ss.SSS"
    let data=Data((f.string(from:Date())+" "+line+"\n").utf8)
    if let h=try? FileHandle(forWritingTo:logURL){h.seekToEndOfFile();h.write(data);try? h.close()}
    else{try? data.write(to:logURL)}
}
func json(_ obj:[String:Any])->Data {try! JSONSerialization.data(withJSONObject:obj)}
/// API response with a machine-readable `code`/`arg`/`key` so the phone page can
/// show the message in its own language; `message` is a Chinese fallback.
func resp(_ code:String,_ zh:String,_ arg:String="",_ extra:[String:Any]=[:])->Data {
    var m:[String:Any]=["code":code,"message":zh,"arg":arg,"key":"⌘V"]
    for (k,v) in extra {m[k]=v}
    return json(m)
}
func press(_ code:CGKeyCode, _ flags:CGEventFlags) {
    let src=CGEventSource(stateID:.privateState)
    for down in [true,false] {
        if let event=CGEvent(keyboardEventSource:src,virtualKey:code,keyDown:down) {
            event.flags=flags
            event.post(tap:.cghidEventTap)
        }
        if down {usleep(12000)}
    }
}
class Receiver:NSObject,NSApplicationDelegate {
    var tray:NSStatusItem!
    var window:NSWindow!
    var listener:NWListener?
    var ip=""
    var key=defaults.string(forKey:"pair") ?? UUID().uuidString
    var token="", recipient:pid_t=0, deadline=Date.distantPast
    var recent=[String:Data]()
    var lastWrite=Date.distantPast
    var lastTrusted=AXIsProcessTrusted()
    let blocked:Set<String>=["com.apple.finder","io.github.diegoyleowu.VoiceBridge","com.apple.systempreferences","com.apple.loginwindow","com.apple.SecurityAgent","com.apple.ScreenSaver.Engine"]
    var url:String {"http://"+ip+":48627/"}
    func applicationDidFinishLaunching(_ notice:Notification){
        defaults.set(key,forKey:"pair")
        tray=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        tray.button?.image=NSImage(systemSymbolName:"mic.fill",accessibilityDescription:"VoiceBridge")
        tray.button?.toolTip="VoiceBridge"
        let menu=NSMenu()
        for (name,action) in [
            (t("menu_pair","Pair phone"),#selector(show)),
            (t("menu_ax","Enable Accessibility"),#selector(permission)),
            (t("menu_reset","Reset pairing"),#selector(reset)),
            (t("menu_quit","Quit VoiceBridge"),#selector(quit))
        ] {
            menu.addItem(withTitle:name,action:action,keyEquivalent:"").target=self
        }
        tray.menu=menu
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:420,height:486),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="VoiceBridge";window.isReleasedWhenClosed=false;window.center()
        connect()
        Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in
            guard let self else{return}
            let trusted=AXIsProcessTrusted()
            if address() != self.ip || self.listener==nil {self.connect()}
            else if trusted != self.lastTrusted {
                self.lastTrusted=trusted
                if self.window.isVisible {self.show()}
            }
        }
        if !CommandLine.arguments.contains("--quiet"){show()}
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {show();return true}
    @objc func quit(){NSApp.terminate(nil)}
    @objc func reset(){
        key=UUID().uuidString;defaults.set(key,forKey:"pair");token="";recent.removeAll();show()
    }
    @objc func permission(){
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        let opts=["AXTrustedCheckOptionPrompt":true] as CFDictionary
        _=AXIsProcessTrustedWithOptions(opts)
    }
    @objc func show(){
        let view=NSView(frame:NSRect(x:0,y:0,width:420,height:486))
        window.contentView=view
        func label(_ text:String,_ y:Int,_ size:CGFloat,_ h:Int=34){
            let f=NSTextField(wrappingLabelWithString:text);f.alignment = .center
            f.font = .systemFont(ofSize:size,weight:size>17 ? .semibold:.regular)
            f.maximumNumberOfLines=2
            f.frame=NSRect(x:16,y:y,width:388,height:h);view.addSubview(f)
        }
        label(t("win_title","Scan with your phone"),434,20,30)
        label(t("win_sub","Put your phone and computer on the same Wi-Fi, then scan"),394,13,36)
        if !ip.isEmpty,listener?.state == .ready {
            let f=CIFilter(name:"CIQRCodeGenerator")!
            f.setValue(Data((url+"#"+key).utf8),forKey:"inputMessage")
            f.setValue("M",forKey:"inputCorrectionLevel")
            let ci=f.outputImage!.transformed(by:CGAffineTransform(scaleX:6,y:6))
            let qr=NSImageView(frame:NSRect(x:80,y:134,width:260,height:260))
            qr.wantsLayer=true;qr.layer?.backgroundColor=NSColor.white.cgColor
            qr.image=NSImage(cgImage:CIContext().createCGImage(ci,from:ci.extent)!,size:ci.extent.size)
            qr.imageScaling = .scaleNone;view.addSubview(qr)
            label(t("ready","Ready · {ip}").replacingOccurrences(of:"{ip}",with:ip),104,13,24)
        }else{label(ip.isEmpty ? t("no_lan","Connect to Wi-Fi first"):t("starting","Starting, please wait…"),240,15,36)}
        label(t("win_tip","Click the target input box on the computer first, then use the mic on your phone keyboard"),68,13,36)
        let trusted=AXIsProcessTrusted(); lastTrusted=trusted
        let b=NSButton(title:trusted ? t("btn_ax_on","Auto-paste enabled"):t("btn_ax_off","Enable auto-paste · Accessibility"),target:self,action:#selector(permission))
        b.frame=NSRect(x:55,y:24,width:310,height:36);view.addSubview(b)
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func connect(){
        listener?.cancel();listener=nil;ip=address()
        vlog("connect ip=\(ip)")
        guard !ip.isEmpty else{return}
        let config=NWParameters.tcp
        // Reply closes each connection from our side, so restarts find the port
        // held by TIME_WAIT sockets for ~30s unless address reuse is allowed.
        config.allowLocalEndpointReuse=true
        config.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(ip),port:NWEndpoint.Port(rawValue:UInt16(port))!)
        guard let service=try? NWListener(using:config) else{return}
        listener=service
        service.stateUpdateHandler={ [weak self,weak service] state in
            vlog("listener \(state)")
            guard let self, self.listener === service else{return}
            if case .failed=state{self.listener=nil}
            if self.window.isVisible {self.show()}
        }
        service.newConnectionHandler={c in
            c.start(queue:.main)
            DispatchQueue.main.asyncAfter(deadline:.now()+15){c.cancel()}
            self.read(c,Data(),Date())
        }
        service.start(queue:.main)
    }
    func reply(_ c:NWConnection,_ data:Data,_ code:Int=200,_ type:String="application/json"){
        let header="HTTP/1.1 \(code) \(code==200 ? "OK":"Denied")\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        c.send(content:Data(header.utf8)+data,completion:.contentProcessed{_ in c.cancel()})
    }
    func read(_ c:NWConnection,_ prior:Data,_ t0:Date){
        c.receive(minimumIncompleteLength:1,maximumLength:65536){ chunk,_,done,error in
            guard let chunk,error==nil,prior.count+chunk.count<=65536 else{c.cancel();return}
            let data=prior+chunk
            guard let marker=data.range(of:Data("\r\n\r\n".utf8)) else{self.read(c,data,t0);return}
            let lines=String(decoding:data[..<marker.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
            var h=[String:String]()
            for line in lines.dropFirst(){
                let pair=line.split(separator:":",maxSplits:1)
                if pair.count==2{h[pair[0].lowercased()]=pair[1].trimmingCharacters(in:.whitespaces)}
            }
            guard h["host"]==self.ip+":48627" else{self.reply(c,Data(),403);return}
            let reqParts=lines[0].split(separator:" ",maxSplits:2)
            let method=reqParts.first.map(String.init) ?? ""
            let rawPath=reqParts.count>=2 ? String(reqParts[1].split(separator:"?",maxSplits:1).first ?? "") : ""
            if method=="GET" && (rawPath=="/mic.png" || rawPath=="/favicon.ico") {
                if let file = Bundle.main.url(forResource:"mic",withExtension:"png"),
                   let png = try? Data(contentsOf:file) {
                    self.reply(c,png,200,"image/png")
                } else {self.reply(c,Data(),404)}
                return
            }
            if method=="GET" && (rawPath=="/" || rawPath=="/index.html"){self.reply(c,page,200,"text/html");return}
            guard method=="POST",rawPath=="/api",h["x-pair"]==self.key,
                  (h["origin"]==nil || h["origin"]==String(self.url.dropLast())),
                  let size=Int(h["content-length"] ?? ""),size>0,size<62000 else{self.reply(c,Data(),403);return}
            let body=data[marker.upperBound...]
            if body.count<size{self.read(c,data,t0);return}
            guard let args=try? JSONDecoder().decode([String:String].self,from:Data(body.prefix(size))) else{self.reply(c,Data(),400);return}
            let t1=Date()
            let out=self.action(args)
            if args["action"] != "status" {
                vlog("\(args["action"] ?? "") auto=\(args["auto"] ?? "-") idle_ms=\(args["idle_ms"] ?? "-") try=\(args["try"] ?? "-") prev_rtt=\(args["prev_rtt"] ?? "-") chars=\(args["text"]?.count ?? 0) recv_ms=\(Int(t1.timeIntervalSince(t0)*1000)) act_ms=\(Int(Date().timeIntervalSince(t1)*1000)) -> \(String(decoding:out,as:UTF8.self).prefix(120))")
            }
            self.reply(c,out)
        }
    }
    func action(_ a:[String:String])->Data{
        let front=NSWorkspace.shared.frontmostApplication
        let target=front?.localizedName ?? ""
        let trusted=AXIsProcessTrusted()
        let bid=front?.bundleIdentifier ?? ""
        let ready=trusted && front != nil && !blocked.contains(bid) && target != "VoiceBridge" && target != "访达" && target != "Finder"
        let pid=front?.processIdentifier ?? 0
        let hint:Data = !trusted ? resp("no_ax","未开辅助功能 · 输入后在 Mac 按 ⌘V","",["ready":ready,"target":target]) : (ready ? resp("will_paste","将粘贴到 "+target+" 当前输入框",target,["ready":ready,"target":target]) : resp("no_autopaste","当前窗口不支持自动粘贴 · 请按 ⌘V","",["ready":ready,"target":target]))
        if a["action"]=="status"{return hint}
        guard let id=a["id"],id.count<100 else{return resp("invalid","请求无效")}
        if let saved=recent[id]{return saved}
        guard a["target"]==target else{return resp("window_changed","Mac 当前窗口是「\(target)」，已同步，请再点一次",target)}
        let minGap = a["action"]=="send" ? 0.15 : 0.45
        guard Date().timeIntervalSince(lastWrite)>minGap else{return resp("too_fast","操作太快，请稍等再试")}
        var result:Data
        switch a["action"]{
        case "paste":
            guard let text=a["text"],!text.isEmpty,text.utf8.count<=48000 else{return resp("split_text","请分段输入")}
            let paste=NSPasteboard.general
            paste.clearContents()
            guard paste.setString(text,forType:.string) else{return resp("clipboard_busy","剪贴板忙，请重试")}
            token=""
            if ready && pid>0 {
                recipient=pid;token=UUID().uuidString;deadline=Date().addingTimeInterval(90)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.04){
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else{return}
                    press(9,.maskCommand)
                }
            }
            result=ready ? resp("pasted","已粘贴到 "+target+"，请核对文字",target,["ok":true,"receipt":token]) : resp("copied","已复制到 Mac，请按 ⌘V 粘贴",target,["ok":true,"receipt":token])
        case "send":
            guard ready,pid>0,pid==recipient,Date()<deadline,!token.isEmpty,a["receipt"]==token else{return resp("expired","窗口已切换或操作超时，请在 Mac 确认发送")}
            token="";press(36,[]);result=resp("enter_pressed","已按回车","",["ok":true])
        default:return resp("bad_action","无效操作")
        }
        lastWrite=Date()
        if recent.count>80{recent.removeAll()}
        recent[id]=result
        return result
    }
}
let app=NSApplication.shared
let receiver=Receiver()
app.delegate=receiver
app.run()
