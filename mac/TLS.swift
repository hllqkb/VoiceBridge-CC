// Local certificate authority and server certificate for https on the LAN.
//
// Browsers only allow screen wake lock, service workers and home-screen install
// on a secure origin, and a private IP has no public certificate. So the app
// creates its own CA once, the user installs that CA on the phone, and the app
// issues itself a short-lived certificate for whatever LAN IP it currently has.
//
// Keys are made with the system's /usr/bin/openssl and live in the app's data
// directory (0700, files 0600). Nothing here is logged except file-free facts.
import Foundation
import Security

struct LocalTLS {
    let dir: URL
    var log: (String) -> Void = { _ in }

    static let openssl = "/usr/bin/openssl"
    /// The CA may only vouch for private addresses, so a leaked CA key cannot be
    /// used to impersonate public sites to a phone that trusts it.
    static let constraints = "critical,permitted;IP:10.0.0.0/255.0.0.0,permitted;IP:172.16.0.0/255.240.0.0,permitted;IP:192.168.0.0/255.255.0.0,permitted;DNS:voicebridge.invalid"
    static let leafDays = 397          // Apple rejects server certificates valid for more than 825 days
    static let renewBefore: Double = 30 * 86400

    var caCert: URL { dir.appendingPathComponent("ca.crt") }
    var caKey: URL { dir.appendingPathComponent("ca.key") }
    var leafCert: URL { dir.appendingPathComponent("leaf.crt") }
    var leafKey: URL { dir.appendingPathComponent("leaf.key") }
    var leafInfo: URL { dir.appendingPathComponent("leaf.json") }

    @discardableResult
    private func run(_ args: [String], env: [String: String] = [:]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // umask first: private keys must never be readable by others, not even briefly.
        p.arguments = ["-c", "umask 077; exec \"$0\" \"$@\"", LocalTLS.openssl] + args
        p.currentDirectoryURL = dir
        var e = ProcessInfo.processInfo.environment
        for (k, v) in env { e[k] = v }
        p.environment = e
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        do { try p.run() } catch { log("tls: cannot start openssl: \(error.localizedDescription)"); return false }
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            log("tls: openssl \(args.first ?? "") failed: \(text.split(separator: "\n").last.map(String.init) ?? "")")
        }
        return p.terminationStatus == 0
    }
    private func write(_ name: String, _ text: String) {
        let url = dir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
    }
    private func remove(_ names: [String]) {
        for n in names { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
    }
    private static func hex(_ count: Int) -> String {
        (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Creates the CA on first use. Returns false if it does not exist and cannot be made.
    func ensureCA() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        if fm.fileExists(atPath: caCert.path), fm.fileExists(atPath: caKey.path) { return true }
        remove(["ca.crt", "ca.key", "leaf.crt", "leaf.key", "leaf.json"])
        write("ca.cnf", """
        [req]
        distinguished_name=dn
        prompt=no
        x509_extensions=v3_ca
        [dn]
        CN=VoiceBridge Local CA \(LocalTLS.hex(3))
        O=VoiceBridge
        [v3_ca]
        basicConstraints=critical,CA:TRUE,pathlen:0
        keyUsage=critical,keyCertSign,cRLSign
        subjectKeyIdentifier=hash
        nameConstraints=\(LocalTLS.constraints)

        """)
        let ok = run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3650",
                      "-keyout", "ca.key", "-out", "ca.crt", "-config", "ca.cnf"])
        remove(["ca.cnf"])
        if ok { log("tls: created local CA") } else { remove(["ca.crt", "ca.key"]) }
        return ok
    }

    /// Issues a server certificate for `ip` unless the current one still fits.
    func ensureLeaf(ip: String) -> Bool {
        let fm = FileManager.default
        if let d = try? Data(contentsOf: leafInfo),
           let info = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           info["ip"] as? String == ip,
           let expires = info["expires"] as? Double,
           expires - Date().timeIntervalSince1970 > LocalTLS.renewBefore,
           fm.fileExists(atPath: leafCert.path), fm.fileExists(atPath: leafKey.path) { return true }
        remove(["leaf.crt", "leaf.key", "leaf.json"])
        write("leaf.cnf", """
        [req]
        distinguished_name=dn
        prompt=no
        [dn]
        CN=VoiceBridge \(ip)
        O=VoiceBridge
        [v3_leaf]
        basicConstraints=critical,CA:FALSE
        keyUsage=critical,digitalSignature,keyEncipherment
        extendedKeyUsage=serverAuth
        subjectAltName=IP:\(ip)
        authorityKeyIdentifier=keyid

        """)
        defer { remove(["leaf.cnf", "leaf.csr"]) }
        guard run(["req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256", "-keyout", "leaf.key", "-out", "leaf.csr", "-config", "leaf.cnf"]),
              run(["x509", "-req", "-in", "leaf.csr", "-CA", "ca.crt", "-CAkey", "ca.key", "-set_serial", "0x" + LocalTLS.hex(12),
                   "-out", "leaf.crt", "-days", String(LocalTLS.leafDays), "-sha256", "-extfile", "leaf.cnf", "-extensions", "v3_leaf"]) else {
            remove(["leaf.crt", "leaf.key"])
            return false
        }
        let expires = Date().timeIntervalSince1970 + Double(LocalTLS.leafDays) * 86400
        if let d = try? JSONSerialization.data(withJSONObject: ["ip": ip, "expires": expires]) {
            fm.createFile(atPath: leafInfo.path, contents: d, attributes: [.posixPermissions: 0o600])
        }
        log("tls: issued server certificate for \(ip), valid \(LocalTLS.leafDays) days")
        return true
    }

    /// The CA certificate in DER form, for the phone to download and install.
    func caDER() -> Data? {
        guard let pem = try? String(contentsOf: caCert, encoding: .utf8) else { return nil }
        let body = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body)
    }

    /// Loads the server identity into memory only; nothing is added to a keychain.
    func identity(ip: String) -> SecIdentity? {
        guard #available(macOS 15.0, *) else { log("tls: https needs macOS 15 or later"); return nil }
        guard ensureCA(), ensureLeaf(ip: ip) else { return nil }
        // SecPKCS12Import wants a PKCS#12 file; it exists for a moment with a one-time password.
        let pass = LocalTLS.hex(16)
        defer { remove(["leaf.p12"]) }
        guard run(["pkcs12", "-export", "-inkey", "leaf.key", "-in", "leaf.crt", "-out", "leaf.p12", "-name", "VoiceBridge", "-passout", "env:VB_P12"], env: ["VB_P12": pass]),
              let p12 = try? Data(contentsOf: dir.appendingPathComponent("leaf.p12")) else { return nil }
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: pass, kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let any = first[kSecImportItemIdentity as String] else {
            log("tls: could not load identity, status \(status)")
            return nil
        }
        return (any as! SecIdentity)
    }

    /// Checks the way a client would: does the server certificate chain to our CA for this IP?
    func selfCheck(ip: String) -> Bool {
        func cert(_ url: URL) -> SecCertificate? {
            guard let pem = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let body = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
            return Data(base64Encoded: body).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        }
        guard let ca = cert(caCert), let leaf = cert(leafCert) else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates([leaf] as CFArray, SecPolicyCreateSSL(true, ip as CFString), &trust) == errSecSuccess, let trust else { return false }
        SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        let ok = SecTrustEvaluateWithError(trust, &error)
        if !ok { log("tls: self-check failed: \(error.map { CFErrorCopyDescription($0) as String } ?? "unknown")") }
        return ok
    }
}
