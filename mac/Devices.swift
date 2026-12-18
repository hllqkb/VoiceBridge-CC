// Pure helpers for remembered phones and the login item. No AppKit here so they
// can be unit-tested on their own (see mac/tests/main.swift).
//
// A phone is recognised by the hardware (MAC) address its IP resolves to in the
// Mac's ARP table. That lets a phone whose stored key no longer applies (new LAN
// address, http <-> https: the key lives in the browser per address) come back
// without typing the pairing code again.
import Foundation

/// Lower-case, zero-padded "aa:bb:cc:dd:ee:ff", or nil for anything that cannot be one
/// phone's address: malformed, all zero, broadcast or multicast.
func normalizeMAC(_ raw: String) -> String? {
    let parts = raw.lowercased().split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 6 else { return nil }
    var bytes = [UInt8]()
    for p in parts {
        guard (1...2).contains(p.count), let b = UInt8(p, radix: 16) else { return nil }
        bytes.append(b)
    }
    if bytes.allSatisfy({ $0 == 0 }) || bytes[0] & 1 == 1 { return nil }   // odd first octet: multicast or broadcast
    return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
}

func isPrivateIPv4(_ ip: String) -> Bool {
    let p = ip.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
    guard p.count == 4 else { return false }
    return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
}

/// Picks the address for `ip` out of `arp -n` output, for example
/// `? (192.168.1.23) at a:b0:ab:23:c8:40 on en0 ifscope [ethernet]`.
/// Unresolved entries and the Mac's own (permanent) entries do not count.
func parseARP(_ output: String, ip: String) -> String? {
    for line in output.split(whereSeparator: { $0.isNewline }) {
        guard line.contains("(\(ip)) at ") else { continue }
        if line.contains("permanent") || line.contains("incomplete") { return nil }
        let words = line.split(separator: " ")
        guard let at = words.firstIndex(of: "at"), at + 1 < words.count else { return nil }
        return normalizeMAC(String(words[at + 1]))
    }
    return nil
}

/// Test stand-in for the ARP table: "ip=mac,ip=mac".
func parseFakeARP(_ text: String) -> [String: String] {
    var out = [String: String]()
    for pair in text.split(separator: ",") {
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { out[kv[0]] = kv[1] }
    }
    return out
}

/// A short name for the list of remembered phones, from the browser's User-Agent.
func deviceLabel(userAgent ua: String) -> String {
    if ua.contains("iPhone") { return "iPhone" }
    if ua.contains("iPad") { return "iPad" }
    if ua.contains("Android") {
        // "Android 14; Pixel 8)" names the model; recent Chrome only says "K".
        if let re = try? NSRegularExpression(pattern: "Android [0-9.]+; ([^;)]+)"),
           let m = re.firstMatch(in: ua, range: NSRange(ua.startIndex..., in: ua)),
           let r = Range(m.range(at: 1), in: ua) {
            let model = ua[r].replacingOccurrences(of: " Build/.*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if model.count > 1 { return String(model.prefix(40)) + " (Android)" }
        }
        return "Android"
    }
    if ua.contains("Macintosh") { return "Mac" }
    if ua.contains("Windows") { return "Windows" }
    if ua.contains("Linux") { return "Linux" }
    return "Phone"
}

struct KnownDevice: Equatable {
    var mac: String
    var label: String
    var firstSeen: Double
    var lastSeen: Double
    init(mac: String, label: String, firstSeen: Double, lastSeen: Double) {
        self.mac = mac; self.label = label; self.firstSeen = firstSeen; self.lastSeen = lastSeen
    }
    init?(_ d: [String: Any]) {
        guard let mac = (d["mac"] as? String).flatMap(normalizeMAC), let label = d["label"] as? String,
              let first = d["first"] as? Double, let last = d["last"] as? Double else { return nil }
        self.init(mac: mac, label: label, firstSeen: first, lastSeen: last)
    }
    var dictionary: [String: Any] { ["mac": mac, "label": label, "first": firstSeen, "last": lastSeen] }
}

let knownDeviceLimit = 20

/// Adds a phone or refreshes its last-seen time and label. Most recent first; the
/// oldest drop out beyond the limit.
func remembering(_ list: [KnownDevice], mac: String, label: String, now: Double) -> [KnownDevice] {
    var rest = list.filter { $0.mac != mac }
    let first = list.first { $0.mac == mac }?.firstSeen ?? now
    rest.insert(KnownDevice(mac: mac, label: label, firstSeen: first, lastSeen: now), at: 0)
    return Array(rest.prefix(knownDeviceLimit))
}

/// Unauthenticated lookups are limited overall, like pairing-code attempts:
/// `limit` misses within `window` seconds close the door for a while.
struct MissLimiter {
    var limit: Int
    var window: Double
    var lock: Double
    var misses = [Double]()
    var lockedUntil = 0.0
    init(limit: Int, window: Double, lock: Double) { self.limit = limit; self.window = window; self.lock = lock }
    func waitTime(now: Double) -> Double { max(0, lockedUntil - now) }
    /// Records a miss; returns true when this one triggered the lock.
    mutating func miss(now: Double) -> Bool {
        misses = misses.filter { now - $0 < window } + [now]
        guard misses.count >= limit else { return false }
        misses.removeAll(); lockedUntil = now + lock
        return true
    }
}

/// LaunchAgent used on macOS 12, where the newer login-item API does not exist.
/// It opens the app bundle quietly when the user logs in.
func launchAgentPlist(label: String, bundlePath: String) -> String {
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>Label</key>
    \t<string>\(esc(label))</string>
    \t<key>ProgramArguments</key>
    \t<array>
    \t\t<string>/usr/bin/open</string>
    \t\t<string>-g</string>
    \t\t<string>\(esc(bundlePath))</string>
    \t\t<string>--args</string>
    \t\t<string>--quiet</string>
    \t</array>
    \t<key>RunAtLoad</key>
    \t<true/>
    </dict>
    </plist>

    """
}
