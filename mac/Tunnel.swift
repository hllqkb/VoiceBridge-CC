// Public access through a Cloudflare Tunnel: the checks for the loopback-only public
// listeners and the supervisor for the cloudflared child process. Foundation only, so
// all of it can be unit-tested on its own (see mac/tests/main.swift).
//
// cloudflared terminates TLS at Cloudflare and forwards to 127.0.0.1, so the public
// listeners never see the LAN and never speak TLS themselves. Over the internet only the
// long key from the QR code authenticates: the 6-digit code and the ARP lookup are LAN-only.
import Foundation

/// Lower-case host name as typed into `defaults write ... publicHost`, or nil when it is not
/// a plain DNS name (a scheme, port, path or anything else would never match a Host header).
func normalizePublicHost(_ raw: String) -> String? {
    let h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard h.count >= 3, h.count <= 253, h.contains("."), !h.hasPrefix("."), !h.hasSuffix("."), !h.contains("..") else { return nil }
    let ok = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
    guard h.allSatisfy({ ok.contains($0) }) else { return nil }
    for label in h.split(separator: ".") where label.hasPrefix("-") || label.hasSuffix("-") || label.count > 63 { return nil }
    return h
}

/// The Host header on the public listener must name the public host exactly: no port
/// (cloudflared forwards the name the phone asked for), compared case-insensitively.
func publicHostMatches(_ header: String?, host: String) -> Bool {
    guard let header, !host.isEmpty else { return false }
    return header.trimmingCharacters(in: .whitespaces).lowercased() == host.lowercased()
}

/// An Origin on the public listener must be the public page itself. Plain http is only
/// accepted for the dry-run, where a local test proxy stands in for Cloudflare's https.
/// `required`: a missing Origin is refused too (the WebSocket handshake from a browser always has one).
func publicOriginAllowed(_ origin: String?, host: String, allowHTTP: Bool, required: Bool) -> Bool {
    guard let origin else { return !required }
    let o = origin.lowercased(), h = host.lowercased()
    if h.isEmpty { return false }
    return o == "https://" + h || (allowHTTP && o == "http://" + h)
}

/// Where cloudflared reads its settings: written by mac/tunnel-setup.sh.
func tunnelConfigURL(dataDir: URL) -> URL { dataDir.appendingPathComponent("tunnel.yml") }

/// First executable `name` in the fixed Homebrew places, then in PATH. Apps opened from
/// Finder get a minimal PATH, so the Homebrew places come first.
func findExecutable(_ name: String, path: String?, isExecutable: (String) -> Bool) -> String? {
    let dirs = ["/opt/homebrew/bin", "/usr/local/bin"] + (path ?? "").split(separator: ":").map(String.init)
    for d in dirs where !d.isEmpty {
        let p = (d as NSString).appendingPathComponent(name)
        if isExecutable(p) { return p }
    }
    return nil
}

/// A pid left in the pid file is only ours to stop if that process is still cloudflared
/// running with our config file: pids are reused, and the user may run other tunnels.
func isOurTunnelCommand(_ command: String, configPath: String) -> Bool {
    let words = command.split(separator: " ")
    guard let exe = words.first, exe == "cloudflared" || exe.hasSuffix("/cloudflared") else { return false }
    return command.contains("--config " + configPath + " ") || command.hasSuffix("--config " + configPath)
}

/// What cloudflared's log says about its connections to the edge. It keeps several at once;
/// one registered connection is enough for the hostname to answer.
struct TunnelLog: Equatable {
    var connections = 0
    var connected: Bool { connections > 0 }
    /// Returns true when the line changed the connected state.
    mutating func read(_ line: String) -> Bool {
        let was = connected
        if line.contains("Unregistered tunnel connection") { connections = max(0, connections - 1) }
        else if line.contains("Registered tunnel connection") { connections += 1 }
        return was != connected
    }
}

/// Wait before starting cloudflared again after it exited: 2 s, doubling up to 60 s.
func tunnelBackoff(_ previous: Double?) -> Double { min(60, max(2, (previous ?? 1) * 2)) }

/// What the window and the menu say about public access.
enum PublicStatus: Equatable {
    case off            // set up, switched off
    case unset          // no host name, no tunnel.yml or no cloudflared (off or on)
    case connecting     // on, cloudflared started, no edge connection yet
    case live           // on and reachable at https://<host>/
}
func publicStatus(on: Bool, host: String?, configFound: Bool, binaryFound: Bool, connected: Bool) -> PublicStatus {
    let ready = host != nil && configFound && binaryFound
    if !ready { return .unset }
    if !on { return .off }
    return connected ? .live : .connecting
}

/// At most one line per `every` seconds; the lines in between are counted, not lost.
struct LogThrottle {
    var every: Double
    var last = -Double.infinity
    var skipped = 0
    init(every: Double) { self.every = every }
    /// The number of lines skipped since the previous one when this one may be written, else nil.
    mutating func allow(now: Double) -> Int? {
        guard now - last >= every else { skipped += 1; return nil }
        let n = skipped
        last = now; skipped = 0
        return n
    }
}

