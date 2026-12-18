import Foundation

/// CriticMarkup in a note: proposed edits written as plain text.
///
/// `{++add++}` · `{--delete--}` · `{~~old~>new~~}` · `{==mark==}` · `{>>comment<<}`
/// A `{>>comment<<}` may sit right after another span. Code fences and frontmatter
/// are left alone. Accept and Reject rewrite the source; a comment is always removed.
public enum CriticKind: String, Sendable, Equatable {
    case addition, deletion, substitution, highlight, comment
}

public struct CriticSpan: Sendable, Equatable {
    public var kind: CriticKind
    /// The markup itself (UTF-16), not including a trailing comment.
    public var range: NSRange
    /// Trailing `{>>…<<}` right after this span, if any.
    public var commentRange: NSRange?
    public var content: String
    public var original: String?
    public var replacement: String?

    public var fullRange: NSRange {
        guard let c = commentRange else { return range }
        return NSRange(location: range.location, length: NSMaxRange(c) - range.location)
    }

}

public enum CriticMarkup {
    static let commentRe = try! NSRegularExpression(pattern: #"%%[\s\S]*?%%"#)
    static let inlineCodeRe = try! NSRegularExpression(pattern: #"`+[^`\n]*`+"#)

    /// Fast UTF-8 byte precheck: CriticMarkup always opens with {++, {--, {~~, {==, or {>>.
    @inline(__always)
    private static func mayContainCritic(_ text: String) -> Bool {
        var b0: UInt8 = 0, b1: UInt8 = 0
        for b2 in text.utf8 {
            if b0 == 0x7B && b1 == b2 && (b1 == 0x2B || b1 == 0x2D || b1 == 0x7E || b1 == 0x3D || b1 == 0x3E) {
                return true
            }
            b0 = b1; b1 = b2
        }
        return false
    }

    /// Every CriticMarkup span in document order, skipping frontmatter, comments, and code.
    public static func find(_ text: String) -> [CriticSpan] {
        find(text, frontmatter: nil, codeRanges: nil, comments: nil)
    }

    /// Overload reusing already-parsed frontmatter, fenced code ranges, and %% comments.
    public static func find(_ text: String, frontmatter preFM: Frontmatter?, codeRanges preCode: [NSRange]?, comments preComments: [NSRange]?) -> [CriticSpan] {
        guard mayContainCritic(text) else { return [] }
        let u = Array(text.utf16)
        let n = u.count
        guard n > 5 else { return [] }
        let ns = text as NSString
        let fm = preFM ?? Frontmatter.parse(text)
        let code = preCode ?? NoteParser.codeRanges(text, utf16: u)
        let fullRange = NSRange(location: 0, length: n)
        let body = NSRange(location: fm.bodyOffset, length: n - fm.bodyOffset)
        let comments: [NSRange]
        if let preComments {
            comments = preComments
        } else if NoteParser.containsASCIIPair(text, 0x25, 0x25) {
            comments = commentRe.matches(in: text, range: fullRange).map(\.range)
        } else {
            comments = []
        }
        let inlineCode: [NSRange]
        if body.length > 0 && text.utf8.contains(0x60) {
            inlineCode = inlineCodeRe.matches(in: text, range: body).map(\.range)
        } else {
            inlineCode = []
        }
        let skip = code + comments + inlineCode
        func skipped(_ r: NSRange) -> Bool {
            skip.contains { NSIntersectionRange($0, r).length > 0 }
        }

        var out: [CriticSpan] = []
        var i = fm.bodyOffset
        while i < n - 3 {
            guard u[i] == 0x7B /* { */ else { i += 1; continue }
            guard let open = opener(u, at: i) else { i += 1; continue }
            let innerStart = i + 3
            guard let closeAt = findClose(u, from: innerStart, c0: open.c0, c1: open.c1, c2: open.c2) else { i += 1; continue }
            let innerLen = closeAt - innerStart
            let fullLen = (closeAt + 3) - i
            let full = NSRange(location: i, length: fullLen)
            if skipped(full) { i += 1; continue }

            let inner = ns.substring(with: NSRange(location: innerStart, length: innerLen))
            var span: CriticSpan
            switch open.kind {
            case .substitution:
                if let arrow = inner.range(of: "~>") {
                    let old = String(inner[..<arrow.lowerBound])
                    let new = String(inner[arrow.upperBound...])
                    span = CriticSpan(kind: .substitution, range: full, commentRange: nil, content: "", original: old, replacement: new)
                } else {
                    i += 1; continue
                }
            case .addition, .deletion, .highlight, .comment:
                span = CriticSpan(kind: open.kind, range: full, commentRange: nil, content: inner, original: nil, replacement: nil)
            }

            // A comment may cling to the span just closed (highlights especially).
            if open.kind != .comment {
                let after = NSMaxRange(full)
                if after + 4 < n, let cling = parseComment(u, ns: ns, at: after), !skipped(cling.range) {
                    span.commentRange = cling.range
                    i = NSMaxRange(cling.range)
                } else {
                    i = NSMaxRange(full)
                }
            } else {
                i = NSMaxRange(full)
            }
            out.append(span)
        }
        return out
    }

    /// Accept or reject one span. The edit covers the span and any clinging comment.
    public static func resolve(_ text: String, span: CriticSpan, accept: Bool) -> TextEdit {
        let replacement: String
        switch span.kind {
        case .addition:
            replacement = accept ? span.content : ""
        case .deletion:
            replacement = accept ? "" : span.content
        case .substitution:
            replacement = accept ? (span.replacement ?? "") : (span.original ?? "")
        case .highlight:
            replacement = span.content
        case .comment:
            replacement = ""
        }
        let r = span.fullRange
        let sel = NSRange(location: r.location + (replacement as NSString).length, length: 0)
        return TextEdit(range: r, replacement: replacement, selection: sel)
    }

    /// Find the span whose full range starts at `loc` with length `len`, or whose raw equals `raw`.
    public static func span(in text: String, loc: Int, len: Int) -> CriticSpan? {
        find(text).first { $0.fullRange.location == loc && $0.fullRange.length == len }
    }

    public static func span(in text: String, raw: String, occurrence: Int = 0) -> CriticSpan? {
        guard !raw.isEmpty else { return nil }
        let ns = text as NSString
        let hits = find(text).filter { ns.substring(with: $0.fullRange) == raw }
        guard hits.indices.contains(occurrence) else { return nil }
        return hits[occurrence]
    }

    /// 0-based line index of a UTF-16 offset (for scrolling the editor/reader to a span).
    public static func lineIndex(of loc: Int, in text: String) -> Int {
        guard loc > 0 else { return 0 }
        var line = 0
        var i = 0
        for cu in text.utf16 {
            if i >= loc { break }
            if cu == 0x0A { line += 1 }
            i += 1
        }
        return line
    }

    /// Wrap the selection as CriticMarkup. Empty selection inserts an empty pair with the caret inside.
    public static func wrap(_ text: String, _ sel: NSRange, kind: CriticKind) -> TextEdit {
        switch kind {
        case .addition: return EditCommands.toggleWrap(text, sel, open: "{++", close: "++}")
        case .deletion: return EditCommands.toggleWrap(text, sel, open: "{--", close: "--}")
        case .highlight: return EditCommands.toggleWrap(text, sel, open: "{==", close: "==}")
        case .comment: return EditCommands.toggleWrap(text, sel, open: "{>>", close: "<<}")
        case .substitution:
            let ns = text as NSString
            let selected = ns.substring(with: sel)
            // Unwrap an existing `{~~old~>new~~}` when the caret or selection sits on it.
            if let hit = find(text).first(where: {
                $0.kind == .substitution && (NSLocationInRange(sel.location, $0.range) || NSIntersectionRange($0.range, sel).length > 0)
            }) {
                let keep = hit.original ?? ""
                return TextEdit(range: hit.fullRange, replacement: keep, selection: NSRange(location: hit.range.location + (keep as NSString).length, length: 0))
            }
            if sel.length == 0 {
                let ins = "{~~~>~~}"
                return TextEdit(range: sel, replacement: ins, selection: NSRange(location: sel.location + 3, length: 0))
            }
            let ins = "{~~" + selected + "~>" + selected + "~~}"
            let caret = sel.location + 3 + (selected as NSString).length + 2
            return TextEdit(range: sel, replacement: ins, selection: NSRange(location: caret, length: (selected as NSString).length))
        }
    }

    // MARK: - Scan

    private struct Open { var kind: CriticKind; var c0: UInt16; var c1: UInt16; var c2: UInt16 }

    @inline(__always)
    private static func opener(_ u: [UInt16], at i: Int) -> Open? {
        guard i + 3 < u.count else { return nil }
        let a = u[i + 1], b = u[i + 2]
        if a == 0x2B && b == 0x2B { return Open(kind: .addition, c0: 0x2B, c1: 0x2B, c2: 0x7D) }     // ++}
        if a == 0x2D && b == 0x2D { return Open(kind: .deletion, c0: 0x2D, c1: 0x2D, c2: 0x7D) }     // --}
        if a == 0x7E && b == 0x7E { return Open(kind: .substitution, c0: 0x7E, c1: 0x7E, c2: 0x7D) } // ~~}
        if a == 0x3D && b == 0x3D { return Open(kind: .highlight, c0: 0x3D, c1: 0x3D, c2: 0x7D) }    // ==}
        if a == 0x3E && b == 0x3E { return Open(kind: .comment, c0: 0x3C, c1: 0x3C, c2: 0x7D) }      // <<}
        return nil
    }

    @inline(__always)
    private static func findClose(_ u: [UInt16], from start: Int, c0: UInt16, c1: UInt16, c2: UInt16) -> Int? {
        let limit = u.count - 3
        var j = start
        while j <= limit {
            if u[j] == c0 && u[j + 1] == c1 && u[j + 2] == c2 { return j }
            j += 1
        }
        return nil
    }

    private static func parseComment(_ u: [UInt16], ns: NSString, at i: Int) -> CriticSpan? {
        guard u[i] == 0x7B, let open = opener(u, at: i), open.kind == .comment else { return nil }
        let innerStart = i + 3
        guard let closeAt = findClose(u, from: innerStart, c0: open.c0, c1: open.c1, c2: open.c2) else { return nil }
        let full = NSRange(location: i, length: (closeAt + 3) - i)
        let inner = ns.substring(with: NSRange(location: innerStart, length: closeAt - innerStart))
        return CriticSpan(kind: .comment, range: full, commentRange: nil, content: inner, original: nil, replacement: nil)
    }
}
