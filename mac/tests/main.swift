// Unit tests for EditPlan.swift, WindowState.swift, Targets.swift, Devices.swift and Tunnel.swift.
// Run: swiftc mac/EditPlan.swift mac/WindowState.swift mac/Targets.swift mac/Devices.swift mac/Tunnel.swift mac/tests/main.swift -o /tmp/vb-tests && /tmp/vb-tests
import Foundation

var failures = 0
var passed = 0

func check(_ name: String, _ old: String, _ new: String, suffix: Int? = nil, delete: Int? = nil, insert: String? = nil) {
    let plan = editPlan(old: old, new: new)
    let result = applyPlan(plan, to: old)
    var problems = [String]()
    if result.text != new { problems.append("result \(result.text.debugDescription) != \(new.debugDescription)") }
    // Compare scalars too: "==" on String treats canonically equivalent text as equal.
    if Array(result.text.unicodeScalars) != Array(new.unicodeScalars) { problems.append("scalars differ") }
    if !result.caretAtEnd { problems.append("caret not at end") }
    if let suffix, plan.suffix != suffix { problems.append("suffix \(plan.suffix) != \(suffix)") }
    if let delete, plan.delete != delete { problems.append("delete \(plan.delete) != \(delete)") }
    if let insert, plan.insert != insert { problems.append("insert \(plan.insert.debugDescription) != \(insert.debugDescription)") }
    if problems.isEmpty {
        passed += 1
        print("ok   \(name): left x\(plan.suffix), backspace x\(plan.delete), insert \(plan.insert.debugDescription), right x\(plan.suffix)")
    } else {
        failures += 1
        print("FAIL \(name): \(problems.joined(separator: "; "))")
    }
}

// Required cases.
check("append", "hello", "hello world", suffix: 0, delete: 0, insert: " world")
check("delete at end", "hello world", "hello", suffix: 0, delete: 6, insert: "")
check("change in middle", "the quick brown fox", "the slow brown fox", suffix: 10, delete: 5, insert: "slow")
check("change at start", "Hello world", "Jello world", suffix: 10, delete: 1, insert: "J")
check("insert at start", "world", "hello world", suffix: 5, delete: 0, insert: "hello ")
check("delete at start", "hello world", "world", suffix: 5, delete: 6, insert: "")
check("no change", "same", "same", suffix: 0, delete: 0, insert: "")
check("empty to text", "", "abc", suffix: 0, delete: 0, insert: "abc")
check("text to empty", "abc", "", suffix: 0, delete: 3, insert: "")
check("repeated chars", "aaaa", "aaa", suffix: 0, delete: 1, insert: "")
check("repeated insert", "aaa", "aaaa", suffix: 0, delete: 0, insert: "a")
// CJK: one caret step per character.
check("cjk fix homophone", "今天天汽不错", "今天天气不错", suffix: 2, delete: 1, insert: "气")
check("cjk append", "你好", "你好，世界。", suffix: 0, delete: 0, insert: "，世界。")
check("cjk mixed", "打开 README 文件", "打开 README.md 文件", suffix: 3, delete: 0, insert: ".md")
check("cjk delete middle", "我们明天下午三点开会", "我们明天三点开会", suffix: 4, delete: 2, insert: "")
// Emoji and combining sequences are written as escapes on purpose.
let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"   // ZWJ family: one Character
let thumbs = "\u{1F44D}\u{1F3FD}"                             // thumbs up + skin tone: one Character
let flagCN = "\u{1F1E8}\u{1F1F3}", flagUS = "\u{1F1FA}\u{1F1F8}"
check("emoji zwj before edit", "a" + family + "bc", "a" + family + "xc", suffix: 1, delete: 1, insert: "x")
check("emoji replace", "ok " + thumbs + " done", "ok " + family + " done", suffix: 5, delete: 1, insert: family)
check("emoji delete", "hi" + thumbs, "hi", suffix: 0, delete: 1, insert: "")
check("emoji skin tone change", "\u{1F44D}", thumbs, suffix: 0, delete: 1, insert: thumbs)
check("flags", flagCN + flagUS, flagUS + flagUS, suffix: 1, delete: 1, insert: flagUS)
// "e" + combining acute is one Character and differs from plain "e".
check("combining add accent", "cafe", "cafe\u{301}", suffix: 0, delete: 1, insert: "e\u{301}")
check("combining remove accent", "cafe\u{301} au lait", "cafe au lait", suffix: 8, delete: 1, insert: "e")
check("combining in middle kept", "e\u{301}a", "e\u{301}b", suffix: 0, delete: 1, insert: "b")
// Newlines.
check("newline append", "line1", "line1\nline2", suffix: 0, delete: 0, insert: "\nline2")
check("newline remove", "a\nb", "ab", suffix: 1, delete: 1, insert: "")
check("edit before newline", "first lne\nsecond", "first line\nsecond", suffix: 9, delete: 0, insert: "i")
check("multi line replace", "a\nb\nc", "a\nB\nc", suffix: 2, delete: 1, insert: "B")
// CRLF is normalised before diffing so "\r\n" never counts as one caret step.
let crlf = normalizeNewlines("a\r\nb\rc")
if crlf == "a\nb\nc" && Array(crlf).count == 5 { passed += 1; print("ok   normalize newlines") }
else { failures += 1; print("FAIL normalize newlines: \(crlf.debugDescription)") }

