// Tests for TLS.swift (local CA and server certificate).
// Run: swiftc mac/TLS.swift mac/tests/tls/main.swift -o /tmp/vb-tls-tests && /tmp/vb-tls-tests
import Foundation

var passed = 0, failures = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passed += 1; print("ok   \(name)") } else { failures += 1; print("FAIL \(name)") }
}
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vb-tls-test-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: dir) }
var lines = [String]()
var tls = LocalTLS(dir: dir)
tls.log = { lines.append($0) }
func mode(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1 }
func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }

check("identity for a private IP", tls.identity(ip: "192.168.1.20") != nil)
check("chain verifies for that IP", tls.selfCheck(ip: "192.168.1.20"))
check("chain does not verify for another IP", !tls.selfCheck(ip: "192.168.1.21"))
check("directory is 0700", mode(dir) == 0o700)
check("CA key is 0600", mode(tls.caKey) == 0o600)
check("server key is 0600", mode(tls.leafKey) == 0o600)
check("no PKCS#12 or request files left behind", ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() == ["ca.crt", "ca.key", "leaf.crt", "leaf.json", "leaf.key"])
check("CA certificate is served as DER", (tls.caDER()?.first ?? 0) == 0x30)
let ca = bytes(tls.caCert), leaf = bytes(tls.leafCert)
check("same IP again reuses CA and certificate", tls.identity(ip: "192.168.1.20") != nil && bytes(tls.caCert) == ca && bytes(tls.leafCert) == leaf)
check("new IP issues a new certificate under the same CA", tls.identity(ip: "10.0.0.5") != nil && bytes(tls.caCert) == ca && bytes(tls.leafCert) != leaf && tls.selfCheck(ip: "10.0.0.5"))
check("old IP no longer verifies", !tls.selfCheck(ip: "192.168.1.20"))
// The CA is name-constrained to private ranges: a certificate for a public address must not be trusted.
check("public IP certificate is rejected by the name constraints", tls.identity(ip: "8.8.8.8") != nil && !tls.selfCheck(ip: "8.8.8.8"))
check("log never contains key material", !lines.joined().contains("BEGIN") && !lines.joined().contains("PRIVATE"))
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
