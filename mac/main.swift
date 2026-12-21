import AppKit
import Network
import CoreImage
import ServiceManagement

// ---- Launch options -----------------------------------------------------------
// --quiet                 do not open the pairing window at launch
// --port N                HTTP port (WebSocket uses N+1); default 48627
// --dryrun                never touch the clipboard or post key events; log the exact
//                         sequences instead and simulate the frontmost app (for tests)
// --data-dir PATH        where the local CA and server certificate live
// --log PATH              log file (default ~/Library/Logs/VoiceBridge.log)
// --render-window PATH    write the pairing window as a PNG and exit (add --dark for dark,
//                         --compact for the compact bar, --phones N for N connected phones)
// --list-targets          print what the window switcher would list (counts only) and exit
// --fake-arp ip=mac,...   with --dryrun: stand-in for the ARP table (which phone has which address)
// --set-login on|off|status   change or print the launch-at-login setting and exit
// --after-restart         set by the restart helper: wait a few seconds for the old copy to exit
// --show-window           with --dryrun: open the window as the real app does (for tests)
// --dock                  with --dryrun: show the Dock icon as the real app does (for tests)
// --public-host HOST      with --dryrun: public access on for HOST (listeners only, never cloudflared)
// --public STATE          with --render-window: draw public access as on, connecting, off or unset
let launchArgs = CommandLine.arguments
func argValue(_ name:String)->String? {
    guard let i=launchArgs.firstIndex(of:name), i+1<launchArgs.count else{return nil}
    return launchArgs[i+1]
}
let dryRun = launchArgs.contains("--dryrun")
let port = Int(argValue("--port") ?? "") ?? 48627
let wsPort = port+1
/// https and wss sit two ports above their plain counterparts.
let tlsPort = port+2
let wssPort = port+3
/// Public access: plain http and ws on loopback only, for cloudflared to forward to (Tunnel.swift).
let publicPort = port+4
let publicWSPort = port+5
/// A tunnel connection that has not sent the key yet: how long it may stay and how many may wait.
let publicHelloSeconds:Double = dryRun ? 3:10
let publicPendingMax = 8
let defaults = UserDefaults.standard
let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
let pageSource = try! Data(contentsOf: Bundle.main.url(forResource:"index",withExtension:"html")!)
/// Short content hash of the phone page; an open page reloads itself when the
/// app is updated and this no longer matches the tag it was served with.
let pageTag: String = {
    var h:UInt32=2166136261
    for b in pageSource {h=(h^UInt32(b)) &* 16777619}
    return String(format:"%08x",h)
}()
let page = Data(String(decoding:pageSource,as:UTF8.self).replacingOccurrences(of:"__PAGE_TAG__",with:pageTag).replacingOccurrences(of:"__APP_VERSION__",with:appVersion).utf8)
func resource(_ name:String,_ ext:String)->Data {(Bundle.main.url(forResource:name,withExtension:ext).flatMap{try? Data(contentsOf:$0)}) ?? Data()}
func tagged(_ d:Data)->Data {Data(String(decoding:d,as:UTF8.self).replacingOccurrences(of:"__PAGE_TAG__",with:pageTag).replacingOccurrences(of:"__APP_VERSION__",with:appVersion).utf8)}
let landingPage = tagged(resource("landing","html"))
let serviceWorker = tagged(resource("sw","js"))
let webManifest = resource("manifest","webmanifest")
let dataDir: URL = {
    if let p=argValue("--data-dir") {return URL(fileURLWithPath:p)}
    let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    return base.appendingPathComponent(dryRun ? "VoiceBridge-dryrun":"VoiceBridge")
}()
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

// ---- Logging ------------------------------------------------------------------
let logURL: URL = {
    if let p=argValue("--log") {return URL(fileURLWithPath:p)}
    let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
    return dir.appendingPathComponent(dryRun ? "VoiceBridge-dryrun.log":"VoiceBridge.log")
}()
let logLock=NSLock()
let logStamp: DateFormatter = {let f=DateFormatter();f.dateFormat="MM-dd HH:mm:ss.SSS";return f}()
func vlog(_ line:String){
    logLock.lock();defer{logLock.unlock()}
    let data=Data((logStamp.string(from:Date())+" "+line+"\n").utf8)
    if let h=try? FileHandle(forWritingTo:logURL){h.seekToEndOfFile();h.write(data);try? h.close()}
    else{try? data.write(to:logURL)}
}
func rotateLogIfLarge(){
    guard let size=(try? FileManager.default.attributesOfItem(atPath:logURL.path))?[.size] as? Int, size>8_000_000 else{return}
    let old=logURL.appendingPathExtension("1")
    try? FileManager.default.removeItem(at:old)
    try? FileManager.default.moveItem(at:logURL,to:old)
}
func json(_ obj:[String:Any])->Data {(try? JSONSerialization.data(withJSONObject:obj)) ?? Data("{}".utf8)}
func nowMs()->Double {(Date().timeIntervalSince1970*1000).rounded()}
/// One-line, length-capped rendering of text for the log.
func quoted(_ s:String,_ limit:Int=80)->String {
    let flat=s.replacingOccurrences(of:"\n",with:"\\n")
    return "\""+(flat.count>limit ? String(flat.prefix(limit))+"...(\(s.count) chars)":flat)+"\""
}

// ---- Key injection ------------------------------------------------------------
let keyLeft:CGKeyCode=123, keyRight:CGKeyCode=124, keyBackspace:CGKeyCode=51, keyReturn:CGKeyCode=36, keyV:CGKeyCode=9
let arrowFlags:CGEventFlags=[.maskNumericPad,.maskSecondaryFn]
/// Gap after each key press while replaying an edit; `defaults write ... keyGapUs 6000` slows it down for apps that drop keys.
let keyGapUs:UInt32 = {let v=defaults.integer(forKey:"keyGapUs");return v>0 ? UInt32(v):2500}()
func press(_ code:CGKeyCode,_ flags:CGEventFlags,hold:UInt32=12000,gap:UInt32=0) {
    let src=CGEventSource(stateID:.privateState)
    for down in [true,false] {
        if let event=CGEvent(keyboardEventSource:src,virtualKey:code,keyDown:down) {
            event.flags=flags
            event.post(tap:.cghidEventTap)
        }
        if down {usleep(hold)}
    }
    if gap>0 {usleep(gap)}
}
enum Step {
    case keys(CGKeyCode,Int,String)
    case paste(String)
    var text:String {
        switch self {
        case let .keys(_,n,name):return "\(name) x\(n)"
        case let .paste(s):return "paste \(quoted(s))"
        }
    }
}
func steps(for plan:EditPlan)->[Step] {
    var out=[Step]()
    if plan.isNoop {return out}
    if plan.suffix>0 {out.append(.keys(keyLeft,plan.suffix,"left"))}
    if plan.delete>0 {out.append(.keys(keyBackspace,plan.delete,"backspace"))}
    if !plan.insert.isEmpty {out.append(.paste(plan.insert))}
    if plan.suffix>0 {out.append(.keys(keyRight,plan.suffix,"right"))}
    return out
}

/// Puts text on the clipboard for a paste and gives the user's previous clipboard
/// back shortly after. Main thread only.
final class ClipboardKeeper {
    private var saved:[[(NSPasteboard.PasteboardType,Data)]]?
    private var ourCount = -1
    private var generation = 0
    /// Changeable from the phone settings; stored as a user default on the Mac.
    var restoreEnabled:Bool {!defaults.bool(forKey:"noClipboardRestore")}
    /// `transient`: this text is only on the clipboard for an automatic paste.
    func put(_ text:String,transient:Bool)->Bool {
        let pb=NSPasteboard.general
        if pb.changeCount != ourCount {saved = transient ? snapshot(pb):nil}
        if !transient {saved=nil}
        pb.clearContents()
        guard pb.setString(text,forType:.string) else{return false}
        // Convention (nspasteboard.org) so clipboard managers skip short-lived content.
        if transient {pb.setData(Data(),forType:NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))}
        ourCount = transient ? pb.changeCount : -1
        generation += 1
        return true
    }
    private func snapshot(_ pb:NSPasteboard)->[[(NSPasteboard.PasteboardType,Data)]]? {
        var total=0
        var items=[[(NSPasteboard.PasteboardType,Data)]]()
        for item in pb.pasteboardItems ?? [] {
            var entry=[(NSPasteboard.PasteboardType,Data)]()
            for type in item.types {
                guard let d=item.data(forType:type) else{continue}
                total += d.count
                if total>20_000_000 {return nil}
                entry.append((type,d))
            }
            items.append(entry)
        }
        return items
    }
    /// Restores the saved clipboard unless a newer paste or the user changed it meanwhile.
    func scheduleRestore(after delay:Double=1.2){
        guard restoreEnabled else{return}
        let g=generation
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){
            let pb=NSPasteboard.general
            guard g==self.generation,let saved=self.saved,pb.changeCount==self.ourCount else{return}
            pb.clearContents()
            let items:[NSPasteboardItem]=saved.map{entry in
                let item=NSPasteboardItem()
                for (type,data) in entry {item.setData(data,forType:type)}
                return item
            }
            if !items.isEmpty {pb.writeObjects(items)}
            self.saved=nil;self.ourCount = -1
        }
    }
}

// ---- Model --------------------------------------------------------------------
struct Front {var pid:pid_t;var name:String;var bid:String;var win:Int=0}
/// Everything pasted into one target since it got focus. The Mac caret is assumed
/// to sit right after `text`, which is what makes remote edits possible.
struct Session {
    var sid:String
    var pid:pid_t
    var app:String
    var text:String
    var v:Int
    var t:Double
    var last:Date
    var axWindow:AXUIElement?
    var fakeWindow:Int
}
final class Client {
    let conn:NWConnection
    let n:Int
    let opened=Date()
    var authed=false
    var lastSeen=Date()
    var messages=0
    var gone=false
    var secure=false
    /// Came in through the tunnel (the loopback public listener).
    var pub=false
    init(_ c:NWConnection,_ n:Int){conn=c;self.n=n}
}
typealias Reply=([String:Any])->Void

// ---- Launch at login ------------------------------------------------------------
// macOS 13+ registers the app itself as a login item (it then shows in System Settings >
// General > Login Items, where the user can also switch it off). macOS 12 has no such
// call, so a LaunchAgent opens the bundle at login. Off unless the user turns it on.
enum LoginState {case on,off,needsApproval}
struct LoginItem {
    static let agentLabel="io.github.diegoyleowu.VoiceBridge.login"
    static var agentURL:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")}
    static let fakeKey="loginItem-dryrun"
    static var state:LoginState {
        if dryRun {return defaults.bool(forKey:fakeKey) ? .on:.off}
        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled:return .on
            case .requiresApproval:return .needsApproval
            default:break
            }
        }
        return FileManager.default.fileExists(atPath:agentURL.path) ? .on:.off
    }
    /// Returns nil on success, otherwise what went wrong.
    @discardableResult static func set(_ on:Bool)->String? {
        if dryRun {defaults.set(on,forKey:fakeKey);vlog("login item (dry-run): \(on ? "on":"off")");return nil}
        var problem:String?
        if #available(macOS 13.0, *) {
            do{
                if on {try SMAppService.mainApp.register()} else if SMAppService.mainApp.status != .notRegistered {try SMAppService.mainApp.unregister()}
                try? FileManager.default.removeItem(at:agentURL)
                vlog("login item: \(on ? "registered":"unregistered"), status=\(state)")
                return nil
            }catch{
                problem=error.localizedDescription
                vlog("login item: system call failed (\(problem ?? "")), \(on ? "using a LaunchAgent instead":"removing any LaunchAgent")")
            }
        }
        if on {
            let text=launchAgentPlist(label:agentLabel,bundlePath:Bundle.main.bundleURL.path)
            do{
                try FileManager.default.createDirectory(at:agentURL.deletingLastPathComponent(),withIntermediateDirectories:true)
                try text.write(to:agentURL,atomically:true,encoding:.utf8)
            }catch{vlog("login item: could not write the LaunchAgent");return error.localizedDescription}
        } else {try? FileManager.default.removeItem(at:agentURL)}
        vlog("login item: LaunchAgent \(on ? "written":"removed"), status=\(state)")
        return nil
    }
    /// True when this launch was started by the login item rather than by the user.
    static var launchedAtLogin:Bool {
        if let e=NSAppleEventManager.shared().currentAppleEvent,e.eventID==kAEOpenApplication,
           e.paramDescriptor(forKeyword:keyAEPropData)?.enumCodeValue==keyAELaunchedAsLogInItem {return true}
        return false
    }
}
let knownName = dryRun ? "knownPhones-dryrun":"knownPhones"

// ---- Pairing by code ------------------------------------------------------------
// The dry-run instance keeps its own key and code so tests never touch the real pairing.
let pairKeyName = dryRun ? "pair-dryrun":"pair"
let pairCodeName = dryRun ? "pairCode-dryrun":"pairCode"
// Window preferences, also kept apart for the dry-run instance.
let compactKey = dryRun ? "winCompact-dryrun":"winCompact"
let topLeftKey = dryRun ? "winTopLeft-dryrun":"winTopLeft"
let autoCollapseKey = dryRun ? "autoCollapse-dryrun":"autoCollapse"
let dockKey = dryRun ? "showInDock-dryrun":"showInDock"
// Public access: the host name tunnel-setup.sh wrote, and whether the user switched it on.
let publicHostKey = dryRun ? "publicHost-dryrun":"publicHost"
let publicOnKey = dryRun ? "publicOn-dryrun":"publicOn"
let publicHostFlag = dryRun ? argValue("--public-host").flatMap(normalizePublicHost):nil
/// Where the user is sent from the window when public access is not set up yet.
let publicHelpURL = URL(string:"https://github.com/hllqkb/VoiceBridge-CC#%E5%A4%96%E7%BD%91%E8%AE%BF%E9%97%AE")!
let fullSize = NSSize(width:420,height:880)
let compactSize = NSSize(width:320,height:48)
let rendering = argValue("--render-window") != nil
let phrasesName = dryRun ? "phrases-dryrun":"phrases"
let defaultPhrases = ["继续","可以归档吗","好的，开干"]
let iTermBundleID = "com.googlecode.iterm2"
let pairMaxFails = 5
let pairLockSeconds:Double = dryRun ? (Double(argValue("--lockout-seconds") ?? "") ?? 60):60
func newPairCode()->String {String(format:"%06d",Int.random(in:0..<1_000_000))}
func spaced(_ code:String)->String {code.count==6 ? code.prefix(3)+" "+code.suffix(3):code}
/// Compares without stopping at the first difference, so timing says nothing about the code.
func constantTimeEqual(_ given:String,_ secret:String)->Bool {
    let x=Array(given.utf8),y=Array(secret.utf8)
    var diff:UInt8 = x.count==y.count ? 0:1
    for i in 0..<y.count {diff |= y[i] ^ (i<x.count ? x[i]:0)}
    return diff==0
}