// Randomised round trips over an alphabet with CJK, emoji, combining marks and newlines.
let alphabet: [String] = ["a", "b", " ", "\n", "中", "文", "。", family, thumbs, flagCN, "e\u{301}", "\u{301}", "1"]
var seed: UInt64 = 0x9E3779B97F4A7C15
func rnd(_ n: Int) -> Int {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return Int((seed >> 33) % UInt64(n))
}
func randomText(_ maxLen: Int) -> String {
    (0..<rnd(maxLen + 1)).map { _ in alphabet[rnd(alphabet.count)] }.joined()
}
var fuzzFailures = 0
let fuzzRuns = 20000
for _ in 0..<fuzzRuns {
    let old = randomText(12)
    var new: String
    if rnd(3) == 0 { new = randomText(12) } else {
        // A local edit of `old`, the common real-world shape.
        var chars = Array(old)
        let at = rnd(chars.count + 1)
        let del = min(rnd(3), chars.count - at)
        chars.removeSubrange(at..<(at + del))
        chars.insert(contentsOf: Array(randomText(3)), at: at)
        new = String(chars)
    }
    let plan = editPlan(old: old, new: new)
    let out = applyPlan(plan, to: old)
    if Array(out.text.unicodeScalars) != Array(new.unicodeScalars) || !out.caretAtEnd {
        fuzzFailures += 1
        if fuzzFailures <= 5 { print("FAIL fuzz: \(old.debugDescription) -> \(new.debugDescription) plan \(plan)") }
    }
}
if fuzzFailures == 0 { passed += 1; print("ok   fuzz: \(fuzzRuns) random round trips") } else { failures += 1 }

// ---- WindowState.swift ----
func expect(_ name: String, _ ok: Bool) {
    if ok { passed += 1; print("ok   \(name)") } else { failures += 1; print("FAIL \(name)") }
}
expect("status: no network wins", compactStatus(hasLan: false, serving: false, trusted: false, phones: 2).key == "no_lan")
expect("status: starting", compactStatus(hasLan: true, serving: false, trusted: true, phones: 0).key == "starting")
expect("status: no accessibility beats phones", compactStatus(hasLan: true, serving: true, trusted: false, phones: 1).tone == .warn)
expect("status: one phone", compactStatus(hasLan: true, serving: true, trusted: true, phones: 1) == CompactStatus(key: "compact_phone", fallback: "Phone connected", tone: .ok))
expect("status: two phones", compactStatus(hasLan: true, serving: true, trusted: true, phones: 2).key == "compact_phones")
expect("status: waiting", compactStatus(hasLan: true, serving: true, trusted: true, phones: 0).tone == .idle)

