// Pure text-diff logic for remote editing. No AppKit here so it can be unit-tested
// on its own (see mac/tests/main.swift).

/// How to turn `old` into `new` when the caret sits at the END of `old`:
/// move left `suffix` times, press backspace `delete` times, insert `insert`,
/// then move right `suffix` times to get back to the end.
/// All counts are in Swift `Character`s (grapheme clusters), which is what one
/// arrow-key press or one backspace covers in a standard text field.
struct EditPlan: Equatable {
    var suffix: Int
    var delete: Int
    var insert: String
    var isNoop: Bool { delete == 0 && insert.isEmpty }
    /// Number of key presses the plan needs (the insert counts as one paste).
    var keyCount: Int { isNoop ? 0 : suffix * 2 + delete + (insert.isEmpty ? 0 : 1) }
}

/// "\r\n" is a single Character in Swift but two caret steps in most apps, so
/// every text is normalised to "\n" line endings before it is stored or diffed.
func normalizeNewlines(_ s: String) -> String {
    s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}

/// Minimal single-range diff: longest common prefix and suffix, replace the middle.
func editPlan(old: String, new: String) -> EditPlan {
    let a = Array(old), b = Array(new)
    var p = 0
    while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
    var s = 0
    while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
    return EditPlan(suffix: s, delete: a.count - p - s, insert: String(b[p..<(b.count - s)]))
}

/// Replays a plan on a model text field (caret starts at the end). Used by tests
/// and by the dry-run mode to show what the keystrokes would produce.
func applyPlan(_ plan: EditPlan, to old: String) -> (text: String, caretAtEnd: Bool) {
    var buf = Array(old)
    var caret = buf.count
    if plan.isNoop { return (old, true) }
    for _ in 0..<plan.suffix where caret > 0 { caret -= 1 }
    for _ in 0..<plan.delete where caret > 0 { caret -= 1; buf.remove(at: caret) }
    let ins = Array(plan.insert)
    buf.insert(contentsOf: ins, at: caret)
    caret += ins.count
    for _ in 0..<plan.suffix where caret < buf.count { caret += 1 }
    return (String(buf), caret == buf.count)
}
