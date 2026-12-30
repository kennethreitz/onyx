import Foundation

/// Obsidian’s six colored highlights: `==🟡text==` — the emoji picks the color and is not shown.
public enum HighlightColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple

    /// Leading emoji (with optional U+FE0F), CSS/`hltr-*` name, and Highlightr-aligned fill.
    public static let table: [(emoji: String, color: HighlightColor, hex: UInt32)] = [
        ("\u{1F534}", .red, 0xFF5582),     // 🔴
        ("\u{1F7E0}", .orange, 0xFFB86C),  // 🟠
        ("\u{1F7E1}", .yellow, 0xFFF3A3),  // 🟡
        ("\u{1F7E2}", .green, 0xBBFABB),   // 🟢
        ("\u{1F535}", .blue, 0xADCCFF),    // 🔵
        ("\u{1F7E3}", .purple, 0xD2B3FF),  // 🟣
    ]

    /// If `inner` starts with a color emoji, return that color and the text after it.
    public static func peel(_ inner: String) -> (color: HighlightColor, emojiLength: Int, rest: String)? {
        let ns = inner as NSString
        guard ns.length > 0 else { return nil }
        for row in table {
            let emoji = row.emoji as NSString
            guard ns.length >= emoji.length, ns.substring(to: emoji.length) == row.emoji else { continue }
            var len = emoji.length
            if ns.length > len, ns.character(at: len) == 0xFE0F { len += 1 }
            let rest = ns.substring(from: len)
            return (row.color, len, rest)
        }
        return nil
    }
}