expect("collapse: first phone after opening", shouldAutoCollapse(enabled: true, armed: true, visible: true, compact: false, phonesBefore: 0, phonesAfter: 1))
expect("collapse: not when switched off", !shouldAutoCollapse(enabled: false, armed: true, visible: true, compact: false, phonesBefore: 0, phonesAfter: 1))
expect("collapse: not when opened with a phone already there", !shouldAutoCollapse(enabled: true, armed: false, visible: true, compact: false, phonesBefore: 0, phonesAfter: 1))
expect("collapse: not for a second phone", !shouldAutoCollapse(enabled: true, armed: true, visible: true, compact: false, phonesBefore: 1, phonesAfter: 2))
expect("collapse: not when hidden", !shouldAutoCollapse(enabled: true, armed: true, visible: false, compact: false, phonesBefore: 0, phonesAfter: 1))
expect("collapse: not when already compact", !shouldAutoCollapse(enabled: true, armed: true, visible: true, compact: true, phonesBefore: 0, phonesAfter: 1))
expect("collapse: not when a phone leaves", !shouldAutoCollapse(enabled: true, armed: true, visible: true, compact: false, phonesBefore: 1, phonesAfter: 0))

let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
let size = CGSize(width: 420, height: 752)
expect("position: none saved", usableTopLeft(nil, size: size, screens: [screen]) == nil)
expect("position: on screen kept", usableTopLeft(CGPoint(x: 100, y: 800), size: size, screens: [screen]) == CGPoint(x: 100, y: 800))
expect("position: display gone", usableTopLeft(CGPoint(x: 2000, y: 800), size: size, screens: [screen]) == nil)
expect("position: title strip above the screen", usableTopLeft(CGPoint(x: 100, y: 1200), size: size, screens: [screen]) == nil)
expect("position: on a second display", usableTopLeft(CGPoint(x: 1600, y: 600), size: size, screens: [screen, CGRect(x: 1440, y: 0, width: 1920, height: 1080)]) != nil)

// Window switcher: target ids, stale-window matching, iTerm2 listing.
expect("target: app round trip", decodeTarget(encodeTarget(.app(pid: 4242))) == .app(pid: 4242))
let wt = SwitchTarget.window(pid: 77, index: 2, hash: titleHash("README.md"))
expect("target: window round trip", decodeTarget(encodeTarget(wt)) == wt)
expect("target: session round trip", decodeTarget("s:w0t1p0-9A7B") == .session(id: "w0t1p0-9A7B"))
expect("target: hash is 6 hex digits and stable", titleHash("claude") == titleHash("claude") && titleHash("").count == 6 && titleHash("标题").allSatisfy { $0.isHexDigit })
expect("target: different titles differ", titleHash("a.swift") != titleHash("b.swift"))
for bad in ["", "x:1", "a:", "a:0", "a:-3", "a:1:2", "w:1:0", "w:1:0:zzzzzz", "w:1:-1:abcdef", "w:1:0:abc", "s:", "s:a b", "s:x\"y", "s:a\n", "s:" + String(repeating: "a", count: 81)] {
    expect("target: rejects \(bad.debugDescription.prefix(18))", decodeTarget(bad) == nil)
}
// A quote in a session id must never reach the script text.
expect("iterm: select script refuses unsafe ids", iTermSelectScript(sessionID: "x\" then do shell script \"") == nil)
expect("iterm: select script embeds a safe id once", (iTermSelectScript(sessionID: "ABC-123") ?? "").components(separatedBy: "\"ABC-123\"").count == 2)
let titles = ["main.swift", "README.md", "README.md", "notes"]
expect("window: same position, same title", pickWindow(index: 3, hash: titleHash("notes"), titles: titles) == 3)
expect("window: moved, unique title found", pickWindow(index: 0, hash: titleHash("notes"), titles: titles) == 3)
expect("window: same position wins among equal titles", pickWindow(index: 2, hash: titleHash("README.md"), titles: titles) == 2)
expect("window: moved and ambiguous is stale", pickWindow(index: 0, hash: titleHash("README.md"), titles: titles) == nil)
expect("window: closed is stale", pickWindow(index: 1, hash: titleHash("gone"), titles: titles) == nil)
expect("window: index past the end falls back to title", pickWindow(index: 9, hash: titleHash("main.swift"), titles: titles) == 0)
let listing = "current\tS-2\n101\t1\tS-1\tclaude: search rank\n101\t2\tS-2\tclaude: voicebridge\n101\t2\tS-3\ttail -f log\n102\t1\tS-4\t\n\nbroken line\n102\tx\tS-5\tbad tab\n102\t2\tbad id!\tname\n103\t1\tS-6\tname\twith\ttabs\r\n"
let sessions = parseITermSessions(listing)
expect("iterm: valid lines only", sessions.map { $0.id } == ["S-1", "S-2", "S-3", "S-4", "S-6"])
expect("iterm: windows numbered in listing order", sessions.map { $0.window } == [1, 1, 1, 2, 3])
expect("iterm: tabs and panes", sessions.map { $0.tab } == [1, 2, 2, 1, 1] && sessions.map { $0.pane } == [1, 1, 2, 1, 1] && sessions.map { $0.panes } == [1, 2, 2, 1, 1])
expect("iterm: current session marked", sessions.filter { $0.current }.map { $0.id } == ["S-2"])
expect("iterm: empty name gets a placeholder, tabs in names kept", sessions[3].name == "-" && sessions[4].name == "name\twith\ttabs")
expect("iterm: empty listing", parseITermSessions("").isEmpty && parseITermSessions("current\tS-1\n").isEmpty)