class Receiver:NSObject,NSApplicationDelegate,NSMenuDelegate,NSWindowDelegate {
    var tray:NSStatusItem?
    var window:NSWindow!
    var listener:NWListener?
    var wsListener:NWListener?
    var tlsListener:NWListener?
    var wssListener:NWListener?
    // Public access (see Tunnel.swift): loopback listeners and the cloudflared child.
    var publicListener:NWListener?
    var publicWSListener:NWListener?
    lazy var tunnel:TunnelRunner={
        let r=TunnelRunner(configURL:tunnelConfigURL(dataDir:dataDir),pidURL:dataDir.appendingPathComponent("cloudflared.pid"))
        r.log={vlog($0)}
        r.changed={ [weak self] _ in self?.refreshWindow()}
        return r
    }()
    /// Wrong keys over the internet are logged, but at most one line every 10 s.
    var publicNoise=LogThrottle(every:10)
    var publicItems=[NSMenuItem]()
    var termSource:DispatchSourceSignal?
    /// Server identity for https; nil when it could not be set up (https is then simply off).
    var tlsIdentity:sec_identity_t?
    var caData:Data?
    /// Quick phrases, kept on the Mac so every paired phone sees the same list.
    var phrases=defaults.stringArray(forKey:phrasesName) ?? defaultPhrases
    var ip=""
    var key=defaults.string(forKey:pairKeyName) ?? UUID().uuidString
    /// Short code a phone can type instead of scanning; it is exchanged for `key`.
    var code=defaults.string(forKey:pairCodeName) ?? newPairCode()
    var pairFails=[Date]()
    var pairLockedUntil=Date.distantPast
    // Remembered phones, by the hardware address their IP resolves to. See Devices.swift.
    var known:[KnownDevice]=(defaults.array(forKey:knownName) as? [[String:Any]] ?? []).compactMap{KnownDevice($0)}
    var knownLimiter=MissLimiter(limit:10,window:60,lock:pairLockSeconds)
    var fakeArp=parseFakeARP(argValue("--fake-arp") ?? "")
    let arpQ=DispatchQueue(label:"voicebridge.arp")
    var loginMenuItem:NSMenuItem?
    var devicesMenuItem:NSMenuItem?
    /// The code is only accepted for a while after the pairing window or the menu was opened.
    var armedUntil=Date.distantPast
    var fakeArmed=true
    // Dry-run stand-ins for the window switcher: what is "open" on the Mac, and iTerm2's answer.
    var fakeTargets:[[String:Any]]=[
        ["pid":4242,"name":"DryRunApp","bid":"test.dryrun.app","windows":[["title":"main.swift - VoiceBridge"],["title":"README.md","min":true]]],
        ["pid":5001,"name":"Slack","bid":"com.tinyspeck.slackmacgap","windows":[["title":"general"]]],
        ["pid":6001,"name":"iTerm2","bid":iTermBundleID,"windows":[["title":"claude"],["title":"logs"]]]]
    var fakeITerm="ok"
    var fakeITermRaw="current\tS-2\n101\t1\tS-1\tclaude: search rank\n101\t2\tS-2\tclaude: voicebridge\n101\t2\tS-3\ttail -f log\n102\t1\tS-4\tzsh\n"
    let targetQ=DispatchQueue(label:"voicebridge.targets")
    var linkItem:NSMenuItem?
    var codeItem:NSMenuItem?
    var autoCollapseItem:NSMenuItem?
    var dockItems=[NSMenuItem]()
    var loginItems=[NSMenuItem]()
    var trayMenu:NSMenu?
    /// Until then, becoming the active app does not open the window (see shouldPresentOnActivate).
    var quietUntil=Date.distantPast
    var lastTrusted=false
    // Window mode: the full pairing window, or a one-line bar with the connection state.
    var compact = rendering ? launchArgs.contains("--compact"):defaults.bool(forKey:compactKey)
    /// Set when the full window is opened with no phone connected; the first phone then collapses it.
    var collapseArmed=false
    var collapseWork:DispatchWorkItem?
    var autoCollapse:Bool {defaults.object(forKey:autoCollapseKey)==nil ? true:defaults.bool(forKey:autoCollapseKey)}
    /// Phones on the live channel. Rendered previews can pretend with --phones N.
    var phones:Int {rendering ? (Int(argValue("--phones") ?? "") ?? 0):clients.values.filter{$0.authed}.count}
    let blocked:Set<String>=["com.apple.finder",ownBundleID,"com.apple.systempreferences","com.apple.loginwindow","com.apple.SecurityAgent","com.apple.ScreenSaver.Engine"]
    var url:String {"http://"+ip+":\(port)/"}
    // Session state (main thread).
    let boot=String(UUID().uuidString.prefix(8)).lowercased()
    var rev=1
    var counter=0
    var cur:Session?
    var ended=[[String:Any]]()
    var recent=[String:[String:Any]]()
    var recentOrder=[String]()
    var inflight=[String:[Reply]]()
    var clients=[ObjectIdentifier:Client]()
    var clientSeq=0
    var lastHTTP=[String:Date]()
    let clipboard=ClipboardKeeper()
    let injectQ=DispatchQueue(label:"voicebridge.inject")
    // Dry-run stand-ins for the frontmost app, the Accessibility grant and the Mac text field.
    var fakeFront=Front(pid:4242,name:"DryRunApp",bid:"test.dryrun.app",win:1)
    var fakeTrusted = !launchArgs.contains("--untrusted")
    var dryField=""