/// Runs `cloudflared tunnel run` as a child process for as long as it is wanted, restarts it
/// when it exits, and reports whether the tunnel is connected. Main queue only.
final class TunnelRunner {
    enum State: Equatable { case stopped, noBinary, noConfig, starting, connected, waiting }
    let configURL: URL
    let pidURL: URL
    var log: (String) -> Void = { _ in }
    var changed: (State) -> Void = { _ in }
    /// Overridable for tests: where cloudflared is, if anywhere.
    var locate: () -> String? = { findExecutable("cloudflared", path: ProcessInfo.processInfo.environment["PATH"], isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }) }
    private(set) var state = State.stopped { didSet { if state != oldValue { changed(state) } } }
    private var process: Process?
    private var wanted = false
    private var backoff: Double?
    private var retry: DispatchWorkItem?
    private var tunnelLog = TunnelLog()
    private var partial = ""
    init(configURL: URL, pidURL: URL) { self.configURL = configURL; self.pidURL = pidURL }

    var arguments: [String] {
        // A short grace period: on SIGTERM cloudflared otherwise waits up to 30 s for open
        // requests, and the phone's WebSocket is always open.
        ["tunnel", "--no-autoupdate", "--grace-period", "1s", "--config", configURL.path, "run"]
    }
    func start() {
        wanted = true
        guard process == nil, retry == nil else { return }
        launch()
    }
    private func launch() {
        retry = nil
        guard wanted else { return }
        // Not set up yet: said once, then checked again quietly (the app polls while it waits).
        guard let exe = locate() else { if state != .noBinary { log("tunnel: cloudflared not found") }; state = .noBinary; return }
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            if state != .noConfig { log("tunnel: \(configURL.path) missing, run mac/tunnel-setup.sh") }
            state = .noConfig; return
        }
        stopStale()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.output(text, from: p) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            DispatchQueue.main.async { self?.exited(proc, code: code) }
        }
        tunnelLog = TunnelLog(); partial = ""
        do { try p.run() } catch {
            log("tunnel: could not start cloudflared (\(error.localizedDescription))")
            out.fileHandleForReading.readabilityHandler = nil
            scheduleRetry(); return
        }
        process = p
        state = .starting
        try? FileManager.default.createDirectory(at: pidURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "\(p.processIdentifier)\n".write(to: pidURL, atomically: true, encoding: .utf8)
        log("tunnel: started cloudflared pid=\(p.processIdentifier)")
    }
    private func output(_ text: String, from p: Process) {
        guard p === process else { return }
        partial += text
        var lines = partial.components(separatedBy: "\n")
        partial = lines.removeLast()
        if partial.count > 4096 { partial = "" }
        for line in lines where tunnelLog.read(line) {
            state = tunnelLog.connected ? .connected : .starting
            log("tunnel: \(tunnelLog.connected ? "connected" : "lost every edge connection")")
            if tunnelLog.connected { backoff = nil }
        }
    }
    private func exited(_ p: Process, code: Int32) {
        guard p === process else { return }
        process = nil
        try? FileManager.default.removeItem(at: pidURL)
        log("tunnel: cloudflared exited status=\(code)")
        if wanted { scheduleRetry() } else { state = .stopped }
    }
    private func scheduleRetry() {
        let wait = tunnelBackoff(backoff)
        backoff = wait
        state = .waiting
        log("tunnel: starting cloudflared again in \(Int(wait))s")
        let work = DispatchWorkItem { [weak self] in self?.launch() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }
    /// Stops cloudflared. `quitting`: the app is about to exit, so do not wait for it.
    func stop(quitting: Bool = false) {
        wanted = false
        retry?.cancel(); retry = nil; backoff = nil
        if let p = process {
            let pid = p.processIdentifier
            process = nil
            if p.isRunning {
                kill(pid, SIGTERM)
                // A second SIGTERM makes cloudflared skip its grace period.
                if quitting { usleep(100_000); kill(pid, SIGTERM) }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(pid, SIGKILL) } } }
            }
            log("tunnel: stopped cloudflared pid=\(pid)")
        }
        try? FileManager.default.removeItem(at: pidURL)
        state = .stopped
    }
    /// A copy of the app that crashed leaves its cloudflared running: stop that one, but only if
    /// the pid still belongs to cloudflared with our config. Never by name.
    func stopStale() {
        guard let text = try? String(contentsOf: pidURL, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              pid != process?.processIdentifier else { return }
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "command=", "-p", "\(pid)"]
        let out = Pipe()
        ps.standardOutput = out; ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return }
        let command = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        ps.waitUntilExit()
        if isOurTunnelCommand(command, configPath: configURL.path) {
            kill(pid, SIGTERM); usleep(100_000); kill(pid, SIGTERM)
            log("tunnel: stopped a stale cloudflared pid=\(pid) left by an earlier copy")
        }
        try? FileManager.default.removeItem(at: pidURL)
    }
}