// Remembered phones: hardware addresses, ARP output, labels, limits.
expect("mac: pads and lowercases", normalizeMAC("A:B0:ab:23:C8:40") == "0a:b0:ab:23:c8:40")
for bad in ["", "ff:ff:ff:ff:ff:ff", "00:00:00:00:00:00", "01:00:5e:00:00:fb", "a:b:c:d:e", "a:b:c:d:e:f:1", "zz:00:00:00:00:00", "123:0:0:0:0:0", "(incomplete)"] {
    expect("mac: rejects \(bad)", normalizeMAC(bad) == nil)
}
let arpOut = "? (192.168.1.1) at 0:11:22:33:44:55 on en0 ifscope [ethernet]\n? (192.168.1.23) at a:b0:ab:23:c8:40 on en0 ifscope [ethernet]\n? (192.168.1.24) at (incomplete) on en0 ifscope [ethernet]\n? (192.168.1.9) at 3c:22:fb:1:2:3 on en0 ifscope permanent [ethernet]\n? (192.168.1.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]\n"
expect("arp: resolved entry", parseARP(arpOut, ip: "192.168.1.23") == "0a:b0:ab:23:c8:40")
expect("arp: ip is matched whole, not as a prefix", parseARP(arpOut, ip: "192.168.1.2") == nil)
expect("arp: incomplete entry", parseARP(arpOut, ip: "192.168.1.24") == nil)
expect("arp: the Mac's own permanent entry", parseARP(arpOut, ip: "192.168.1.9") == nil)
expect("arp: broadcast entry", parseARP(arpOut, ip: "192.168.1.255") == nil)
expect("arp: no entry", parseARP("192.168.1.77 (192.168.1.77) -- no entry\n", ip: "192.168.1.77") == nil && parseARP("", ip: "10.0.0.1") == nil)
expect("ip: private ranges only", isPrivateIPv4("10.1.2.3") && isPrivateIPv4("172.16.0.1") && isPrivateIPv4("172.31.255.9") && isPrivateIPv4("192.168.0.5")
       && !isPrivateIPv4("172.32.0.1") && !isPrivateIPv4("8.8.8.8") && !isPrivateIPv4("192.168.1") && !isPrivateIPv4("fe80::1") && !isPrivateIPv4("192.168.1.300"))
