// Pure decisions for the Mac window: what the compact bar says, when the
// window collapses by itself, and whether a saved position is still usable.
// No AppKit here so it can be unit-tested on its own (see mac/tests/main.swift).
import Foundation
import CoreGraphics

enum Tone: Equatable { case ok, idle, warn }

/// One line of status for the compact bar: a string key, its English fallback, the dot colour.
struct CompactStatus: Equatable {
    var key: String
    var fallback: String
    var tone: Tone
}

/// The most important thing to know at a glance, in this order: no network,
/// still starting, auto-paste missing, then how many phones are connected.
func compactStatus(hasLan: Bool, serving: Bool, trusted: Bool, phones: Int) -> CompactStatus {
    if !hasLan { return CompactStatus(key: "no_lan", fallback: "Connect to Wi-Fi first", tone: .warn) }
    if !serving { return CompactStatus(key: "starting", fallback: "Starting, please wait…", tone: .warn) }
    if !trusted { return CompactStatus(key: "compact_no_ax", fallback: "Auto-paste is off", tone: .warn) }
    if phones > 1 { return CompactStatus(key: "compact_phones", fallback: "{n} phones connected", tone: .ok) }
    if phones == 1 { return CompactStatus(key: "compact_phone", fallback: "Phone connected", tone: .ok) }
    return CompactStatus(key: "compact_waiting", fallback: "Waiting for a phone", tone: .idle)
}

/// Collapse on its own only right after a phone pairs: the full window was opened
/// while no phone was connected (`armed`), and the first phone has just arrived.
/// A window the user expanded with a phone already connected stays as it is.
func shouldAutoCollapse(enabled: Bool, armed: Bool, visible: Bool, compact: Bool, phonesBefore: Int, phonesAfter: Int) -> Bool {
    enabled && armed && visible && !compact && phonesBefore == 0 && phonesAfter > 0
}

/// A saved top-left corner is reused only if the window's title strip would
/// still be on a screen (screens change: an external display may be gone).
/// Coordinates are Cocoa screen coordinates (origin bottom-left, y up).
func usableTopLeft(_ saved: CGPoint?, size: CGSize, screens: [CGRect]) -> CGPoint? {
    guard let saved else { return nil }
    let strip = CGRect(x: saved.x, y: saved.y - min(28, size.height), width: size.width, height: min(28, size.height))
    for s in screens {
        let hit = s.intersection(strip)
        if !hit.isNull, hit.width >= 60, hit.height >= 10 { return saved }
    }
    return nil
}
