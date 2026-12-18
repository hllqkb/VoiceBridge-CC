// Pure helpers for switching windows from the phone. No AppKit here so they can
// be unit-tested on their own (see mac/tests/main.swift).
import Foundation

/// Short, stable fingerprint of a window title. It goes into target ids and into
/// the log, so that titles (which can hold private text) never do.
func titleHash(_ s: String) -> String {
    var h: UInt32 = 2166136261
    for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
    let hex = String(h & 0xFFFFFF, radix: 16)
    return String(repeating: "0", count: 6 - hex.count) + hex
}

/// Something the phone can switch to.
enum SwitchTarget: Equatable {
    case app(pid: Int32)
    case window(pid: Int32, index: Int, hash: String)
    /// An iTerm2 session (a tab or one pane of a split tab), by its unique id.
    case session(id: String)
}

func encodeTarget(_ t: SwitchTarget) -> String {
    switch t {
    case let .app(pid): return "a:\(pid)"
    case let .window(pid, index, hash): return "w:\(pid):\(index):\(hash)"
    case let .session(id): return "s:\(id)"
    }
}

/// Session ids end up inside an AppleScript string, so only plain id characters are accepted.
func isSafeSessionID(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 80 && s.unicodeScalars.allSatisfy {
        ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) || $0 == "-"
    }
}

func decodeTarget(_ s: String) -> SwitchTarget? {
    let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    switch parts.first {
    case "a":
        guard parts.count == 2, let pid = Int32(parts[1]), pid > 0 else { return nil }
        return .app(pid: pid)
    case "w":
        guard parts.count == 4, let pid = Int32(parts[1]), pid > 0, let index = Int(parts[2]), index >= 0,
              parts[3].count == 6, parts[3].allSatisfy({ $0.isHexDigit }) else { return nil }
        return .window(pid: pid, index: index, hash: parts[3])
    case "s":
        guard parts.count == 2, isSafeSessionID(parts[1]) else { return nil }
        return .session(id: parts[1])
    default:
        return nil
    }
}

/// Finds the window a target meant in the app's current window list. Windows can
/// have been opened, closed or reordered since the phone got its list: the same
/// position wins if the title still matches, otherwise a title that matches exactly
/// one window; anything else is stale and the phone should refresh.
func pickWindow(index: Int, hash: String, titles: [String]) -> Int? {
    if index < titles.count, titleHash(titles[index]) == hash { return index }
    let matches = titles.indices.filter { titleHash(titles[$0]) == hash }
    return matches.count == 1 ? matches[0] : nil
}

struct ITermSession: Equatable {
    var id: String
    var name: String
    var window: Int      // 1-based, in the order iTerm2 lists its windows
    var tab: Int         // 1-based within the window
    var pane: Int        // 1-based within the tab; more than one means a split tab
    var panes: Int       // how many panes the tab has
    var current: Bool
}

/// Parses what the listing AppleScript prints: a first line `current<TAB>id`, then
/// one line per session, `windowId<TAB>tabIndex<TAB>sessionId<TAB>name`.
func parseITermSessions(_ raw: String) -> [ITermSession] {
    var current = ""
    var windows = [String]()
    var paneCount = [String: Int]()
    var out = [ITermSession]()
    for line in raw.split(whereSeparator: { $0.isNewline }) {
        let f = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        if f.count == 2, f[0] == "current" { current = f[1]; continue }
        guard f.count == 4, let tab = Int(f[1]), tab > 0, isSafeSessionID(f[2]) else { continue }
        if !windows.contains(f[0]) { windows.append(f[0]) }
        let key = f[0] + "/" + f[1]
        paneCount[key, default: 0] += 1
        let name = f[3].trimmingCharacters(in: .whitespacesAndNewlines)
        out.append(ITermSession(id: f[2], name: name.isEmpty ? "-" : String(name.prefix(120)), window: windows.count, tab: tab,
                                pane: paneCount[key]!, panes: 0, current: false))
    }
    for i in out.indices {
        // Recover the window id from the ordinal to look up how many panes its tab has.
        out[i].panes = paneCount[windows[out[i].window - 1] + "/" + String(out[i].tab)] ?? 1
        out[i].current = out[i].id == current
    }
    return out
}

/// AppleScript that prints the session list in the format above.
let iTermListScript = """
tell application id "com.googlecode.iterm2"
  set sep to character id 9
  set nl to character id 10
  set out to ""
  try
    set out to "current" & sep & (unique id of current session of current tab of current window) & nl
  end try
  repeat with w in windows
    set wid to (id of w) as text
    set ti to 0
    repeat with t in tabs of w
      set ti to ti + 1
      repeat with s in sessions of t
        set out to out & wid & sep & ti & sep & (unique id of s) & sep & (name of s) & nl
      end repeat
    end repeat
  end repeat
  return out
end tell
"""

/// AppleScript that brings one session to the front. Returns nil for an unsafe id.
func iTermSelectScript(sessionID: String) -> String? {
    guard isSafeSessionID(sessionID) else { return nil }
    return """
    tell application id "com.googlecode.iterm2"
      repeat with w in windows
        repeat with t in tabs of w
          repeat with s in sessions of t
            if (unique id of s) is "\(sessionID)" then
              tell w to select
              tell t to select
              tell s to select
              activate
              return "ok"
            end if
          end repeat
        end repeat
      end repeat
      return "missing"
    end tell
    """
}

/// VoiceBridge itself, in any copy: never a target for typed text or Enter, never offered
/// by the window switcher. Its window can be in front now that it has a Dock icon.
let ownBundleID = "io.github.diegoyleowu.VoiceBridge"
func isOwnApp(bid: String, pid: Int32, ownPid: Int32) -> Bool {
    bid == ownBundleID || pid == ownPid
}