expect("fake arp: parsed", parseFakeARP("10.0.0.2=aa:bb:cc:dd:ee:01,10.0.0.3=aa:bb:cc:dd:ee:02") == ["10.0.0.2": "aa:bb:cc:dd:ee:01", "10.0.0.3": "aa:bb:cc:dd:ee:02"] && parseFakeARP("").isEmpty)
expect("label: Android with model", deviceLabel(userAgent: "Mozilla/5.0 (Linux; Android 14; Pixel 8 Build/UQ1A) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36") == "Pixel 8 (Android)")
expect("label: Android with reduced UA", deviceLabel(userAgent: "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Mobile Safari/537.36") == "Android")
expect("label: iPhone, Mac, unknown", deviceLabel(userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)") == "iPhone" && deviceLabel(userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)") == "Mac" && deviceLabel(userAgent: "") == "Phone")
var devs = remembering([], mac: "aa:bb:cc:dd:ee:01", label: "Android", now: 100)
devs = remembering(devs, mac: "aa:bb:cc:dd:ee:02", label: "iPhone", now: 200)
devs = remembering(devs, mac: "aa:bb:cc:dd:ee:01", label: "Pixel 8 (Android)", now: 300)
expect("devices: seen again moves to the front, keeps first seen, updates label", devs.map { $0.mac } == ["aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02"] && devs[0].firstSeen == 100 && devs[0].lastSeen == 300 && devs[0].label == "Pixel 8 (Android)")
for i in 0..<30 { devs = remembering(devs, mac: String(format: "aa:bb:cc:dd:%02x:10", i), label: "x", now: 400 + Double(i)) }
expect("devices: capped, oldest dropped", devs.count == knownDeviceLimit && !devs.contains { $0.mac == "aa:bb:cc:dd:ee:02" })
expect("devices: dictionary round trip", KnownDevice(devs[0].dictionary) == devs[0] && KnownDevice(["mac": "ff:ff:ff:ff:ff:ff", "label": "x", "first": 1.0, "last": 2.0]) == nil)
var limiter = MissLimiter(limit: 3, window: 60, lock: 30)
expect("limiter: locks on the third miss within the window", !limiter.miss(now: 0) && !limiter.miss(now: 10) && limiter.miss(now: 20) && limiter.waitTime(now: 25) == 25 && limiter.waitTime(now: 51) == 0)
expect("limiter: old misses expire", !limiter.miss(now: 100) && !limiter.miss(now: 170) && !limiter.miss(now: 180) && limiter.miss(now: 190))
let agent = launchAgentPlist(label: "x.login", bundlePath: "/Applications/A & B.app")
expect("launch agent: opens the bundle quietly at login, escapes the path", agent.contains("<string>/Applications/A &amp; B.app</string>") && agent.contains("<string>--quiet</string>") && agent.contains("<key>RunAtLoad</key>")
       && (try? PropertyListSerialization.propertyList(from: Data(agent.utf8), format: nil)) != nil)

expect("dock: on by default, off when the user turned it off", showsDockIcon(setting: nil, dryRun: false, rendering: false, dockFlag: false) && showsDockIcon(setting: true, dryRun: false, rendering: false, dockFlag: false) && !showsDockIcon(setting: false, dryRun: false, rendering: false, dockFlag: false))
expect("dock: dry-run and window renders only with --dock", !showsDockIcon(setting: true, dryRun: true, rendering: false, dockFlag: false) && !showsDockIcon(setting: nil, dryRun: false, rendering: true, dockFlag: false) && showsDockIcon(setting: false, dryRun: true, rendering: false, dockFlag: true))
expect("activate: opens a hidden window, not during a quiet launch, not twice", shouldPresentOnActivate(windowVisible: false, now: 10, quietUntil: 5) && !shouldPresentOnActivate(windowVisible: false, now: 4, quietUntil: 5) && !shouldPresentOnActivate(windowVisible: true, now: 10, quietUntil: 0))
expect("own app: by bundle id or by pid", isOwnApp(bid: ownBundleID, pid: 1, ownPid: 2) && isOwnApp(bid: "x.y", pid: 7, ownPid: 7) && !isOwnApp(bid: "com.googlecode.iterm2", pid: 7, ownPid: 8))

// Public access (Tunnel.swift): what the loopback listeners accept, and the cloudflared supervisor.
expect("public host: normalised, plain names only", normalizePublicHost(" VB.Example.com ") == "vb.example.com" && normalizePublicHost("vb.example.com:443") == nil
       && normalizePublicHost("https://vb.example.com") == nil && normalizePublicHost("vb.example.com/x") == nil && normalizePublicHost("localhost") == nil
       && normalizePublicHost("-a.example.com") == nil && normalizePublicHost("a..b.com") == nil && normalizePublicHost("") == nil && normalizePublicHost("vb.test") == "vb.test")