    // ---- Environment ----
    func front()->Front? {
        if dryRun {return fakeFront}
        guard let a=NSWorkspace.shared.frontmostApplication else{return nil}
        return Front(pid:a.processIdentifier,name:a.localizedName ?? "",bid:a.bundleIdentifier ?? "")
    }
    func trusted()->Bool {dryRun ? fakeTrusted : AXIsProcessTrusted()}
    /// VoiceBridge's own window is in front (it has a Dock icon): nothing is typed or pressed there.
    func isSelf(_ f:Front?)->Bool {
        guard let f else{return false}
        return isOwnApp(bid:f.bid,pid:f.pid,ownPid:dryRun ? -1:ProcessInfo.processInfo.processIdentifier)
    }
    func isReady(_ f:Front?,_ trusted:Bool)->Bool {
        guard let f,trusted,!isSelf(f) else{return false}
        return !blocked.contains(f.bid) && f.name != "VoiceBridge" && f.name != "访达" && f.name != "Finder"
    }
    func focusedWindow(_ pid:pid_t)->AXUIElement? {
        if dryRun {return nil}
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.25)
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(app,kAXFocusedWindowAttribute as CFString,&value) == .success,
              let value,CFGetTypeID(value)==AXUIElementGetTypeID() else{return nil}
        return (value as! AXUIElement)
    }
    /// Why the current session can no longer be edited, or nil if it still can.
    func staleReason(_ s:Session,_ f:Front?)->String? {
        guard let f,f.pid==s.pid else{return "switched"}
        if Date().timeIntervalSince(s.last)>600 {return "idle"}
        if dryRun {return f.win==s.fakeWindow ? nil:"window"}
        // Only when both lookups succeed: some apps do not expose a focused window.
        if let was=s.axWindow,let now=focusedWindow(s.pid),!CFEqual(was,now) {return "window"}
        return nil
    }
    func closeSession(_ reason:String){
        guard let s=cur else{return}
        cur=nil;rev+=1
        if !s.text.isEmpty {
            ended.append(["sid":s.sid,"app":s.app,"text":s.text,"reason":reason,"t":s.t,"end":nowMs()])
            if ended.count>30 {ended.removeFirst(ended.count-30)}
        }
        vlog("session \(s.sid) closed reason=\(reason) app=\(s.app) chars=\(s.text.count) v=\(s.v)")
    }
    func state()->[String:Any] {
        let f=front(),tr=trusted(),ready=isReady(f,tr)
        var s:[String:Any]=["boot":boot,"rev":rev,"front":f?.name ?? "","ready":ready,
            "hint": !tr ? "no_ax":(ready ? "will_paste":(isSelf(f) ? "self_front":"no_autopaste")),"page":pageTag,"ver":appVersion,"clip":clipboard.restoreEnabled,"phr":phrases,"tls":tlsIdentity != nil]
        if let c=cur {s["sess"]=["sid":c.sid,"app":c.app,"text":c.text,"v":c.v,"t":c.t] as [String:Any]}
        return s
    }
    func broadcast(){
        let msg=json(["ev":"st","st":state(),"hist":Array(ended.suffix(3))])
        for c in clients.values where c.authed {wsSend(c,msg)}
    }
    /// Re-checks the session against the frontmost app/window; pushes state on change.
    @objc func environmentChanged(){
        let before=rev
        if let s=cur,let reason=staleReason(s,front()) {closeSession(reason)}
        let tr=trusted()
        if tr != lastTrusted {
            lastTrusted=tr;rev+=1
            refreshWindow()
        }
        if rev==before {rev+=1}
        broadcast()
    }

    // ---- App lifecycle ----
    var wantsDock:Bool {showsDockIcon(setting:defaults.object(forKey:dockKey)==nil ? nil:defaults.bool(forKey:dockKey),dryRun:dryRun,rendering:rendering,dockFlag:launchArgs.contains("--dock"))}
    func applicationWillFinishLaunching(_ notice:Notification){
        // Start as a menu-bar app, so finishing the launch never takes focus by itself;
        // the Dock icon is added once the launch is done (applicationDidFinishLaunching).
        NSApp.setActivationPolicy(.accessory)
    }
    func applicationDidFinishLaunching(_ notice:Notification){
        if launchArgs.contains("--list-targets") {
            // Read-only check of the real window list: prints counts, never titles, changes nothing.
            let t0=Date()
            collectTargets(ask:false){out in
                for case let a as [String:Any] in out["apps"] as? [Any] ?? [] {
                    let wins=a["windows"] as? [[String:Any]] ?? []
                    print("\(a["name"] ?? "") windows=\(wins.count) minimized=\(wins.filter{($0["min"] as? Bool)==true}.count) current=\(wins.filter{($0["cur"] as? Bool)==true}.count) front=\(a["front"] ?? false)"
                          + ((a["iterm"] as? String).map{" iterm=\($0) sessions=\((a["sessions"] as? [Any])?.count ?? 0)"} ?? ""))
                }
                print("ax=\(out["ax"] ?? false) ms=\(Int(Date().timeIntervalSince(t0)*1000))")
                exit(0)
            }
            return
        }
        rotateLogIfLarge()
        defaults.set(key,forKey:pairKeyName);defaults.set(code,forKey:pairCodeName)
        lastTrusted=trusted()
        vlog("launch version=\(appVersion) port=\(port) ws=\(wsPort) dryrun=\(dryRun) trusted=\(lastTrusted) boot=\(boot) page=\(pageTag)")
        if !dryRun {
            let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
            item.button?.image=NSImage(systemSymbolName:"mic.fill",accessibilityDescription:"VoiceBridge")
            item.button?.toolTip="VoiceBridge"
            let menu=NSMenu()
            menu.delegate=self;menu.autoenablesItems=false
            menu.addItem(withTitle:t("menu_pair","Pair phone"),action:#selector(show),keyEquivalent:"").target=self
            linkItem=menu.addItem(withTitle:"",action:#selector(copyLink(_:)),keyEquivalent:"");linkItem?.target=self
            codeItem=menu.addItem(withTitle:"",action:#selector(copyCode(_:)),keyEquivalent:"");codeItem?.target=self
            menu.addItem(.separator())
            menu.addItem(withTitle:t("menu_show_bar","Show status bar"),action:#selector(showBar),keyEquivalent:"").target=self
            autoCollapseItem=menu.addItem(withTitle:t("menu_auto_collapse","Collapse the window after pairing"),action:#selector(toggleAutoCollapse),keyEquivalent:"")
            autoCollapseItem?.target=self
            loginMenuItem=menu.addItem(withTitle:t("menu_login","Launch at login"),action:#selector(toggleLogin),keyEquivalent:"")
            loginMenuItem?.target=self
            let dock=menu.addItem(withTitle:t("menu_dock","Show in Dock"),action:#selector(toggleDock),keyEquivalent:"")
            dock.target=self;dockItems.append(dock)
            let pub=menu.addItem(withTitle:t("menu_public","Public access"),action:#selector(togglePublic),keyEquivalent:"")
            pub.target=self;publicItems.append(pub)
            devicesMenuItem=menu.addItem(withTitle:t("menu_devices","Remembered phones"),action:nil,keyEquivalent:"")
            menu.addItem(.separator())
            for (name,action) in [
                (t("menu_ax","Enable Accessibility"),#selector(permission)),
                (t("menu_reset","Reset pairing"),#selector(reset)),
                (t("menu_restart","Restart VoiceBridge"),#selector(restartFromMac)),
                (t("menu_quit","Quit VoiceBridge"),#selector(quit))
            ] {
                menu.addItem(withTitle:name,action:action,keyEquivalent:"").target=self
            }
            item.menu=menu
            tray=item;trayMenu=menu
        }
        if !rendering {buildMainMenu()}
        if launchArgs.contains("--dark") {NSApp.appearance=NSAppearance(named:.darkAqua)}
        let size=compact ? compactSize:fullSize
        window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title="VoiceBridge";window.titleVisibility = .hidden;window.titlebarAppearsTransparent=true
        window.isReleasedWhenClosed=false;window.isMovableByWindowBackground=true
        window.center()
        let saved=defaults.string(forKey:topLeftKey).map{NSPointFromString($0)}
        if !rendering,let top=usableTopLeft(saved,size:window.frame.size,screens:NSScreen.screens.map{$0.visibleFrame}) {window.setFrameTopLeftPoint(top)}
        window.delegate=self
        applyChrome()
        connect()
        if !rendering {
            // A copy that crashed may have left its cloudflared running.
            if !dryRun {
                tunnel.stopStale()
                // A plain kill (SIGTERM) becomes a normal quit, so cloudflared goes down with the app.
                signal(SIGTERM,SIG_IGN)
                let term=DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main)
                term.setEventHandler{NSApp.terminate(nil)}
                term.resume();termSource=term
            }
            applyPublic("launch")
            lastPublicState=publicState
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(environmentChanged),name:NSWorkspace.didActivateApplicationNotification,object:nil)
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(shownBySecondLaunch),name:showWindowNote,object:nil)
        Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in
            guard let self else{return}
            if address() != self.ip || self.listener==nil || self.wsListener==nil || (self.tlsIdentity != nil && (self.tlsListener==nil || self.wssListener==nil)) {self.connect()}
            if !rendering {
                if self.publicWanted && (self.publicListener==nil || self.publicWSListener==nil) {self.applyPublic("listener missing")}
                // Waiting for mac/tunnel-setup.sh or for cloudflared to be installed: pick it up by itself.
                if self.publicWanted && !dryRun && [.noBinary,.noConfig].contains(self.tunnel.state) {self.tunnel.start()}
                let pub=self.publicState
                if pub != self.lastPublicState {self.lastPublicState=pub;self.refreshWindow()}
            }
            // The code is only on screen in the full window, so only that keeps pairing open.
            if self.window.isVisible && !self.compact {self.armedUntil=Date().addingTimeInterval(600)}
            // Cheap periodic re-check: Accessibility grant, focused window, idle session.
            if self.trusted() != self.lastTrusted || (self.cur != nil && self.staleReason(self.cur!,self.front()) != nil) {self.environmentChanged()}
            for c in self.clients.values where Date().timeIntervalSince(c.lastSeen)>45 {self.drop(c,"silent for 45s")}
        }
        if let path=argValue("--render-window") {
            DispatchQueue.main.asyncAfter(deadline:.now()+1.0){
                self.buildWindowContent()
                guard let v=self.window.contentView,let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) else{exit(1)}
                v.cacheDisplay(in:v.bounds,to:rep)
                try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path))
                exit(0)
            }
            return
        }
        let atLogin=LoginItem.launchedAtLogin
        let quiet=atLogin || launchArgs.contains("--quiet")
        if quiet {quietUntil=Date().addingTimeInterval(3)}
        applyDockPolicy("launch")
        if atLogin {
            vlog("started by the login item: no window")
        } else if !quiet && (!dryRun || launchArgs.contains("--show-window")) {present()}
        // The system may still bring a freshly launched app forward: a quiet one gives the focus back.
        if quiet {DispatchQueue.main.asyncAfter(deadline:.now()+0.3){if NSApp.isActive && !self.window.isVisible {NSApp.deactivate()}}}
    }
    /// Quit, the restart path and logout all come through here: cloudflared goes with the app.
    func applicationWillTerminate(_ notice:Notification){
        if !dryRun && !rendering && tunnel.state != .stopped {tunnel.stop(quitting:true)}
    }
    /// Clicking the Dock icon.
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        if Date()>=quietUntil {present()}
        return true
    }
    /// Command+Tab, or anything else that makes VoiceBridge the active app: show the window.
    func applicationDidBecomeActive(_ notice:Notification){
        guard !rendering,window != nil,!dryRun || launchArgs.contains("--show-window") else{return}
        if shouldPresentOnActivate(windowVisible:window.isVisible,now:Date().timeIntervalSince1970,quietUntil:quietUntil.timeIntervalSince1970) {present()}
    }

    // ---- Dock icon and main menu ----
    /// Regular app (Dock icon, Command+Tab, main menu) or menu-bar only, switched at runtime.
    func applyDockPolicy(_ why:String){
        let want=wantsDock
        let policy:NSApplication.ActivationPolicy = want ? .regular:.accessory
        if NSApp.activationPolicy() != policy {
            let visible=window != nil && window.isVisible
            NSApp.setActivationPolicy(policy)
            vlog("dock icon \(want ? "on":"off") (\(why))")
            // Leaving the Dock can take the window down with the app's activation: keep it up.
            if visible && !want {DispatchQueue.main.async{self.window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}}
        }
        for item in dockItems {item.state=want ? .on:.off}
    }
    @objc func toggleDock(){
        defaults.set(!wantsDock,forKey:dockKey)
        applyDockPolicy("menu")
    }
    func buildMainMenu(){
        let main=NSMenu()
        func sub(_ title:String)->NSMenu {
            let holder=NSMenuItem(title:title,action:nil,keyEquivalent:"")
            let menu=NSMenu(title:title);holder.submenu=menu;main.addItem(holder);return menu
        }
        @discardableResult func add(_ menu:NSMenu,_ title:String,_ action:Selector?,_ key:String="",_ mods:NSEvent.ModifierFlags=[.command],mine:Bool=true)->NSMenuItem {
            let item=menu.addItem(withTitle:title,action:action,keyEquivalent:key)
            item.keyEquivalentModifierMask=mods
            if mine {item.target=self}
            return item
        }
        let appMenu=sub("VoiceBridge")
        appMenu.delegate=self
        add(appMenu,t("menu_about","About VoiceBridge"),#selector(NSApplication.orderFrontStandardAboutPanel(_:)),mine:false)
        appMenu.addItem(.separator())
        add(appMenu,t("menu_pair","Pair phone"),#selector(show))
        add(appMenu,t("menu_show_bar","Show status bar"),#selector(showBar))
        loginItems.append(add(appMenu,t("menu_login","Launch at login"),#selector(toggleLogin)))
        dockItems.append(add(appMenu,t("menu_dock","Show in Dock"),#selector(toggleDock)))
        publicItems.append(add(appMenu,t("menu_public","Public access"),#selector(togglePublic)))
        add(appMenu,t("menu_ax","Enable Accessibility"),#selector(permission))
        add(appMenu,t("menu_restart","Restart VoiceBridge"),#selector(restartFromMac))
        appMenu.addItem(.separator())
        add(appMenu,t("menu_hide","Hide VoiceBridge"),#selector(NSApplication.hide(_:)),"h",mine:false)
        add(appMenu,t("menu_hide_others","Hide Others"),#selector(NSApplication.hideOtherApplications(_:)),"h",[.command,.option],mine:false)
        add(appMenu,t("menu_show_all","Show All"),#selector(NSApplication.unhideAllApplications(_:)),mine:false)
        appMenu.addItem(.separator())
        add(appMenu,t("menu_quit","Quit VoiceBridge"),#selector(quit),"q")
        // Standard edit actions go to whatever has the focus, so copy and paste work in the window.
        let edit=sub(t("menu_edit","Edit"))
        add(edit,t("menu_undo","Undo"),Selector(("undo:")),"z",mine:false)
        add(edit,t("menu_redo","Redo"),Selector(("redo:")),"z",[.command,.shift],mine:false)
        edit.addItem(.separator())
        add(edit,t("menu_cut","Cut"),#selector(NSText.cut(_:)),"x",mine:false)
        add(edit,t("menu_copy","Copy"),#selector(NSText.copy(_:)),"c",mine:false)
        add(edit,t("menu_paste","Paste"),#selector(NSText.paste(_:)),"v",mine:false)
        add(edit,t("menu_select_all","Select All"),#selector(NSText.selectAll(_:)),"a",mine:false)
        let win=sub(t("menu_window","Window"))
        add(win,t("menu_minimize","Minimize"),#selector(NSWindow.performMiniaturize(_:)),"m",mine:false)
        add(win,t("menu_close","Close"),#selector(NSWindow.performClose(_:)),"w",mine:false)
        win.addItem(.separator())
        add(win,t("menu_front","Bring All to Front"),#selector(NSApplication.arrangeInFront(_:)),mine:false)
        NSApp.mainMenu=main
        NSApp.windowsMenu=win
    }
    @objc func quit(){NSApp.terminate(nil)}

    // ---- Restart ----
    var restarting=false
    weak var restartIcon:NSButton?
    /// Icon-only button with a circular arrow; it spins while the app restarts.
    func restartButton(_ frame:NSRect,tint:NSColor)->NSButton {
        let b=NSButton(title:"",target:self,action:#selector(restartFromMac))
        b.isBordered=false;b.frame=frame;b.wantsLayer=true
        let config=NSImage.SymbolConfiguration(pointSize:13,weight:.medium)
        b.image=NSImage(systemSymbolName:"arrow.clockwise",accessibilityDescription:t("restart_tip","Restart VoiceBridge"))?.withSymbolConfiguration(config)
        b.contentTintColor=tint;b.imagePosition = .imageOnly;b.toolTip=t("restart_tip","Restart VoiceBridge")
        restartIcon=b
        if restarting {DispatchQueue.main.async{self.spin(b)}}
        return b
    }
    func spin(_ b:NSButton){
        guard let layer=b.layer,layer.animation(forKey:"spin")==nil else{return}
        // Rotate around the centre: AppKit layers are anchored at their corner by default.
        layer.anchorPoint=CGPoint(x:0.5,y:0.5)
        layer.position=CGPoint(x:b.frame.midX,y:b.frame.midY)
        let turn=CABasicAnimation(keyPath:"transform.rotation.z")
        turn.fromValue=0;turn.toValue = -2*Double.pi
        turn.duration=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 3:0.9
        turn.repeatCount = .infinity
        layer.add(turn,forKey:"spin")
    }
    @objc func restartFromMac(){restartApp("mac")}
    /// Another copy was started and gave way to this one: show the window it was opened for.
    @objc func shownBySecondLaunch(){
        vlog("show window requested by a second launch")
        if !dryRun {show()}
    }
    /// Quits and starts the same app again with the same arguments. Pairing, settings and
    /// the Accessibility grant are untouched: same bundle, same signature, same defaults.
    func restartApp(_ source:String){
        guard !restarting else{return}
        restarting=true
        if let b=restartIcon {spin(b)}
        var args=Array(CommandLine.arguments.dropFirst())
        // Asked from the phone, or with no window on screen: come back without opening one.
        let keepWindow=source=="mac" && window != nil && window.isVisible
        args.removeAll{$0=="--quiet" || $0=="--after-restart"}
        if !keepWindow {args.append("--quiet")}
        // Tells the new copy to wait a little for this one to let go of the instance lock.
        args.append("--after-restart")
        let bundle=Bundle.main.bundleURL
        // -n: start this copy even if another copy of the app (other path, same id) is running.
        let launch = bundle.pathExtension=="app" ? ["/usr/bin/open","-n","-g",bundle.path,"--args"]+args : [CommandLine.arguments[0]]+args
        vlog("restart requested from \(source): relaunching \(bundle.lastPathComponent) args=\(args.joined(separator:" "))")
        // A detached shell waits for this process to exit (at most 10 s), then starts the app again.
        let helper=Process()
        helper.executableURL=URL(fileURLWithPath:"/bin/sh")
        helper.arguments=["-c","pid=$1; shift; ( n=0; while kill -0 \"$pid\" 2>/dev/null; do n=$((n+1)); [ $n -gt 100 ] && exit 1; sleep 0.1; done; exec \"$@\" ) >/dev/null 2>&1 &","sh","\(ProcessInfo.processInfo.processIdentifier)"]+launch
        do{try helper.run()}catch{
            vlog("restart failed: could not start the helper");restarting=false
            restartIcon?.layer?.removeAnimation(forKey:"spin");return
        }
        // Long enough for the reply to reach the phone and for the icon to be seen turning.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){NSApp.terminate(nil)}
    }
    /// New key and new code: every paired phone has to pair again.
    func resetPairing(){
        key=UUID().uuidString;code=newPairCode()
        defaults.set(key,forKey:pairKeyName);defaults.set(code,forKey:pairCodeName)
        pairFails.removeAll();pairLockedUntil=Date.distantPast
        // A new key is no use if remembered phones are simply handed it again.
        let forgotten=known.count
        known=[];saveKnown()
        vlog("pairing reset: new key and code, forgot \(forgotten) remembered phones, dropping \(clients.count) clients")
        for c in clients.values {drop(c,"pairing reset")}
    }
    @objc func reset(){resetPairing();show()}
    func menuWillOpen(_ menu:NSMenu){
        // The tray menu shows the pairing code, so opening it keeps pairing open.
        if menu===trayMenu {armedUntil=Date().addingTimeInterval(600)}
        let serving = !ip.isEmpty
        let linkOK=serving || publicState == .live
        linkItem?.title=t("menu_copy_link","Copy link")+"   "+(linkOK ? shownURL:"-");linkItem?.isEnabled=linkOK
        codeItem?.title=t("menu_copy_code","Copy pairing code")+"   "+spaced(code);codeItem?.isEnabled=serving
        autoCollapseItem?.state=autoCollapse ? .on:.off
        // Read fresh each time: the user may have changed it in System Settings.
        let login=LoginItem.state
        loginMenuItem?.state=login == .on ? .on:.off
        loginMenuItem?.title=t("menu_login","Launch at login")+(login == .needsApproval ? t("login_needs_approval"," (allow it in System Settings)"):"")
        for item in loginItems {item.state=login == .on ? .on:.off;item.title=t("menu_login","Launch at login")+(login == .needsApproval ? t("login_needs_approval"," (allow it in System Settings)"):"")}
        for item in dockItems {item.state=wantsDock ? .on:.off}
        let pub=publicState
        let pubNote:String
        switch pub {
        case .live:pubNote="   "+(publicHost ?? "")
        case .connecting:pubNote="   "+t("public_connecting","Connecting…")
        case .unset:pubNote="   "+t("public_unset","Not set up")
        case .off:pubNote=""
        }
        for item in publicItems {item.state=publicOn ? .on:.off;item.title=t("menu_public","Public access")+pubNote}
        devicesMenuItem?.title=t("menu_devices","Remembered phones")+"   \(known.count)"
        devicesMenuItem?.submenu=devicesMenu()
    }

    // ---- Launch at login ----
    @objc func toggleLogin(){
        let state=LoginItem.state
        if state == .needsApproval {
            // Registered, but switched off by the user in System Settings: that is where it is turned back on.
            NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
            return
        }
        LoginItem.set(state != .on)
        refreshWindow()
    }

    // ---- Remembered phones ----
    func saveKnown(){defaults.set(known.map{$0.dictionary},forKey:knownName)}
    func clientIP(_ endpoint:NWEndpoint)->String {
        guard case let .hostPort(host,_)=endpoint else{return ""}
        return String("\(host)".split(separator:"%").first ?? "")   // drop an interface suffix such as %en0
    }
    /// The hardware address the IP currently resolves to, or nil. Calls back on the main queue.
    func resolveMAC(_ ip:String,_ done:@escaping(String?)->Void){
        guard isPrivateIPv4(ip) else{done(nil);return}
        if dryRun {done(fakeArp[ip].flatMap(normalizeMAC));return}
        guard ip != self.ip else{done(nil);return}
        arpQ.async{
            let p=Process()
            p.executableURL=URL(fileURLWithPath:"/usr/sbin/arp")
            p.arguments=["-n",ip]
            let out=Pipe()
            p.standardOutput=out;p.standardError=FileHandle.nullDevice
            var mac:String?
            if (try? p.run()) != nil {
                let killer=DispatchWorkItem{if p.isRunning {p.terminate()}}
                DispatchQueue.global().asyncAfter(deadline:.now()+2,execute:killer)
                let text=String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
                p.waitUntilExit();killer.cancel()
                mac=parseARP(text,ip:ip)
            }
            DispatchQueue.main.async{done(mac)}
        }
    }
    /// A phone proved it has the key: remember the hardware address it came from.
    func rememberPhone(ip:String,userAgent:String,_ done:@escaping(Bool)->Void){
        resolveMAC(ip){mac in
            guard let mac else{done(false);return}
            let isNew = !self.known.contains{$0.mac==mac}
            self.known=remembering(self.known,mac:mac,label:deviceLabel(userAgent:userAgent),now:Date().timeIntervalSince1970)
            self.saveKnown()
            if isNew {vlog("remembered phone #\(titleHash(mac)) (\(self.known.first?.label ?? "")), \(self.known.count) in total");self.refreshWindow()}
            done(true)
        }
    }
    /// A page without a key asks whether the Mac knows the phone it runs on. Only the
    /// current ARP entry of the requesting IP decides; misses are limited overall.
    func knownLookup(from ip:String,_ done:@escaping([String:Any])->Void){
        let now=Date().timeIntervalSince1970
        let wait=knownLimiter.waitTime(now:now)
        if wait>0 {
            vlog("known-phone lookup from \(ip): refused, locked")
            done(["code":"known_locked","wait":Int(wait.rounded(.up))]);return
        }
        resolveMAC(ip){mac in
            if let mac,self.known.contains(where:{$0.mac==mac}) {
                vlog("known-phone lookup from \(ip): hit #\(titleHash(mac))")
                done(["ok":true,"code":"known","key":self.key]);return
            }
            let locked=self.knownLimiter.miss(now:Date().timeIntervalSince1970)
            vlog("known-phone lookup from \(ip): miss (\(mac == nil ? "address not resolved":"#"+titleHash(mac!)+" not remembered"))\(locked ? ", too many misses, locked":"")")
            done(["code":"unknown"])
        }
    }
    @objc func forgetPhone(_ sender:NSMenuItem){
        guard let mac=sender.representedObject as? String else{return}
        known.removeAll{$0.mac==mac};saveKnown()
        vlog("forgot phone #\(titleHash(mac)), \(known.count) left")
        refreshWindow()
    }
    @objc func forgetAllPhones(){
        vlog("forgot all \(known.count) remembered phones")
        known=[];saveKnown();refreshWindow()
    }
    /// Each remembered phone with when it last connected and a way to forget it.
    func devicesMenu()->NSMenu {
        let menu=NSMenu()
        menu.autoenablesItems=false
        let stamp=DateFormatter();stamp.dateFormat="MM-dd HH:mm"
        func note(_ text:String){
            let item=menu.addItem(withTitle:text,action:nil,keyEquivalent:"");item.isEnabled=false
        }
        if known.isEmpty {note(t("devices_none","No phone remembered yet"))}
        for d in known {
            let item=menu.addItem(withTitle:d.label+"   "+t("devices_last","last connected")+" "+stamp.string(from:Date(timeIntervalSince1970:d.lastSeen)),action:nil,keyEquivalent:"")
            let sub=NSMenu()
            let forget=sub.addItem(withTitle:t("devices_forget","Forget this phone"),action:#selector(forgetPhone(_:)),keyEquivalent:"")
            forget.target=self;forget.representedObject=d.mac
            item.submenu=sub
        }
        menu.addItem(.separator())
        for line in t("devices_note","A remembered phone reconnects without the pairing code.\nIt is recognised by its Wi-Fi hardware address.\nAndroid uses a different address on each Wi-Fi, so pair once per Wi-Fi.\nSomeone on the same Wi-Fi who copies that address could connect too.").components(separatedBy:"\n") {note(line)}
        if !known.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle:t("devices_forget_all","Forget all phones"),action:#selector(forgetAllPhones),keyEquivalent:"").target=self
        }
        return menu
    }
    @objc func showDevicesMenu(_ sender:NSButton){
        devicesMenu().popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.height+4),in:sender)
    }
    func copyToClipboard(_ text:String,_ sender:Any?){
        let pb=NSPasteboard.general;pb.clearContents();pb.setString(text,forType:.string)
        guard let b=sender as? NSButton else{return}
        let old=b.attributedTitle
        b.attributedTitle=NSAttributedString(string:t("copied","Copied"),attributes:old.attributes(at:0,effectiveRange:nil))
        DispatchQueue.main.asyncAfter(deadline:.now()+1.4){b.attributedTitle=old}
    }
    @objc func copyLink(_ sender:Any?){copyToClipboard(shownURL,sender)}
    @objc func copyCode(_ sender:Any?){copyToClipboard(code,sender)}
    /// Exchanges the short code for the pairing key. Wrong guesses are counted
    /// across all phones: five within a minute close the door for a while.
    func pairAttempt(_ m:[String:Any],from who:String)->[String:Any] {
        let now=Date()
        if now<pairLockedUntil {
            vlog("pair attempt from \(who): refused, locked")
            return ["code":"pair_locked","wait":Int(pairLockedUntil.timeIntervalSince(now).rounded(.up))]
        }
        guard dryRun ? fakeArmed:now<armedUntil else{
            vlog("pair attempt from \(who): refused, pairing window not opened recently")
            return ["code":"pair_closed"]
        }
        let given=String((m["code"] as? String ?? "").filter{("0"..."9").contains($0)}.prefix(12))
        if constantTimeEqual(given,code) {
            // Wrong guesses stay counted: the limit is per minute overall, whoever else succeeds.
            vlog("pair attempt from \(who): ok")
            return ["ok":true,"code":"paired","key":key]
        }
        pairFails=pairFails.filter{now.timeIntervalSince($0)<60}+[now]
        if pairFails.count>=pairMaxFails {
            pairFails.removeAll();pairLockedUntil=now.addingTimeInterval(pairLockSeconds)
            vlog("pair attempt from \(who): wrong, \(pairMaxFails) wrong within a minute, locked for \(Int(pairLockSeconds))s")
            return ["code":"pair_locked","wait":Int(pairLockSeconds)]
        }
        vlog("pair attempt from \(who): wrong, fails=\(pairFails.count)")
        return ["code":"pair_wrong","left":pairMaxFails-pairFails.count]
    }
    @objc func permission(){
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        let opts=["AXTrustedCheckOptionPrompt":true] as CFDictionary
        _=AXIsProcessTrustedWithOptions(opts)
    }

    // ---- Pairing window ----
    /// Four sections, top to bottom: heading, QR code, status (network and
    /// auto-paste permission), and how to use it.
    func buildWindowContent(){
        if compact {buildCompactContent();return}
        let dark=NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        func rgb(_ light:UInt32,_ darkValue:UInt32)->NSColor {
            let v=dark ? darkValue:light
            return NSColor(srgbRed:CGFloat((v>>16)&255)/255,green:CGFloat((v>>8)&255)/255,blue:CGFloat(v&255)/255,alpha:1)
        }
        let bg=rgb(0xF5F4EE,0x1F1E1D),surface=rgb(0xFDFCFA,0x2A2927),ink=rgb(0x1F1E1D,0xF5F4EE),muted=rgb(0x73726C,0xA6A39A),faint=rgb(0xA19E94,0x7C7A72)
        let accent=rgb(0xC96442,0xD97757),line=rgb(0xE4E1D6,0x3D3C38),okGreen=rgb(0x5F8B5A,0x8DB588),warn=rgb(0xC08A2E,0xD4A650)
        let W:CGFloat=420,H:CGFloat=fullSize.height,inset:CGFloat=36
        let view=NSView(frame:NSRect(x:0,y:0,width:W,height:H))
        view.wantsLayer=true;view.layer?.backgroundColor=bg.cgColor
        window.backgroundColor=bg
        window.contentView=view
        func serif(_ size:CGFloat,_ weight:NSFont.Weight)->NSFont {
            let base=NSFont.systemFont(ofSize:size,weight:weight)
            if let d=base.fontDescriptor.withDesign(.serif),let f=NSFont(descriptor:d,size:size) {return f}
            return base
        }
        @discardableResult func label(_ text:String,in parent:NSView,_ frame:NSRect,_ font:NSFont,_ color:NSColor,_ align:NSTextAlignment = .center)->NSTextField {
            let f=NSTextField(wrappingLabelWithString:text);f.alignment=align
            f.font=font;f.textColor=color;f.maximumNumberOfLines=2
            f.frame=frame;parent.addSubview(f)
            return f
        }
        func box(_ frame:NSRect,_ fill:NSColor,radius:CGFloat)->NSView {
            let v=NSView(frame:frame);v.wantsLayer=true
            v.layer?.backgroundColor=fill.cgColor;v.layer?.cornerRadius=radius
            v.layer?.borderWidth=1;v.layer?.borderColor=line.cgColor
            view.addSubview(v);return v
        }
        // 1. Heading
        label("VoiceBridge",in:view,NSRect(x:inset,y:H-68,width:W-inset*2,height:20),serif(14,.medium),accent)
        label(t("win_title","Scan with your phone"),in:view,NSRect(x:inset,y:H-108,width:W-inset*2,height:34),serif(24,.semibold),ink)
        // Public access connected: the QR code and the link are the https address, which works on any network.
        let pubState=publicState,pubLive=pubState == .live
        label(pubLive ? t("win_sub_public","Works on any network: scan with your phone's browser"):t("win_sub","Put your phone and computer on the same Wi-Fi, then scan"),in:view,NSRect(x:inset,y:H-150,width:W-inset*2,height:36),.systemFont(ofSize:13),muted)
        // 2. QR code
        let cardSize:CGFloat=200
        let card=box(NSRect(x:(W-cardSize)/2,y:H-164-cardSize,width:cardSize,height:cardSize),.white,radius:22)
        card.shadow={let s=NSShadow();s.shadowColor=NSColor.black.withAlphaComponent(dark ? 0.35:0.08);s.shadowBlurRadius=18;s.shadowOffset=NSSize(width:0,height:-6);return s}()
        let serving = !ip.isEmpty && listener?.state == .ready
        if serving || pubLive {
            let f=CIFilter(name:"CIQRCodeGenerator")!
            // Rendered previews must not carry the real pairing key.
            let secret=argValue("--render-window") == nil ? key:"preview"
            f.setValue(Data((shownURL+"#"+secret).utf8),forKey:"inputMessage")
            f.setValue("M",forKey:"inputCorrectionLevel")
            let raw=f.outputImage!
            let scale=floor((cardSize-36)/raw.extent.width)
            let ci=raw.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            let side=ci.extent.width
            let qr=NSImageView(frame:NSRect(x:(cardSize-side)/2,y:(cardSize-side)/2,width:side,height:side))
            qr.image=NSImage(cgImage:CIContext().createCGImage(ci,from:ci.extent)!,size:ci.extent.size)
            qr.imageScaling = .scaleNone;card.addSubview(qr)
        } else {
            label(ip.isEmpty ? t("no_lan","Connect to Wi-Fi first"):t("starting","Starting, please wait…"),in:card,NSRect(x:20,y:cardSize/2-22,width:cardSize-40,height:44),.systemFont(ofSize:14),NSColor(srgbRed:0.45,green:0.45,blue:0.42,alpha:1))
        }
        // 3. Pairing without the camera: link and code, each with a copy button
        func pill(_ title:String,_ action:Selector,_ frame:NSRect,filled:Bool)->NSButton {
            let b=NSButton(title:"",target:self,action:action)
            b.isBordered=false;b.wantsLayer=true;b.frame=frame
            b.layer?.cornerRadius=frame.height/2
            if filled {b.layer?.backgroundColor=accent.cgColor} else {b.layer?.borderWidth=1;b.layer?.borderColor=line.cgColor}
            let para=NSMutableParagraphStyle();para.alignment = .center
            b.attributedTitle=NSAttributedString(string:title,attributes:[.foregroundColor:filled ? NSColor.white:muted,.font:NSFont.systemFont(ofSize:12.5,weight:.medium),.paragraphStyle:para])
            return b
        }
        label(pubLive ? t("pair_manual_public","Away from this Wi-Fi, only the QR code pairs"):t("pair_manual","No camera? Open the link in your phone browser and enter the code"),in:view,NSRect(x:inset+4,y:card.frame.minY-20-16,width:W-inset*2-8,height:16),.systemFont(ofSize:12),faint,.left)
        let pairH:CGFloat=58
        let pairGroup=box(NSRect(x:inset,y:card.frame.minY-44-pairH*2,width:W-inset*2,height:pairH*2),surface,radius:16)
        let pairLine=NSView(frame:NSRect(x:16,y:pairH,width:pairGroup.frame.width-16,height:1))
        pairLine.wantsLayer=true;pairLine.layer?.backgroundColor=line.cgColor;pairGroup.addSubview(pairLine)
        let preview=argValue("--render-window") != nil
        func pairRow(_ index:Int,_ name:String,_ value:String,_ font:NSFont,_ action:Selector,copyable:Bool){
            let y0:CGFloat=index==0 ? pairH:0
            label(name,in:pairGroup,NSRect(x:16,y:y0+35,width:200,height:15),.systemFont(ofSize:11.5),faint,.left)
            let v=label(value,in:pairGroup,NSRect(x:16,y:y0+7,width:pairGroup.frame.width-32-66,height:26),font,ink,.left)
            v.maximumNumberOfLines=1;v.isSelectable=true
            if copyable {pairGroup.addSubview(pill(t("copy","Copy"),action,NSRect(x:pairGroup.frame.width-16-58,y:y0+15,width:58,height:28),filled:false))}
        }
        pairRow(0,t("row_link","Link"),serving || pubLive ? shownURL:"-",.monospacedDigitSystemFont(ofSize:15,weight:.medium),#selector(copyLink(_:)),copyable:serving || pubLive)
        pairRow(1,pubLive ? t("row_code_lan","Pairing code · same Wi-Fi only"):t("row_code","Pairing code"),serving ? spaced(preview ? "482913":code):"-",.monospacedDigitSystemFont(ofSize:22,weight:.semibold),#selector(copyCode(_:)),copyable:serving)
        // 4. Status and settings: labelled rows in one group
        let rowH:CGFloat=44,rows:CGFloat=5
        let group=box(NSRect(x:inset,y:pairGroup.frame.minY-14-rowH*rows,width:W-inset*2,height:rowH*rows),surface,radius:16)
        for i in 1..<Int(rows) {
            let divider=NSView(frame:NSRect(x:16,y:rowH*CGFloat(i),width:group.frame.width-16,height:1))
            divider.wantsLayer=true;divider.layer?.backgroundColor=line.cgColor;group.addSubview(divider)
        }
        let half=(group.frame.width-32)/2
        func rowY(_ index:Int)->CGFloat {rowH*(rows-1-CGFloat(index))}
        func row(_ index:Int,_ name:String,_ value:String,_ color:NSColor){
            let y=rowY(index)+(rowH-20)/2
            label(name,in:group,NSRect(x:16,y:y,width:half-20,height:20),.systemFont(ofSize:13.5,weight:.medium),ink,.left)
            if !value.isEmpty {label(value,in:group,NSRect(x:16+half-60,y:y,width:half+60,height:20),.monospacedDigitSystemFont(ofSize:13,weight:.regular),color,.right)}
        }
        row(0,t("row_net","Connection"),serving ? t("ready","Ready · {ip}").replacingOccurrences(of:"{ip}",with:ip):(ip.isEmpty ? t("no_lan","Connect to Wi-Fi first"):t("starting","Starting, please wait…")),serving ? okGreen:warn)
        let isTrusted=trusted(); lastTrusted=isTrusted
        row(1,t("row_paste","Auto-paste"),isTrusted ? t("state_on","On"):"",okGreen)
        if !isTrusted {
            group.addSubview(pill(t("enable_ax","Enable in Settings"),#selector(permission),NSRect(x:group.frame.width-16-132,y:rowY(1)+(rowH-30)/2,width:132,height:30),filled:true))
        }
        @discardableResult func rowButton(_ index:Int,_ title:String,_ action:Selector,filled:Bool)->CGFloat {
            let w=max(64,ceil((title as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12.5,weight:.medium)]).width)+28)
            group.addSubview(pill(title,action,NSRect(x:group.frame.width-16-w,y:rowY(index)+(rowH-28)/2,width:w,height:28),filled:filled))
            return w
        }
        let login=rendering && launchArgs.contains("--login-on") ? LoginState.on:LoginItem.state
        row(2,t("row_login","Launch at login"),"",muted)
        rowButton(2,login == .on ? t("login_on","On · turn off"):(login == .needsApproval ? t("login_approve","Allow in Settings"):t("login_off","Turn on")),#selector(toggleLogin),filled:false)
        row(3,t("row_devices","Remembered phones"),"",muted)
        let count=rendering ? (Int(argValue("--known") ?? "") ?? known.count):known.count
        label(t("devices_count","{n}").replacingOccurrences(of:"{n}",with:"\(count)"),in:group,NSRect(x:16+half-60,y:rowY(3)+(rowH-20)/2,width:half+60-84,height:20),.monospacedDigitSystemFont(ofSize:13,weight:.regular),muted,.right)
        rowButton(3,t("devices_manage","Manage"),#selector(showDevicesMenu(_:)),filled:false)
        // Public access through the tunnel: state on the left of the button, which turns it on or off
        // (or, before mac/tunnel-setup.sh has run, leads to the setup steps).
        row(4,t("row_public","Public access"),"",muted)
        let pubButton=publicOn ? t("public_turn_off","Turn off"):(pubState == .unset ? t("public_help","How to set up"):t("public_turn_on","Turn on"))
        let pubW=rowButton(4,pubButton,#selector(togglePublic),filled:false)
        var pubText=t("public_state_off","Off"),pubColor=muted
        switch pubState {
        case .off:break
        case .unset:pubText=t("public_unset","Not set up");if publicOn {pubColor=warn}
        case .connecting:pubText=t("public_connecting","Connecting…");pubColor=warn
        case .live:pubText=t("public_live","On · {host}").replacingOccurrences(of:"{host}",with:publicHost ?? "");pubColor=okGreen
        }
        // A host name can be long: the state may use everything between the row name and the button.
        let pubName=t("row_public","Public access")
        let pubX=16+ceil((pubName as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13.5,weight:.medium)]).width)+12
        let pubLabel=label(pubText,in:group,NSRect(x:pubX,y:rowY(4)+(rowH-20)/2,width:group.frame.width-16-pubW-8-pubX,height:20),.monospacedDigitSystemFont(ofSize:13,weight:.regular),pubColor,.right)
        pubLabel.maximumNumberOfLines=1;pubLabel.lineBreakMode = .byTruncatingMiddle;pubLabel.toolTip=pubText
        // 5. How to use
        let tipTop=group.frame.minY-22
        label(t("how_title","HOW TO USE"),in:view,NSRect(x:inset+4,y:tipTop-16,width:W-inset*2-8,height:16),.systemFont(ofSize:11,weight:.medium),faint,.left)
        label(t("win_tip","Click the target input box on the computer first, then use the mic on your phone keyboard"),in:view,NSRect(x:inset+4,y:tipTop-16-6-36,width:W-inset*2-8,height:36),.systemFont(ofSize:13),muted,.left)
        label("v"+appVersion,in:view,NSRect(x:inset,y:14,width:W-inset*2,height:14),.systemFont(ofSize:10),faint)
        // Top right, level with the window buttons: shrink to the one-line bar.
        let shrinkTitle=t("collapse","Compact")
        let shrinkW=max(56,ceil((shrinkTitle as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12.5,weight:.medium)]).width)+28)
        let shrink=pill(shrinkTitle,#selector(collapse),NSRect(x:W-14-shrinkW,y:H-8-24,width:shrinkW,height:24),filled:false)
        shrink.toolTip=t("collapse_tip","Shrink to a one-line status bar");view.addSubview(shrink)
        view.addSubview(restartButton(NSRect(x:W-14-shrinkW-6-26,y:H-8-25,width:26,height:26),tint:muted))
    }
    /// One line: a coloured dot with the connection state, Expand, and Hide.
    func buildCompactContent(){
        let dark=NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        func rgb(_ light:UInt32,_ darkValue:UInt32)->NSColor {
            let v=dark ? darkValue:light
            return NSColor(srgbRed:CGFloat((v>>16)&255)/255,green:CGFloat((v>>8)&255)/255,blue:CGFloat(v&255)/255,alpha:1)
        }
        let bg=rgb(0xF5F4EE,0x1F1E1D),ink=rgb(0x1F1E1D,0xF5F4EE),muted=rgb(0x73726C,0xA6A39A),faint=rgb(0xA19E94,0x7C7A72)
        let line=rgb(0xE4E1D6,0x3D3C38),okGreen=rgb(0x5F8B5A,0x8DB588),warn=rgb(0xC08A2E,0xD4A650)
        let W=compactSize.width,H=compactSize.height
        let view=NSView(frame:NSRect(x:0,y:0,width:W,height:H))
        view.wantsLayer=true;view.layer?.backgroundColor=bg.cgColor
        window.backgroundColor=bg;window.contentView=view
        let serving = !ip.isEmpty && listener?.state == .ready
        let st=compactStatus(hasLan:!ip.isEmpty,serving:serving || rendering,trusted:trusted(),phones:phones)
        let dot=NSView(frame:NSRect(x:18,y:H/2-4,width:8,height:8))
        dot.wantsLayer=true;dot.layer?.cornerRadius=4
        dot.layer?.backgroundColor=(st.tone == .ok ? okGreen:(st.tone == .warn ? warn:faint)).cgColor
        view.addSubview(dot)
        let expandTitle=t("expand","Expand")
        let expandW=max(56,ceil((expandTitle as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12.5,weight:.medium)]).width)+28)
        let text=t(st.key,st.fallback).replacingOccurrences(of:"{n}",with:"\(phones)")
        let label=NSTextField(labelWithString:text)
        label.font = .systemFont(ofSize:13,weight:.medium);label.textColor=ink;label.lineBreakMode = .byTruncatingTail
        label.frame=NSRect(x:34,y:H/2-9,width:W-34-14-26-6-expandW-4-26-6,height:18);view.addSubview(label)
        view.addSubview(restartButton(NSRect(x:W-14-26-6-expandW-4-26,y:H/2-13,width:26,height:26),tint:muted))
        if st.key=="compact_no_ax" {label.toolTip=t("enable_ax","Enable in Settings")}
        let para=NSMutableParagraphStyle();para.alignment = .center
        let expand=NSButton(title:"",target:self,action:#selector(expand))
        expand.isBordered=false;expand.wantsLayer=true;expand.frame=NSRect(x:W-14-26-6-expandW,y:H/2-12,width:expandW,height:24)
        expand.layer?.cornerRadius=12;expand.layer?.borderWidth=1;expand.layer?.borderColor=line.cgColor
        expand.attributedTitle=NSAttributedString(string:t("expand","Expand"),attributes:[.foregroundColor:muted,.font:NSFont.systemFont(ofSize:12.5,weight:.medium),.paragraphStyle:para])
        expand.toolTip=t("expand_tip","Show the QR code and pairing code");view.addSubview(expand)
        let hide=NSButton(title:"",target:self,action:#selector(hideWindow))
        hide.isBordered=false;hide.frame=NSRect(x:W-14-26,y:H/2-13,width:26,height:26)
        hide.image=NSImage(systemSymbolName:"xmark",accessibilityDescription:t("hide_tip","Hide to the menu bar"))
        hide.contentTintColor=faint;hide.imagePosition = .imageOnly;hide.toolTip=t("hide_tip","Hide to the menu bar")
        view.addSubview(hide)
    }
    /// Size and title-bar buttons for the current mode, keeping the top-left corner in place.
    func applyChrome(){
        let size=compact ? compactSize:fullSize
        let top=NSPoint(x:window.frame.minX,y:window.frame.maxY)
        window.setContentSize(size)
        window.setFrameTopLeftPoint(top)
        if !rendering {defaults.set(NSStringFromPoint(top),forKey:topLeftKey)}
        // The compact bar has its own Expand and Hide; the title bar buttons would crowd it.
        for kind in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {window.standardWindowButton(kind)?.isHidden=compact}
    }
    func setCompact(_ on:Bool,_ why:String){
        collapseWork?.cancel();collapseWork=nil
        if !on {collapseArmed = phones==0}
        guard on != compact else{return}
        compact=on;defaults.set(on,forKey:compactKey)
        if on {collapseArmed=false}
        vlog("window \(on ? "compact":"full") (\(why))")
        applyChrome();buildWindowContent()
    }
    /// Shows the window in whatever mode it was left in.
    func present(){
        if !compact {armedUntil=Date().addingTimeInterval(600);collapseArmed = phones==0}
        buildWindowContent()
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    /// Menu "Pair phone": the full window, since the QR code and pairing code are what you need.
    @objc func show(){setCompact(false,"pair");present()}
    @objc func showBar(){setCompact(true,"menu");present()}
    @objc func collapse(){setCompact(true,"button")}
    @objc func expand(){setCompact(false,"button");armedUntil=Date().addingTimeInterval(600)}
    @objc func hideWindow(){window.orderOut(nil);vlog("window hidden")}
    @objc func toggleAutoCollapse(){
        defaults.set(!autoCollapse,forKey:autoCollapseKey)
        vlog("setting autoCollapse=\(autoCollapse)")
    }
    /// Redraws a window that is on screen (or in the Dock) without bringing it forward.
    func refreshWindow(){
        guard window != nil,window.isVisible || window.isMiniaturized else{return}
        buildWindowContent()
    }
    func phonesChanged(from before:Int){
        let now=phones
        guard now != before else{return}
        if compact {refreshWindow()}
        guard shouldAutoCollapse(enabled:autoCollapse,armed:collapseArmed,visible:window != nil && window.isVisible,compact:compact,phonesBefore:before,phonesAfter:now) else{return}
        // A short pause so the user sees the pairing went through before the window shrinks.
        collapseWork?.cancel()
        let work=DispatchWorkItem{ [weak self] in
            guard let self,self.phones>0,!self.compact,self.window.isVisible else{return}
            self.setCompact(true,"phone paired")
        }
        collapseWork=work
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5,execute:work)
    }
    func windowDidMove(_ notification:Notification){
        guard !rendering else{return}
        defaults.set(NSStringFromPoint(NSPoint(x:window.frame.minX,y:window.frame.maxY)),forKey:topLeftKey)
    }

    // ---- Public access ----
    // Off unless the user turns it on. Then two more listeners on 127.0.0.1 (http and ws, port+4
    // and port+5) take what cloudflared forwards from https://<publicHost>/, and cloudflared runs
    // as a child process. They are independent of the LAN listeners and of the LAN address.
    /// The public host name, or nil when none is set. A dry-run started with --public-host uses that.
    var publicHost:String? {
        if rendering {return argValue("--public")=="unset" ? nil:"vb.example.com"}
        if let h=publicHostFlag {return h}
        return defaults.string(forKey:publicHostKey).flatMap(normalizePublicHost)
    }
    var publicOn:Bool {
        if rendering {return ["on","connecting"].contains(argValue("--public") ?? "")}
        return publicHostFlag != nil || defaults.bool(forKey:publicOnKey)
    }
    /// The loopback listeners exist only while public access is on and a host name is set.
    var publicWanted:Bool {publicOn && publicHost != nil}
    var publicState:PublicStatus {
        if rendering {
            switch argValue("--public") ?? "off" {case "on":return .live;case "connecting":return .connecting;case "unset":return .unset;default:return .off}
        }
        // The dry-run never starts cloudflared: with a host name it counts as connected.
        if dryRun {return publicStatus(on:publicOn,host:publicHost,configFound:true,binaryFound:true,connected:true)}
        return publicStatus(on:publicOn,host:publicHost,configFound:FileManager.default.fileExists(atPath:tunnel.configURL.path),binaryFound:tunnel.locate() != nil,connected:tunnel.state == .connected)
    }
    var publicURL:String {"https://\(publicHost ?? "")/"}
    /// What the QR code and the Link row carry: the public address while it answers, else the LAN one.
    var shownURL:String {publicState == .live ? publicURL:url}
    var lastPublicState:PublicStatus?
    /// Brings the loopback listeners and cloudflared in line with the settings.
    func applyPublic(_ why:String){
        if publicWanted {
            if publicListener==nil {publicListener=startHTTP(secure:false,pub:true)}
            if publicWSListener==nil {publicWSListener=startWebSocket(secure:false,pub:true)}
            if !dryRun {tunnel.start()}
        } else {
            if publicListener != nil || publicWSListener != nil {vlog("public access off (\(why))")}
            publicListener?.cancel();publicWSListener?.cancel();publicListener=nil;publicWSListener=nil
            for c in clients.values where c.pub {drop(c,"public access off")}
            if !dryRun && tunnel.state != .stopped {tunnel.stop()}
        }
        refreshWindow()
    }
    @objc func togglePublic(){
        // Nothing to switch on before mac/tunnel-setup.sh has run: show how to set it up instead.
        if !publicOn && publicState == .unset {NSWorkspace.shared.open(publicHelpURL);return}
        defaults.set(!publicOn,forKey:publicOnKey)
        vlog("setting publicOn=\(publicOn) host=\(publicHost ?? "-")")
        applyPublic("toggle")
    }
    /// Refusals on the public listeners come from the internet: logged, at most one line every 10 s.
    func publicRefused(_ what:String){
        guard let skipped=publicNoise.allow(now:Date().timeIntervalSince1970) else{return}
        vlog("public: refused \(what)\(skipped>0 ? " (\(skipped) more refused since the last line)":"")")
    }

    // ---- Listeners ----
    // Four ports: http and ws as before, plus https and wss (same handlers behind TLS)
    // once the local certificate is ready. Public access adds two loopback ones (above).
    var origins:Set<String> {["http://\(ip):\(port)","https://\(ip):\(tlsPort)"]}
    func connect(){
        for l in [listener,wsListener,tlsListener,wssListener] {l?.cancel()}
        listener=nil;wsListener=nil;tlsListener=nil;wssListener=nil
        for c in clients.values where !c.pub {drop(c,"listener restart")}
        ip=address()
        vlog("connect ip=\(ip)")
        guard !ip.isEmpty else{return}
        prepareTLS()
        listener=startHTTP(secure:false)
        wsListener=startWebSocket(secure:false)
        if tlsIdentity != nil {
            tlsListener=startHTTP(secure:true)
            wssListener=startWebSocket(secure:true)
        }
    }
    /// Loads (or first creates) the local CA and a certificate for the current IP.
    func prepareTLS(){
        tlsIdentity=nil
        var tls=LocalTLS(dir:dataDir)
        tls.log={vlog($0)}
        guard let identity=tls.identity(ip:ip),let wrapped=sec_identity_create(identity) else{
            vlog("tls: https is off");return
        }
        caData=tls.caDER()
        tlsIdentity=wrapped
        vlog("tls: https ready on \(tlsPort), wss on \(wssPort), self-check=\(tls.selfCheck(ip:ip))")
    }
    /// `host`: the address to bind; the LAN address unless given (the public listeners use loopback).
    func parameters(_ localPort:Int,secure:Bool,keepalive:Bool,host:String?=nil)->NWParameters? {
        let tcp=NWProtocolTCP.Options()
        tcp.noDelay=true
        if keepalive {tcp.enableKeepalive=true;tcp.keepaliveIdle=15;tcp.keepaliveInterval=5;tcp.keepaliveCount=3}
        var tls:NWProtocolTLS.Options?
        if secure {
            guard let identity=tlsIdentity else{return nil}
            let options=NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(options.securityProtocolOptions,identity)
            sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions,.TLSv12)
            tls=options
        }
        let config=NWParameters(tls:tls,tcp:tcp)
        // Reply closes each connection from our side, so restarts find the port
        // held by TIME_WAIT sockets for ~30s unless address reuse is allowed.
        config.allowLocalEndpointReuse=true
        config.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(host ?? ip),port:NWEndpoint.Port(rawValue:UInt16(localPort))!)
        return config
    }
    func listenerFailed(_ service:NWListener){
        if listener === service {listener=nil}
        if wsListener === service {wsListener=nil}
        if tlsListener === service {tlsListener=nil}
        if wssListener === service {wssListener=nil}
        if publicListener === service {publicListener=nil}
        if publicWSListener === service {publicWSListener=nil}
    }
    /// `pub`: the public listener, plain http on 127.0.0.1 for cloudflared.
    func startHTTP(secure:Bool,pub:Bool=false)->NWListener? {
        let localPort=pub ? publicPort:(secure ? tlsPort:port),name=pub ? "public listener":(secure ? "https listener":"listener")
        guard let config=parameters(localPort,secure:secure,keepalive:false,host:pub ? "127.0.0.1":nil),let service=try? NWListener(using:config) else{vlog("\(name) could not be created");return nil}
        service.stateUpdateHandler={ [weak self,weak service] state in
            vlog("\(name) \(state)")
            guard let self,let service else{return}
            if case .failed=state{self.listenerFailed(service)}
            if !secure {self.refreshWindow()}
        }
        service.newConnectionHandler={c in
            c.start(queue:.main)
            let t0=Date()
            var finished=false
            // A page that polls over HTTP does so about once a second while visible, so
            // a hole of a few seconds between arrivals means requests went missing on the way.
            // Everything on the public listener comes from cloudflared, so it says nothing there.
            if !pub,case let .hostPort(host,_)=c.endpoint {
                let who="\(host)"
                if let prev=self.lastHTTP[who] {
                    let gap=t0.timeIntervalSince(prev)
                    if gap>2.5,gap<10 {vlog("http gap from \(who): \(Int(gap*1000)) ms since previous connection")}
                }
                self.lastHTTP[who]=t0
            }
            // A connection that never delivers a full request is evidence for network trouble
            // between phone and Mac. On the https port it is also what a browser that does not
            // trust the certificate looks like, so that case is not worth a line.
            DispatchQueue.main.asyncAfter(deadline:.now()+15){
                if !finished && !secure {vlog("http conn from \(c.endpoint) closed after 15s without a complete request")}
                c.cancel()
            }
            self.read(c,Data(),t0,secure,pub){finished=true}
        }
        service.start(queue:.main)
        return service
    }
    /// Persistent channel for the phone page: one long-lived TCP connection instead
    /// of a new one per request, so a lost SYN cannot stall an action for seconds.
    func startWebSocket(secure:Bool,pub:Bool=false)->NWListener? {
        let name=pub ? "public ws listener":(secure ? "wss listener":"ws listener")
        let ws=NWProtocolWebSocket.Options()
        ws.autoReplyPing=true
        ws.maximumMessageSize=1<<20
        let allowed=origins
        ws.setClientRequestHandler(.main){ [weak self] _,headers in
            if pub {
                // A browser always sends Origin with a WebSocket handshake; it must be the public page.
                // Any path is accepted: cloudflared forwards /ws here.
                let origin=headers.first{$0.name.lowercased()=="origin"}?.value
                guard let self,let host=self.publicHost,publicOriginAllowed(origin,host:host,allowHTTP:dryRun,required:true) else{
                    self?.publicRefused("ws origin=\(quoted(origin ?? "-",80))")
                    return NWProtocolWebSocket.Response(status:.reject,subprotocol:nil)
                }
                return NWProtocolWebSocket.Response(status:.accept,subprotocol:nil)
            }
            for h in headers where h.name.lowercased()=="origin" && !allowed.contains(h.value) {
                vlog("ws rejected origin=\(h.value)")
                return NWProtocolWebSocket.Response(status:.reject,subprotocol:nil)
            }
            return NWProtocolWebSocket.Response(status:.accept,subprotocol:nil)
        }
        guard let config=parameters(pub ? publicWSPort:(secure ? wssPort:wsPort),secure:secure,keepalive:true,host:pub ? "127.0.0.1":nil) else{return nil}
        config.defaultProtocolStack.applicationProtocols.insert(ws,at:0)
        guard let service=try? NWListener(using:config) else{vlog("\(name) could not be created");return nil}
        service.stateUpdateHandler={ [weak self,weak service] state in
            vlog("\(name) \(state)")
            guard let self,let service else{return}
            if case .failed=state{self.listenerFailed(service)}
        }
        service.newConnectionHandler={ [weak self] c in
            guard let self else{return}
            self.clientSeq+=1
            let cl=Client(c,self.clientSeq)
            cl.secure=secure;cl.pub=pub
            if pub {
                // Anyone on the internet can open this socket before proving the key: only a few may
                // wait at once, and each has a few seconds to say hello with the right key.
                if self.clients.values.filter({$0.pub && !$0.authed}).count>=publicPendingMax {
                    self.publicRefused("ws: \(publicPendingMax) connections already waiting for a key")
                    c.cancel();return
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+publicHelloSeconds){ [weak self,weak cl] in
                    if let self,let cl,!cl.authed {self.drop(cl,"no key within \(Int(publicHelloSeconds))s")}
                }
            }
            self.clients[ObjectIdentifier(cl)]=cl
            c.stateUpdateHandler={ [weak self,weak cl] state in
                guard let self,let cl else{return}
                switch state {
                case .ready:vlog("ws#\(cl.n) open from \(c.endpoint) secure=\(secure)\(pub ? " public":"") clients=\(self.clients.count)")
                case let .failed(e):self.drop(cl,"failed \(e)")
                case .cancelled:self.drop(cl,"cancelled")
                default:break
                }
            }
            c.start(queue:.main)
            self.wsRead(cl)
        }
        service.start(queue:.main)
        return service
    }
    func drop(_ cl:Client,_ why:String){
        guard !cl.gone else{return}
        cl.gone=true
        let before=phones
        clients.removeValue(forKey:ObjectIdentifier(cl))
        phonesChanged(from:before)
        vlog("ws#\(cl.n) closed: \(why) lifetime_s=\(Int(Date().timeIntervalSince(cl.opened))) msgs=\(cl.messages) idle_ms=\(Int(Date().timeIntervalSince(cl.lastSeen)*1000)) authed=\(cl.authed)")
        cl.conn.cancel()
    }
    func wsSend(_ cl:Client,_ data:Data){
        guard !cl.gone else{return}
        let meta=NWProtocolWebSocket.Metadata(opcode:.text)
        let ctx=NWConnection.ContentContext(identifier:"text",metadata:[meta])
        cl.conn.send(content:data,contentContext:ctx,isComplete:true,completion:.contentProcessed{ [weak self,weak cl] error in
            if let error,let cl {self?.drop(cl,"send \(error)")}
        })
    }
    func wsRead(_ cl:Client){
        cl.conn.receiveMessage{ [weak self] data,context,_,error in
            guard let self,!cl.gone else{return}
            if let error {self.drop(cl,"receive \(error)");return}
            guard let meta=context?.protocolMetadata(definition:NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else{
                self.drop(cl,"stream ended");return
            }
            switch meta.opcode {
            case .close:self.drop(cl,"peer close code=\(meta.closeCode)");return
            case .text,.binary:
                // The page sends a heartbeat every 2s while visible.
                let gap=Date().timeIntervalSince(cl.lastSeen)
                if cl.authed,gap>4.5,gap<40 {vlog("ws#\(cl.n) gap: \(Int(gap*1000)) ms without a message")}
                cl.lastSeen=Date();cl.messages+=1
                if let data,let m=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] {self.wsMessage(cl,m)}
            default:break
            }
            self.wsRead(cl)
        }
    }
    func wsMessage(_ cl:Client,_ m:[String:Any]){
        let action=m["a"] as? String ?? ""
        let seq=m["n"]
        if !cl.authed {
            // Over the tunnel the key is compared in constant time; no lockout there (see Tunnel.swift).
            let keyOK=cl.pub ? constantTimeEqual(m["key"] as? String ?? "",key):(m["key"] as? String)==key
            guard action=="hello",keyOK else{
                if cl.pub {publicRefused("wrong key over ws")}
                wsSend(cl,json(["re":seq ?? NSNull(),"code":"rescan"]))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.2){ [weak self] in self?.drop(cl,"bad pairing key")}
                return
            }
            let before=phones
            cl.authed=true
            phonesChanged(from:before)
        }
        var m=m
        m["_secure"]=cl.secure
        m["_ip"]=cl.pub ? "":clientIP(cl.conn.endpoint)
        if cl.pub {m["_public"]=true}
        handle(m){ [weak self,weak cl] out in
            guard let self,let cl else{return}
            var out=out
            if let seq {out["re"]=seq}
            self.wsSend(cl,json(out))
        }
    }

    // ---- HTTP: serves the page, and /api as a fallback transport ----
    func reply(_ c:NWConnection,_ data:Data,_ code:Int=200,_ type:String="application/json",extra:[String]=[]){
        let text=type.hasPrefix("text/") || type.hasSuffix("json")
        let lines=["HTTP/1.1 \(code) \(code==200 ? "OK":"Denied")","Content-Type: \(type)\(text ? "; charset=utf-8":"")","Content-Length: \(data.count)",
                   "Cache-Control: no-store","X-Frame-Options: DENY","Referrer-Policy: no-referrer","Connection: close"]+extra
        c.send(content:Data((lines.joined(separator:"\r\n")+"\r\n\r\n").utf8)+data,completion:.contentProcessed{_ in c.cancel()})
    }
    /// Static files. "/" is the app on both ports. The public listener serves only what the
    /// phone page itself loads: no certificate download, no https setup page.
    func serveFile(_ c:NWConnection,_ path:String,_ query:String,secure:Bool,pub:Bool=false)->Bool {
        if pub && (path=="/setup" || path=="/ca.crt") {return false}
        if pub && path=="/ping" {reply(c,json(["ok":true]));return true}
        switch path {
        case "/","/index.html","/app":
            // Plain http is the default way in; /app is kept for links from earlier builds.
            reply(c,page,200,"text/html")
        case "/setup":
            // Optional: how to install the certificate so the phone can use https.
            reply(c,Data(String(decoding:landingPage,as:UTF8.self).replacingOccurrences(of:"__TLS__",with:tlsIdentity != nil ? "1":"0").utf8),200,"text/html")
        case "/ca.crt":
            guard let caData else{return false}
            // Android saves it as a file to install from Settings; iOS wants it inline to offer the profile.
            reply(c,caData,200,"application/x-x509-ca-cert",extra:query.contains("inline") ? []:["Content-Disposition: attachment; filename=\"VoiceBridge-CA.crt\""])
        case "/ping":
            // Pages on the http origin ask this over https to learn whether the phone trusts the certificate.
            reply(c,json(["ok":true]),200,"application/json",extra:["Access-Control-Allow-Origin: http://\(ip):\(port)"])
        case "/manifest.webmanifest":
            reply(c,webManifest,200,"application/manifest+json")
        case "/sw.js":
            reply(c,serviceWorker,200,"text/javascript")
        case "/icon-192.png","/favicon.ico":
            reply(c,resource("icon-192","png"),200,"image/png")
        case "/icon-512.png":
            reply(c,resource("icon-512","png"),200,"image/png")
        case "/mic.png":
            reply(c,resource("mic","png"),200,"image/png")
        default:
            return false
        }
        return true
    }
    func read(_ c:NWConnection,_ prior:Data,_ t0:Date,_ secure:Bool,_ pub:Bool,_ finished:@escaping()->Void){
        c.receive(minimumIncompleteLength:1,maximumLength:65536){ chunk,_,done,error in
            guard let chunk,error==nil,prior.count+chunk.count<=262144 else{finished();c.cancel();return}
            let data=prior+chunk
            guard let marker=data.range(of:Data("\r\n\r\n".utf8)) else{self.read(c,data,t0,secure,pub,finished);return}
            let lines=String(decoding:data[..<marker.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
            var h=[String:String]()
            for line in lines.dropFirst(){
                let pair=line.split(separator:":",maxSplits:1)
                if pair.count==2{h[pair[0].lowercased()]=pair[1].trimmingCharacters(in:.whitespaces)}
            }
            // The phone's address over the tunnel, as Cloudflare saw it: for the log only.
            let farIP=String((h["cf-connecting-ip"] ?? "").prefix(45))
            if pub {
                guard let host=self.publicHost,publicHostMatches(h["host"],host:host) else{
                    finished();self.publicRefused("host \(quoted(h["host"] ?? "-",80)) from \(farIP.isEmpty ? "-":farIP)");self.reply(c,Data(),403);return
                }
            } else {
                guard h["host"]==self.ip+":\(secure ? tlsPort:port)" else{finished();self.reply(c,Data(),403);return}
            }
            let reqParts=lines[0].split(separator:" ",maxSplits:2)
            let method=reqParts.first.map(String.init) ?? ""
            let target=reqParts.count>=2 ? reqParts[1].split(separator:"?",maxSplits:1,omittingEmptySubsequences:false).map(String.init):[""]
            let rawPath=target[0],query=target.count>1 ? target[1]:""
            let originOK=pub ? publicOriginAllowed(h["origin"],host:self.publicHost ?? "",allowHTTP:dryRun,required:false)
                             : h["origin"]==nil || self.origins.contains(h["origin"]!)
            if pub && !originOK {finished();self.publicRefused("origin \(quoted(h["origin"] ?? "-",80)) from \(farIP.isEmpty ? "-":farIP)");self.reply(c,Data(),403);return}
            if method=="GET" {
                finished()
                if !self.serveFile(c,rawPath,query,secure:secure,pub:pub) {self.reply(c,Data(),404)}
                return
            }
            if pub && method=="POST" && (rawPath=="/pair" || rawPath=="/known") {
                // Over the internet only the long key from the QR code authenticates: the 6-digit code
                // could be guessed, and the hardware-address lookup only means something on the LAN.
                finished();self.reply(c,json(["code":"public"]),403);return
            }
            if method=="POST" && rawPath=="/pair" {
                // No pairing key yet, so only the Host/Origin checks and the attempt limit apply.
                guard originOK,let size=Int(h["content-length"] ?? ""),size>0,size<2000 else{finished();self.reply(c,Data(),403);return}
                let body=data[marker.upperBound...]
                if body.count<size{self.read(c,data,t0,secure,pub,finished);return}
                finished()
                let m=((try? JSONSerialization.jsonObject(with:Data(body.prefix(size)))) as? [String:Any]) ?? [:]
                var who="\(c.endpoint)"
                if case let .hostPort(host,_)=c.endpoint {who="\(host)"}
                self.reply(c,json(self.pairAttempt(m,from:who)));return
            }
            if method=="POST" && rawPath=="/known" {
                // No key either: the answer depends only on which hardware address the request came from.
                guard originOK,let size=Int(h["content-length"] ?? ""),size>0,size<2000 else{finished();self.reply(c,Data(),403);return}
                if data[marker.upperBound...].count<size{self.read(c,data,t0,secure,pub,finished);return}
                finished()
                self.knownLookup(from:self.clientIP(c.endpoint)){out in self.reply(c,json(out))};return
            }
            let keyOK=pub ? constantTimeEqual(h["x-pair"] ?? "",self.key):h["x-pair"]==self.key
            guard method=="POST",rawPath=="/api",keyOK,originOK,
                  let size=Int(h["content-length"] ?? ""),size>0,size<250000 else{
                if pub && method=="POST" && rawPath=="/api" && !keyOK {self.publicRefused("wrong key on /api from \(farIP.isEmpty ? "-":farIP)")}
                finished();self.reply(c,Data(),403);return
            }
            let body=data[marker.upperBound...]
            if body.count<size{self.read(c,data,t0,secure,pub,finished);return}
            finished()
            guard var args=(try? JSONSerialization.jsonObject(with:Data(body.prefix(size)))) as? [String:Any] else{self.reply(c,Data(),400);return}
            args["_secure"]=secure
            args["_ip"]=pub ? farIP:self.clientIP(c.endpoint)
            if pub {args["_public"]=true}
            self.handle(args){out in self.reply(c,json(out))}
        }
    }

    // ---- Window switcher ----
    // Apps and windows come from NSWorkspace and the Accessibility API; iTerm2 tabs and
    // panes come from its AppleScript interface, which needs the Automation permission.
    let switchSkip:Set<String>=[ownBundleID,"com.apple.loginwindow","com.apple.SecurityAgent","com.apple.ScreenSaver.Engine"]
    func switchable()->[(pid:pid_t,name:String,bid:String)] {
        NSWorkspace.shared.runningApplications.filter{$0.activationPolicy == .regular && !switchSkip.contains($0.bundleIdentifier ?? "") && !$0.isTerminated}
            .map{($0.processIdentifier,$0.localizedName ?? "",$0.bundleIdentifier ?? "")}
            .filter{!$0.1.isEmpty}
    }
    /// What the switcher offers; the dry-run stand-ins go through the same filter.
    func targetApps()->[(pid:pid_t,name:String,bid:String)] {
        dryRun ? fakeTargets.map{(pid_t($0["pid"] as? Int ?? 0),$0["name"] as? String ?? "",$0["bid"] as? String ?? "")}.filter{!switchSkip.contains($0.2)}
               : switchable()
    }
    /// Standard windows of an app, in the order the Accessibility API gives them. Any thread.
    func axWindows(_ pid:pid_t)->[(el:AXUIElement,title:String,min:Bool)] {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.3)
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(app,kAXWindowsAttribute as CFString,&value) == .success,let list=value as? [AXUIElement] else{return []}
        var out=[(el:AXUIElement,title:String,min:Bool)]()
        for w in list.prefix(40) {
            func attr(_ name:String)->CFTypeRef? {var v:CFTypeRef?;return AXUIElementCopyAttributeValue(w,name as CFString,&v) == .success ? v:nil}
            let title=(attr(kAXTitleAttribute) as? String) ?? ""
            let subrole=(attr(kAXSubroleAttribute) as? String) ?? ""
            // Panels, popovers and other helpers are not something to switch to.
            guard subrole==kAXStandardWindowSubrole || (subrole.isEmpty && !title.isEmpty) else{continue}
            out.append((w,title,(attr(kAXMinimizedAttribute) as? Bool) ?? false))
        }
        return out
    }
    func osascript(_ script:String,timeout:Double)->(ok:Bool,out:String,err:String) {
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
        p.arguments=["-e",script]
        let out=Pipe(),err=Pipe()
        p.standardOutput=out;p.standardError=err
        do{try p.run()}catch{return (false,"","cannot start osascript")}
        let killer=DispatchWorkItem{if p.isRunning {p.terminate()}}
        DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:killer)
        let o=String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        let e=String(decoding:err.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        p.waitUntilExit();killer.cancel()
        return (p.terminationStatus==0,o,e)
    }
    /// iTerm2's sessions and whether we may ask for them: ok, ask (never asked), denied, or off.
    /// Only `ask` may make macOS show its permission prompt. Background thread.
    func iTermSessions(ask:Bool)->(state:String,sessions:[ITermSession]) {
        if dryRun {return (fakeITerm,fakeITerm=="ok" ? parseITermSessions(fakeITermRaw):[])}
        let target=NSAppleEventDescriptor(bundleIdentifier:iTermBundleID)
        let status=AEDeterminePermissionToAutomateTarget(target.aeDesc,typeWildCard,typeWildCard,false)
        if status == OSStatus(errAEEventNotPermitted) {return ("denied",[])}
        if status == -1744 && !ask {return ("ask",[])}   // errAEEventWouldRequireUserConsent
        if status != noErr && status != -1744 {return ("off",[])}
        let r=osascript(iTermListScript,timeout:status==noErr ? 4:90)
        if r.ok {return ("ok",parseITermSessions(r.out))}
        vlog("iterm list failed: \(r.err.contains("-1743") ? "not permitted":"error")")
        return (r.err.contains("-1743") ? "denied":"off",[])
    }
    func collectTargets(ask:Bool,_ done:@escaping([String:Any])->Void){
        let f=front(),tr=trusted()
        let apps=targetApps()
        let fakes=fakeTargets,fakeWin=fakeFront.win
        let focused = (!dryRun && tr) ? f.flatMap{self.focusedWindow($0.pid)}:nil
        targetQ.async{
            var list=[[String:Any]]()
            for a in apps {
                var item:[String:Any]=["id":encodeTarget(.app(pid:a.pid)),"name":a.name,"front":a.pid==f?.pid]
                var wins=[[String:Any]]()
                if dryRun {
                    let raw=(fakes.first{($0["pid"] as? Int)==Int(a.pid)}?["windows"] as? [[String:Any]]) ?? []
                    for (i,w) in raw.enumerated() {
                        let title=w["title"] as? String ?? ""
                        wins.append(["id":encodeTarget(.window(pid:a.pid,index:i,hash:titleHash(title))),"title":title,"min":(w["min"] as? Bool) ?? false,"cur":a.pid==f?.pid && fakeWin==100+i])
                    }
                } else if tr {
                    for (i,w) in self.axWindows(a.pid).enumerated() {
                        wins.append(["id":encodeTarget(.window(pid:a.pid,index:i,hash:titleHash(w.title))),"title":String(w.title.prefix(160)),"min":w.min,
                                     "cur":focused.map{CFEqual($0,w.el)} ?? false])
                    }
                }
                item["windows"]=wins
                if a.bid==iTermBundleID {
                    let it=self.iTermSessions(ask:ask)
                    item["iterm"]=it.state
                    item["sessions"]=it.sessions.map{["id":encodeTarget(.session(id:$0.id)),"name":$0.name,"win":$0.window,"tab":$0.tab,"pane":$0.pane,"panes":$0.panes,
                                                      "cur":$0.current && a.pid==f?.pid] as [String:Any]}
                }
                list.append(item)
            }
            DispatchQueue.main.async{done(["ok":true,"apps":list,"ax":tr])}
        }
    }
    /// Brings an app, one of its windows, or an iTerm2 session to the front.
    /// Calls back on the main queue with a result code, the app name and a log note without titles.
    func switchTo(_ target:SwitchTarget,_ done:@escaping(String,String,String)->Void){
        let apps=targetApps()
        let tr=trusted()
        func finish(_ code:String,_ name:String,_ note:String){
            vlog("switch \(note) app=\(name) -> \(code)")
            DispatchQueue.main.async{done(code,name,note)}
        }
        func activate(_ pid:pid_t){
            if dryRun {return}
            NSRunningApplication(processIdentifier:pid)?.activate(options:[.activateIgnoringOtherApps])
            if tr {AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),kAXFrontmostAttribute as CFString,kCFBooleanTrue)}
        }
        switch target {
        case let .app(pid):
            guard let a=apps.first(where:{$0.pid==pid}) else{finish("switch_gone","","kind=app");return}
            if dryRun {fakeFront=Front(pid:pid,name:a.name,bid:a.bid,win:fakeFront.pid==pid ? fakeFront.win:1)}
            activate(pid)
            finish("switched",a.name,"kind=app")
        case let .window(pid,index,hash):
            guard let a=apps.first(where:{$0.pid==pid}) else{finish("switch_gone","","kind=window id=#\(hash)");return}
            if dryRun {
                let titles=((fakeTargets.first{($0["pid"] as? Int)==Int(pid)}?["windows"] as? [[String:Any]]) ?? []).map{$0["title"] as? String ?? ""}
                guard let at=pickWindow(index:index,hash:hash,titles:titles) else{finish("switch_stale",a.name,"kind=window id=#\(hash)");return}
                fakeFront=Front(pid:pid,name:a.name,bid:a.bid,win:100+at)
                finish("switched",a.name,"kind=window id=#\(hash) index=\(at)");return
            }
            guard tr else{finish("switch_no_ax",a.name,"kind=window id=#\(hash)");return}
            targetQ.async{
                let wins=self.axWindows(pid)
                guard let at=pickWindow(index:index,hash:hash,titles:wins.map{$0.title}) else{finish("switch_stale",a.name,"kind=window id=#\(hash)");return}
                let w=wins[at]
                if w.min {AXUIElementSetAttributeValue(w.el,kAXMinimizedAttribute as CFString,kCFBooleanFalse)}
                AXUIElementPerformAction(w.el,kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(w.el,kAXMainAttribute as CFString,kCFBooleanTrue)
                DispatchQueue.main.async{
                    activate(pid)
                    finish("switched",a.name,"kind=window id=#\(hash) index=\(at) unminimized=\(w.min)")
                }
            }
        case let .session(id):
            guard let a=apps.first(where:{$0.bid==iTermBundleID}),let script=iTermSelectScript(sessionID:id) else{finish("switch_gone","iTerm2","kind=session id=#\(titleHash(id))");return}
            if dryRun {
                guard fakeITerm=="ok" else{finish("switch_denied",a.name,"kind=session id=#\(titleHash(id))");return}
                guard parseITermSessions(fakeITermRaw).contains(where:{$0.id==id}) else{finish("switch_stale",a.name,"kind=session id=#\(titleHash(id))");return}
                fakeITermRaw=fakeITermRaw.replacingOccurrences(of:"current\t[^\n]*",with:"current\t\(id)",options:.regularExpression)
                fakeFront=Front(pid:a.pid,name:a.name,bid:a.bid,win:Int(titleHash(id),radix:16) ?? 7)
                finish("switched",a.name,"kind=session id=#\(titleHash(id))");return
            }
            targetQ.async{
                let r=self.osascript(script,timeout:5)
                let code = r.ok ? (r.out.contains("ok") ? "switched":"switch_stale"):(r.err.contains("-1743") ? "switch_denied":"switch_gone")
                finish(code,a.name,"kind=session id=#\(titleHash(id))")
            }
        }
    }

    // ---- Actions (shared by WebSocket and HTTP) ----
    func handle(_ m:[String:Any],_ reply:@escaping Reply){
        let action=(m["a"] as? String) ?? (m["action"] as? String) ?? ""
        switch action {
        case "status":
            // Plain HTTP health check, e.g. curl; `code` is no_ax when Accessibility is missing.
            let st=state()
            reply(["code":st["hint"] ?? "","ready":st["ready"] ?? false,"target":st["front"] ?? "","st":st])
        case "hello":
            // `caps` is what the phone's browser reports: secure context, wake lock, service worker, display mode.
            let caps=(m["caps"] as? [String:Any]).map{String(String(decoding:json($0),as:UTF8.self).prefix(200))} ?? "-"
            let viaPublic=(m["_public"] as? Bool)==true
            let farIP=(m["_ip"] as? String).flatMap{$0.isEmpty ? nil:$0} ?? "-"
            let via=viaPublic ? " via=public ip=\(farIP)":""
            vlog("hello ua=\(quoted(m["ua"] as? String ?? "",120)) page=\(m["page"] as? String ?? "-") reconnects=\(m["reconnects"] ?? "-") https=\(m["_secure"] ?? "-") caps=\(caps)\(via)")
            // Over the tunnel the requester's address says nothing about a phone on the LAN: nothing to remember.
            if viaPublic {reply(["ok":true,"st":state(),"hist":ended]);return}
            // Every authenticated hello refreshes (or creates) the record of the phone's hardware address.
            rememberPhone(ip:m["_ip"] as? String ?? "",userAgent:m["ua"] as? String ?? ""){remembered in
                reply(["ok":true,"st":self.state(),"hist":self.ended,"known":remembered])
            }
        case "ping":
            var out:[String:Any]=["pong":m["t"] ?? 0,"rev":rev]
            if (m["rev"] as? Int) != rev {out["st"]=state()}
            reply(out)
        case "set":
            if let v=m["restoreClipboard"] as? Bool {
                defaults.set(!v,forKey:"noClipboardRestore");rev+=1
                vlog("setting restoreClipboard=\(v)")
                broadcast()
            }
            if let list=m["phrases"] as? [Any] {
                // Trimmed, no empties or duplicates, at most 12 of 200 characters each.
                var clean=[String]()
                for case let p as String in list {
                    let text=String(normalizeNewlines(p).trimmingCharacters(in:.whitespacesAndNewlines).prefix(200))
                    if !text.isEmpty,!clean.contains(text),clean.count<12 {clean.append(text)}
                }
                phrases=clean;defaults.set(clean,forKey:phrasesName);rev+=1
                vlog("setting phrases count=\(clean.count)")
                broadcast()
            }
            reply(["ok":true,"st":state()])
        case "restart":
            // Asked from the phone's settings. The reply goes out first; the page reconnects by itself.
            reply(["ok":true,"code":"restarting"])
            restartApp("phone")
        case "probe":
            reply(["ok":true])
        case "diag":
            for case let e as [String:Any] in (m["events"] as? [Any] ?? []).prefix(200) {
                vlog("client-diag "+String(String(decoding:json(e),as:UTF8.self).prefix(700)))
            }
            reply(["ok":true])
        case "debug":
            // Test hook, dry-run only: move the simulated frontmost app/window.
            guard dryRun else{reply(["code":"bad_action"]);return}
            if let p=m["pid"] as? Int {fakeFront.pid=pid_t(p)}
            if let n=m["name"] as? String {fakeFront.name=n}
            if let b=m["bid"] as? String {fakeFront.bid=b}
            if let w=m["win"] as? Int {fakeFront.win=w}
            if let tr=m["trusted"] as? Bool {fakeTrusted=tr}
            if let armed=m["armed"] as? Bool {fakeArmed=armed}
            if let table=m["arp"] as? [String:String] {fakeArp=table}
            if let mac=(m["forget"] as? String).flatMap(normalizeMAC) {known.removeAll{$0.mac==mac};saveKnown()}
            if let list=m["targets"] as? [[String:Any]] {fakeTargets=list}
            if let state=m["iterm"] as? String {fakeITerm=state}
            if let raw=m["itermRaw"] as? String {fakeITermRaw=raw}
            if (m["reset"] as? Bool)==true {resetPairing()}
            environmentChanged()
            reply(["ok":true,"st":state(),"field":dryField])
        case "targets":
            // What the phone can switch to. Titles go to the paired phone only, never into the log.
            collectTargets(ask:(m["ask"] as? Bool)==true){out in reply(out)}
        case "paste","edit","enter","new","switch":
            guard let id=m["id"] as? String,!id.isEmpty,id.count<100 else{reply(["code":"invalid"]);return}
            if let saved=recent[id] {vlog("\(action) id=\(id) duplicate -> saved reply");reply(saved);return}
            if inflight[id] != nil {inflight[id]!.append(reply);return}
            inflight[id]=[reply]
            perform(action,m){ [weak self] out in
                guard let self else{return}
                self.recent[id]=out;self.recentOrder.append(id)
                if self.recentOrder.count>300 {self.recent.removeValue(forKey:self.recentOrder.removeFirst())}
                for r in self.inflight.removeValue(forKey:id) ?? [] {r(out)}
            }
        default:
            reply(["code":"bad_action"])
        }
    }
    func perform(_ action:String,_ m:[String:Any],_ done:@escaping Reply){
        let t0=Date()
        let f=front(),tr=trusted(),ready=isReady(f,tr)
        let meta="try=\(m["try"] ?? "-") queued_ms=\(m["queued_ms"] ?? "-")"
        func finish(_ out:[String:Any],_ note:String=""){
            var out=out
            out["st"]=state()
            vlog("\(action) \(meta) \(note) act_ms=\(Int(Date().timeIntervalSince(t0)*1000)) -> code=\(out["code"] ?? "") ok=\(out["ok"] ?? false)")
            done(out)
            broadcast()
        }
        // A session that lost its target is closed before anything else happens.
        if let s=cur,let reason=staleReason(s,f) {closeSession(reason)}
        switch action {
        case "new":
            closeSession("manual")
            finish(["ok":true,"code":"session_closed"])
        case "switch":
            guard let target=decodeTarget(m["target"] as? String ?? "") else{finish(["code":"invalid"]);return}
            switchTo(target){code,name,note in
                // The frontmost app or window just changed: close the entry that belonged to the old one.
                DispatchQueue.main.asyncAfter(deadline:.now()+(dryRun ? 0:0.35)){
                    self.environmentChanged()
                    var out:[String:Any]=["code":code,"arg":name,"hist":self.ended]
                    if code=="switched" {out["ok"]=true}
                    finish(out,note)
                }
            }
        case "paste":
            guard let raw=m["text"] as? String,!raw.isEmpty,raw.utf8.count<=48000 else{finish(["code":"split_text"]);return}
            let text=normalizeNewlines(raw)
            // VoiceBridge's own window in front: nothing is typed, and the phone keeps its text.
            if tr && isSelf(f) {finish(["code":"self_front","arg":f?.name ?? ""],"chars=\(text.count) own window in front");return}
            guard ready,let f else{
                // No auto-paste possible: leave the text on the clipboard for a manual paste.
                if dryRun {vlog("DRY clipboard only: \(quoted(text))")}
                else if !clipboard.put(text,transient:false) {finish(["code":"clipboard_busy"]);return}
                ended.append(["sid":"\(boot)-c\(counter)","app":f?.name ?? "","text":text,"reason":"copied","t":nowMs(),"end":nowMs()])
                counter+=1;rev+=1
                finish(["ok":true,"code":tr ? "copied":"no_ax","arg":f?.name ?? "","hist":ended],"chars=\(text.count)")
                return
            }
            if cur==nil {
                counter+=1
                cur=Session(sid:"\(boot)-\(counter)",pid:f.pid,app:f.name,text:"",v:0,t:nowMs(),last:Date(),axWindow:focusedWindow(f.pid),fakeWindow:f.win)
                dryField=""
                vlog("session \(cur!.sid) opened app=\(f.name) pid=\(f.pid)")
            }
            cur!.text+=text;cur!.v+=1;cur!.last=Date();rev+=1
            let sid=cur!.sid,expect=cur!.text
            let plan=EditPlan(suffix:0,delete:0,insert:text)
            run([.paste(text)],plan:plan,pid:f.pid,sid:sid,expect:expect){ok in
                finish(ok ? ["ok":true,"code":"pasted","arg":f.name,"added":text,"sid":sid]:["code":"interrupted","arg":f.name],"chars=\(text.count)")
            }
        case "edit":
            guard let s=cur,(m["sid"] as? String)==s.sid,ready,let f else{
                // Not editable any more (or no auto-paste): make that final so phone and Mac agree.
                if let s=cur,(m["sid"] as? String)==s.sid {closeSession("switched")}
                finish(["code":"closed","hist":ended]);return
            }
            guard (m["base"] as? Int)==s.v else{finish(["code":"conflict"],"base=\(m["base"] ?? "-") have=\(s.v)");return}
            guard let raw=m["text"] as? String,raw.utf8.count<=48000 else{finish(["code":"split_text"]);return}
            let text=normalizeNewlines(raw)
            let plan=editPlan(old:s.text,new:text)
            if plan.isNoop {finish(["ok":true,"code":"edited","sid":s.sid],"noop");return}
            cur!.text=text;cur!.v+=1;cur!.last=Date();rev+=1
            run(steps(for:plan),plan:plan,pid:f.pid,sid:s.sid,expect:text){ok in
                finish(ok ? ["ok":true,"code":"edited","arg":f.name,"sid":s.sid]:["code":"interrupted","arg":f.name],
                       "keys=\(plan.keyCount) left=\(plan.suffix) del=\(plan.delete) ins=\(plan.insert.count)")
            }
        case "enter":
            // Enter always goes to the frontmost app, session or not. Optional `text` is the
            // phone's draft: it is pasted first, then Return. Only two cases press nothing:
            // no Accessibility grant, or a blocked app (Finder, System Settings, login window...).
            let raw=m["text"] as? String ?? ""
            guard raw.utf8.count<=48000 else{finish(["code":"split_text"]);return}
            let text=normalizeNewlines(raw)
            if tr && isSelf(f) {finish(["code":"self_front","arg":f?.name ?? ""],"chars=\(text.count) own window in front");return}
            guard ready,let f else{
                var out:[String:Any]=["code":tr ? "enter_blocked":"enter_no_ax","arg":f?.name ?? ""]
                if !text.isEmpty {
                    // Same as a paste that cannot be typed: the draft waits on the clipboard.
                    if dryRun {vlog("DRY clipboard only: \(quoted(text))")}
                    else if !clipboard.put(text,transient:false) {finish(["code":"clipboard_busy"]);return}
                    ended.append(["sid":"\(boot)-c\(counter)","app":f?.name ?? "","text":text,"reason":"copied","t":nowMs(),"end":nowMs()])
                    counter+=1;rev+=1
                    out["copied"]=true;out["hist"]=ended
                }
                finish(out,"chars=\(text.count)");return
            }
            if !text.isEmpty && cur==nil {
                counter+=1
                cur=Session(sid:"\(boot)-\(counter)",pid:f.pid,app:f.name,text:"",v:0,t:nowMs(),last:Date(),axWindow:focusedWindow(f.pid),fakeWindow:f.win)
                dryField=""
                vlog("session \(cur!.sid) opened app=\(f.name) pid=\(f.pid) (enter with draft)")
            }
            var list=[Step]()
            var plan:EditPlan?
            if !text.isEmpty {
                cur!.text+=text;cur!.v+=1;cur!.last=Date();rev+=1
                list.append(.paste(text));plan=EditPlan(suffix:0,delete:0,insert:text)
            }
            list.append(.keys(keyReturn,1,"return"))
            let sid=cur?.sid ?? "none",expect=cur?.text ?? ""
            run(list,plan:plan,pid:f.pid,sid:sid,expect:expect){ok in
                if ok {self.closeSession("entered")}
                finish(ok ? ["ok":true,"code":"enter_pressed","arg":f.name,"hist":self.ended]:["code":"interrupted","arg":f.name],
                       "chars=\(text.count) session=\(sid)")
            }
        default:
            finish(["code":"bad_action"])
        }
    }
    /// Replays steps into the frontmost app on a background queue (the main queue
    /// keeps serving heartbeats). Stops, and closes the session, if the frontmost
    /// app changes underneath.
    func run(_ list:[Step],plan:EditPlan?,pid:pid_t,sid:String,expect:String,_ done:@escaping(Bool)->Void){
        injectQ.async {
            func frontStill()->Bool {DispatchQueue.main.sync{self.front()?.pid==pid}}
            var ok=frontStill()
            let summary=list.map{$0.text}.joined(separator:", ")
            if dryRun {
                if ok {
                    let field:String=DispatchQueue.main.sync{
                        if let plan {self.dryField=applyPlan(plan,to:self.dryField).text}
                        return self.dryField
                    }
                    vlog("DRY \(sid) keys: \(summary) | field=\(quoted(field,200))\(plan != nil && field != expect ? " MISMATCH expected \(quoted(expect,200))":"")")
                } else {vlog("DRY \(sid) skipped (front app changed): \(summary)")}
            } else if ok {
                outer: for (i,step) in list.enumerated() {
                    switch step {
                    case let .keys(code,count,_):
                        let flags:CGEventFlags=(code==keyLeft || code==keyRight) ? arrowFlags:[]
                        for n in 0..<count {
                            if n>0,n%25==0,!frontStill() {ok=false;break outer}
                            press(code,flags,hold:count==1 ? 12000:1500,gap:keyGapUs)
                        }
                    case let .paste(text):
                        guard frontStill(),DispatchQueue.main.sync(execute:{self.clipboard.put(text,transient:true)}) else{ok=false;break outer}
                        usleep(40000)
                        press(keyV,.maskCommand)
                        // Let the app finish inserting before the caret is moved again.
                        if i<list.count-1 {usleep(UInt32(min(600000,150000+text.count*400)))}
                        DispatchQueue.main.async{self.clipboard.scheduleRestore()}
                    }
                }
                vlog("keys \(sid): \(summary)\(ok ? "":" ABORTED front app changed")")
            }
            DispatchQueue.main.async{
                if !ok,self.cur?.sid==sid {self.closeSession("switched")}
                done(ok)
            }
        }
    }
}
// ---- Single instance ------------------------------------------------------------
// Only one copy may serve: a second one would bind the same ports next to the first
// (address reuse allows that) and phones would talk to either at random. An exclusive
// lock on a file, held for the life of the process, decides. It works across copies
// of the app at different paths, which a scan for the bundle id would not tell apart.
// A dry-run instance has its own lock per port so tests can run beside the real app.
let showWindowNote = Notification.Name("io.github.diegoyleowu.VoiceBridge.show"+(dryRun ? ".dryrun.\(port)":""))
let lockURL = dataDir.appendingPathComponent(dryRun ? "instance-\(port).lock":"instance.lock")
var instanceLock:Int32 = -1
func acquireInstanceLock(wait:Double)->Bool {
    try? FileManager.default.createDirectory(at:dataDir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let fd=open(lockURL.path,O_CREAT|O_RDWR|O_CLOEXEC,0o600)
    guard fd>=0 else{vlog("instance lock: cannot open the lock file, starting without it");return true}
    let deadline=Date().addingTimeInterval(wait)
    while flock(fd,LOCK_EX|LOCK_NB) != 0 {
        if Date()>=deadline {close(fd);return false}
        usleep(100_000)
    }
    // The pid is only there for whoever reads the file; the lock itself is what counts.
    ftruncate(fd,0)
    let text="\(ProcessInfo.processInfo.processIdentifier)\n"
    _=text.withCString{write(fd,$0,strlen($0))}
    instanceLock=fd
    return true
}
if let want=argValue("--set-login") {
    // Used once after installing, and handy for scripts: no window, no ports, no lock.
    if want=="on" || want=="off" {
        if let problem=LoginItem.set(want=="on") {print("failed: \(problem)")}
    }
    let state=LoginItem.state
    print("launch at login: \(state == .on ? "enabled":(state == .needsApproval ? "requires approval in System Settings":"disabled"))")
    exit(0)
}
if !rendering && !launchArgs.contains("--list-targets") {
    // After a restart the old copy may still be on its way out; otherwise a short grace is enough.
    if !acquireInstanceLock(wait:launchArgs.contains("--after-restart") ? 8:0.5) {
        let holder=(try? String(contentsOf:lockURL,encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "?"
        let quiet=launchArgs.contains("--quiet")
        vlog("second launch refused: VoiceBridge is already running (pid \(holder)); this copy (pid \(ProcessInfo.processInfo.processIdentifier)) exits\(quiet ? "":" after asking it to show its window")")
        if !quiet {
            // Opening the app again is how people ask for its window, so pass that on.
            DistributedNotificationCenter.default().postNotificationName(showWindowNote,object:nil,userInfo:nil,deliverImmediately:true)
            usleep(300_000)
        }
        exit(0)
    }
}
let app=NSApplication.shared
let receiver=Receiver()
app.delegate=receiver
app.run()
