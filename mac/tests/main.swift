// Unit tests for EditPlan.swift and WindowState.swift.
// Run: swiftc mac/EditPlan.swift mac/WindowState.swift mac/Targets.swift mac/tests/main.swift -o /tmp/vb-tests && /tmp/vb-tests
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

print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