expect("public host header: exact name, any case, never with a port", publicHostMatches("VB.example.com", host: "vb.example.com") && !publicHostMatches("vb.example.com:443", host: "vb.example.com")
       && !publicHostMatches("evil.vb.example.com", host: "vb.example.com") && !publicHostMatches(nil, host: "vb.example.com") && !publicHostMatches("172.30.0.2:48627", host: "vb.example.com")
       && !publicHostMatches("", host: ""))
expect("public origin: https page only, http only in the dry-run", publicOriginAllowed("https://vb.example.com", host: "vb.example.com", allowHTTP: false, required: true)
       && !publicOriginAllowed("http://vb.example.com", host: "vb.example.com", allowHTTP: false, required: false) && publicOriginAllowed("http://vb.example.com", host: "vb.example.com", allowHTTP: true, required: true)
       && !publicOriginAllowed("https://vb.example.com.evil.io", host: "vb.example.com", allowHTTP: true, required: false) && !publicOriginAllowed("https://vb.example.com:8443", host: "vb.example.com", allowHTTP: false, required: false)
       && !publicOriginAllowed("null", host: "vb.example.com", allowHTTP: true, required: false))
expect("public origin: missing is fine for plain requests, refused for the WebSocket", publicOriginAllowed(nil, host: "vb.example.com", allowHTTP: false, required: false) && !publicOriginAllowed(nil, host: "vb.example.com", allowHTTP: false, required: true))
expect("tunnel config: tunnel.yml in the data dir", tunnelConfigURL(dataDir: URL(fileURLWithPath: "/x/VoiceBridge")).path == "/x/VoiceBridge/tunnel.yml")
expect("cloudflared: Homebrew places first, then PATH", findExecutable("cloudflared", path: "/usr/bin:/opt/x", isExecutable: { $0 == "/opt/x/cloudflared" || $0 == "/usr/local/bin/cloudflared" }) == "/usr/local/bin/cloudflared"
       && findExecutable("cloudflared", path: "/usr/bin:/opt/x", isExecutable: { $0 == "/opt/x/cloudflared" }) == "/opt/x/cloudflared" && findExecutable("cloudflared", path: nil, isExecutable: { _ in false }) == nil)
let cfgPath = "/Users/u/Library/Application Support/VoiceBridge/tunnel.yml"
expect("stale pid: only cloudflared with our config", isOurTunnelCommand("/opt/homebrew/bin/cloudflared tunnel --no-autoupdate --grace-period 1s --config \(cfgPath) run", configPath: cfgPath)
       && !isOurTunnelCommand("/opt/homebrew/bin/cloudflared tunnel --config /Users/u/other.yml run", configPath: cfgPath)
       && !isOurTunnelCommand("/bin/bash /tmp/cloudflared tunnel --config \(cfgPath) run", configPath: cfgPath) && !isOurTunnelCommand("", configPath: cfgPath)
       && !isOurTunnelCommand("/usr/bin/vim --config \(cfgPath) run", configPath: cfgPath))
var tlog = TunnelLog()
let tlines = ["2026-12-21T06:00:00Z INF Starting tunnel tunnelID=1111", "2026-12-21T06:00:01Z INF Registered tunnel connection connIndex=0 connection=a location=hkg01 protocol=quic",
              "2026-12-21T06:00:01Z INF Registered tunnel connection connIndex=1 connection=b location=sin01 protocol=quic", "2026-12-21T06:05:00Z WRN Unregistered tunnel connection connIndex=0",
              "2026-12-21T06:05:01Z WRN Unregistered tunnel connection connIndex=1"]
let tchanges = tlines.map { tlog.read($0) }
expect("tunnel log: connected on the first registered connection, lost when all are gone", tchanges == [false, true, false, false, true] && !tlog.connected)
expect("tunnel backoff: 2 s doubling to 60 s", tunnelBackoff(nil) == 2 && tunnelBackoff(2) == 4 && tunnelBackoff(32) == 60 && tunnelBackoff(60) == 60)
expect("public status: unset until host, tunnel.yml and cloudflared are all there", publicStatus(on: true, host: nil, configFound: true, binaryFound: true, connected: true) == .unset
       && publicStatus(on: false, host: "a.b", configFound: false, binaryFound: true, connected: false) == .unset && publicStatus(on: true, host: "a.b", configFound: true, binaryFound: false, connected: false) == .unset)
expect("public status: off, connecting, live", publicStatus(on: false, host: "a.b", configFound: true, binaryFound: true, connected: true) == .off
       && publicStatus(on: true, host: "a.b", configFound: true, binaryFound: true, connected: false) == .connecting && publicStatus(on: true, host: "a.b", configFound: true, binaryFound: true, connected: true) == .live)
var throttle = LogThrottle(every: 10)
expect("log throttle: one line per 10 s, the rest counted", throttle.allow(now: 100) == 0 && throttle.allow(now: 101) == nil && throttle.allow(now: 109.9) == nil && throttle.allow(now: 110) == 2 && throttle.allow(now: 115) == nil)

// The supervisor against a stand-in for cloudflared: a script that says it connected and waits.
let fakeDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vb-tunnel-test-\(ProcessInfo.processInfo.processIdentifier)")
try? FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)
let fakeCF = fakeDir.appendingPathComponent("cloudflared")
func writeFake(_ body: String) {
    try? ("#!/bin/sh\n" + body).write(to: fakeCF, atomically: true, encoding: .utf8)
    chmod(fakeCF.path, 0o755)
}
func pump(_ seconds: Double, until done: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
writeFake("echo \"$@\" > \"$(dirname \"$0\")/args\"\necho 'INF Registered tunnel connection connIndex=0' >&2\nexec sleep 30\n")
let runner = TunnelRunner(configURL: fakeDir.appendingPathComponent("tunnel.yml"), pidURL: fakeDir.appendingPathComponent("cloudflared.pid"))
runner.locate = { fakeCF.path }
var states = [TunnelRunner.State]()
runner.changed = { states.append($0) }
runner.start()
expect("runner: no tunnel.yml is a state, not a crash", runner.state == .noConfig)
try? "tunnel: x\n".write(to: runner.configURL, atomically: true, encoding: .utf8)
runner.start()
pump(5) { runner.state == .connected }
let pidText = (try? String(contentsOf: runner.pidURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
let fakePid = Int32(pidText) ?? 0
let passedArgs = (try? String(contentsOf: fakeDir.appendingPathComponent("args"), encoding: .utf8)) ?? ""
expect("runner: connected from the log line, pid file written", runner.state == .connected && fakePid > 0 && kill(fakePid, 0) == 0)
expect("runner: tunnel run with our config and no auto-update", passedArgs.trimmingCharacters(in: .whitespacesAndNewlines) == "tunnel --no-autoupdate --grace-period 1s --config \(runner.configURL.path) run")
// The stand-in is a shell script, so its command line does not start with cloudflared: never stopped as stale.
runner.stopStale()
expect("runner: a pid that is not cloudflared with our config is left alone", kill(fakePid, 0) == 0)
try? pidText.write(to: runner.pidURL, atomically: true, encoding: .utf8)
runner.stop()
pump(4) { kill(fakePid, 0) != 0 }
expect("runner: stop ends the child and removes the pid file", runner.state == .stopped && kill(fakePid, 0) != 0 && !FileManager.default.fileExists(atPath: runner.pidURL.path))
writeFake("exit 3\n")
states = []
runner.start()
pump(3.5) { states.filter { $0 == .starting }.count >= 2 }
expect("runner: an exited child is started again after 2 s", states.first == .starting && states.contains(.waiting) && states.filter { $0 == .starting }.count >= 2)
runner.stop()
expect("runner: stopped means no more restarts", runner.state == .stopped)
pump(2.5)
expect("runner: still stopped after the backoff", runner.state == .stopped)
try? FileManager.default.removeItem(at: fakeDir)

print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
