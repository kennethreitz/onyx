import AppKit
import OnyxCore

/// Source-mode styling in the spirit of Reitz Mono: one honest monospace,
/// heading sizes from the LaTeX scale, syntax kept visible but faint.
struct MarkdownHighlighter {
    static let wiki = try! NSRegularExpression(pattern: #"(!?\[\[)([^\[\]\n]+?)(\]\])"#)
    static let mdLink = try! NSRegularExpression(pattern: #"(!?\[)([^\]\n]*)(\]\()([^)\n]*)(\))"#)
    static let bold = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italic = try! NSRegularExpression(pattern: #"(?<![\*\w])(\*|_)(?=[^\s\*])(.+?)(?<=[^\s\*])\1(?![\*\w])"#)
    static let highlight = try! NSRegularExpression(pattern: #"(==)(?=\S)(.+?)(?<=\S)(==)"#)
    static let mark = try! NSRegularExpression(pattern: #"<mark class=\"hltr-(\w+)\">(.+?)</mark>"#)
    static let code = try! NSRegularExpression(pattern: #"(`+)([^`\n]|[^`\n][^\n]*?[^`\n])\1"#)
    static let tag = TagScanner.inlineRegex   // the same #tags the index sees (Unicode, nested)
    static let comment = try! NSRegularExpression(pattern: #"%%[\s\S]*?%%"#)
    static let strike = try! NSRegularExpression(pattern: #"(~~)(.+?)(~~)"#)
    static let url = try! NSRegularExpression(pattern: #"https?://[^\s)>\]]+"#)
    static let footnote = try! NSRegularExpression(pattern: #"\[\^[^\]]+\]"#)

    var lineHeight: CGFloat { (Theme.editorBodySize * Theme.editorLineHeight).rounded() }

    func baseParagraph(indent: CGFloat = 0) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        p.headIndent = indent
        return p
    }

    /// Width of a list item's source prefix as the editor draws it: each tab advances to the
    /// next tab stop (28 pt by default in TextKit), every other character by its own glyph
    /// width plus the editor's kerning. Wrapped continuation lines hang at this offset, so
    /// they line up under the item's text at any nesting depth, with tabs or spaces.
    static func prefixWidth(_ prefix: String, font: NSFont, kern: CGFloat, paragraph: NSParagraphStyle) -> CGFloat {
        var interval = paragraph.defaultTabInterval
        if interval <= 0 { interval = paragraph.tabStops.first?.location ?? 28 }
        if interval <= 0 { interval = 28 }
        var x: CGFloat = 0
        for ch in prefix {
            if ch == "\t" { x = ((x / interval).rounded(.down) + 1) * interval; continue }
            x += (String(ch) as NSString).size(withAttributes: [.font: font]).width + kern
        }
        return max(0, x)
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: Theme.editorFont(), .foregroundColor: Theme.ink, .paragraphStyle: baseParagraph(),
         .kern: Theme.editorKern, .ligature: 0, .baselineOffset: (lineHeight - Theme.editorBodySize * 1.3) / 2]
    }

    /// What `InlineFields` leaves out (inline code, %% and <!-- --> comments, scanned together,
    /// so a backtick can swallow a %%): part of the shape, since it decides which field keys get styled.
    static let fieldExclusions = try! NSRegularExpression(pattern: #"`+[^`\n]*`+|%%[\s\S]*?%%|<!--[\s\S]*?-->"#)

    /// The parts of a note whose styling reaches past the line they start on: where the
    /// frontmatter ends, fenced code, and %% / <!-- --> comments.
    struct Shape: Equatable {
        var body: Int
        var spans: [NSRange]

        /// This shape carried through an edit, if none of its edges fell inside the replaced text.
        func shifted(by e: Edit) -> Shape? {
            let start = e.range.location, oldEnd = NSMaxRange(e.range) - e.delta
            func map(_ x: Int) -> Int? { x <= start ? x : (x >= oldEnd ? x + e.delta : nil) }
            guard let b = map(body) else { return nil }
            var out: [NSRange] = []
            for r in spans {
                guard let a = map(r.location), let z = map(NSMaxRange(r)) else { return nil }
                out.append(NSRange(location: a, length: z - a))
            }
            return Shape(body: b, spans: out)
        }
    }
    /// One text change: the new text's range and the change in length.
    struct Edit { var range: NSRange; var delta: Int }
    /// An edit that leaves the `Shape` alone restyles only the lines around it, whatever the
    /// note's length, so styling and layout stay proportional to the edited lines.

    @discardableResult
    func apply(to ts: NSTextStorage, edit: Edit? = nil, previous: Shape? = nil, editText: EditText? = nil) -> Shape {
        // Style a copy, then write back only the attribute runs that actually changed.
        // Resetting a line to the base attributes and re-adding the same ones looks like no
        // change, but TextKit still treats it as an attribute edit and lays out everything
        // from that line to the end of the note. Most keystrokes don't change any styling,
        // so writing back only real differences keeps layout to the edited characters.
        // NSTextStorage's copy fixes font attributes across the whole note. A mutable
        // attributed string copy does not, and styling only needs the attributes.
        let styled = NSMutableAttributedString(attributedString: ts)
        let result = restyle(styled, edit: edit, previous: previous, editText: editText)
        Self.writeDifferences(from: styled, to: ts, in: result.region)
        return result.shape
    }

    /// Copy attribute runs of `region` from `src` to `dst` wherever they differ.
    static func writeDifferences(from src: NSAttributedString, to dst: NSTextStorage, in region: NSRange) {
        let end = min(NSMaxRange(region), min(src.length, dst.length))
        var i = min(region.location, end)
        var began = false
        while i < end {
            var sr = NSRange(), dr = NSRange()
            // NSTextStorage.attributes(at:) can be far slower than the same read through
            // NSAttributedString, especially on a long note.
            let sa = (src as NSAttributedString).attributes(at: i, effectiveRange: &sr)
            let da = (dst as NSAttributedString).attributes(at: i, effectiveRange: &dr)
            let runEnd = min(end, NSMaxRange(sr), NSMaxRange(dr))
            guard runEnd > i else { break }
            if !(sa as NSDictionary).isEqual(to: da) {
                if !began { dst.beginEditing(); began = true }
                dst.setAttributes(sa, range: NSRange(location: i, length: runEnd - i))
            }
            i = runEnd
        }
        if began { dst.endEditing() }
    }

    /// Last whole-note scan, reused when an edit cannot change any block structure.
    private final class ScanBox {
        var scan: Scan?
    }
    private let scanBox = ScanBox()

    struct Scan {
        var body: Int
        var codeBlocks: [NSRange]
        var comments: [NSRange]
        var footnotes: [NSRange]
        var criticSpans: [CriticSpan]
        var exclusions: [NSRange]
        var shape: Shape
    }

    /// The text an edit removed and the text it inserted, when the editor saw them.
    struct EditText {
        var replaced: String
        var replacement: String
    }


    private func scanAll(_ s: String, ns: NSString, full: NSRange) -> Scan {
        let fm = Frontmatter.parse(s)
        let codeBlocks = NoteParser.codeRanges(s)
        let comments = Self.comment.matches(in: s, range: full).map(\.range)
        func skip(_ r: NSRange) -> Bool {
            r.location < fm.bodyOffset || codeBlocks.contains { NSIntersectionRange($0, r).length > 0 || NSLocationInRange(r.location, $0) }
        }
        let body = NSRange(location: fm.bodyOffset, length: ns.length - fm.bodyOffset)
        let footnotes = Self.footnote.matches(in: s, range: body).map(\.range).filter { !skip($0) }
        let criticSpans = CriticMarkup.find(s, frontmatter: fm, codeRanges: codeBlocks, comments: comments)
        let multilineCritic = criticSpans.map(\.fullRange).filter {
            ns.range(of: "\n", options: [], range: $0).location != NSNotFound
        }
        let exclusions = Self.fieldExclusions.matches(in: s, range: full).map(\.range)
        let shape = Shape(body: fm.bodyOffset, spans: codeBlocks + comments + footnotes + multilineCritic + exclusions)
        return Scan(body: fm.bodyOffset, codeBlocks: codeBlocks, comments: comments, footnotes: footnotes, criticSpans: criticSpans, exclusions: exclusions, shape: shape)
    }

    /// Characters that can open, close, or break a block the shape tracks, plus line breaks.
    private static func isShapeSyntax(_ c: unichar) -> Bool {
        switch c {
        case 0x60, 0x7E, 0x25, 0x3C, 0x3E, 0x21, 0x5B, 0x5D, 0x5E, 0x7B, 0x7D, 0x5C,
             0x2B, 0x2D, 0x3D, 0x0A, 0x0D, 0x85, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }

    private static func containsShapeSyntax(_ text: String) -> Bool {
        let ns = text as NSString
        for i in 0..<ns.length where isShapeSyntax(ns.character(at: i)) { return true }
        return false
    }

    /// Plus, minus, and equals only form CriticMarkup delimiters next to a brace. Alone, as in a
    /// table separator or a hyphen, they do not change the shape.
    private static func isCriticMark(_ c: unichar) -> Bool { c == 0x2B || c == 0x2D || c == 0x3D }

    private static func braceNear(_ ns: NSString, _ i: Int) -> Bool {
        let lo = max(0, i - 3), hi = min(ns.length, i + 4)
        for j in lo..<hi {
            let c = ns.character(at: j)
            if c == 0x7B || c == 0x7D { return true }
        }
        return false
    }

    private static func windowHasShapeSyntax(_ ns: NSString, from: Int, to: Int) -> Bool {
        for i in from..<to {
            let c = ns.character(at: i)
            if isCriticMark(c) {
                if braceNear(ns, i) { return true }
                continue
            }
            if isShapeSyntax(c) { return true }
        }
        return false
    }

    /// Shift a range through an insertion or deletion that does not overlap either edge.
    /// An insertion exactly at the start moves the start; an insertion exactly at the end does not.
    private static func shift(_ r: NSRange, edit e: Edit) -> NSRange? {
        let start = e.range.location
        let oldLen = e.range.length - e.delta
        let oldEnd = start + oldLen
        func mapStart(_ x: Int) -> Int? {
            if oldLen == 0 { return x < start ? x : x + e.delta }          // insertion: at the start moves right
            if x <= start { return x }
            if x >= oldEnd { return x + e.delta }
            return nil
        }
        func mapEnd(_ x: Int) -> Int? {
            if oldLen == 0 { return x <= start ? x : x + e.delta }         // insertion: at the end stays
            if x <= start { return x }
            if x >= oldEnd { return x + e.delta }
            return nil
        }
        guard let a = mapStart(r.location), let b = mapEnd(NSMaxRange(r)), b >= a else { return nil }
        return NSRange(location: a, length: b - a)
    }

    /// Reuse the previous scan when this edit cannot change frontmatter, fences, comments,
    /// footnotes, multiline CriticMarkup, or field exclusions. Otherwise return nil and rescan.
    private func reuseScan(ns: NSString, edit: Edit?, previous: Shape?, editText: EditText?) -> Scan? {
        guard let e = edit, let previous, let editText, let cached = scanBox.scan, cached.shape == previous else {
            return nil
        }
        let oldLen = e.range.length - e.delta
        let newLen = e.range.length
        guard oldLen == 0 || newLen == 0 else { return nil }
        guard oldLen >= 0, e.range.location >= 0, NSMaxRange(e.range) <= ns.length else { return nil }
        guard (editText.replaced as NSString).length == oldLen, (editText.replacement as NSString).length == newLen else { return nil }
        let edited = editText.replaced + editText.replacement
        let editedNS = edited as NSString
        var editedSyntax = false
        for i in 0..<editedNS.length {
            let c = editedNS.character(at: i)
            if Self.isCriticMark(c) { continue }
            if Self.isShapeSyntax(c) { editedSyntax = true; break }
        }
        if editedSyntax { return nil }
        let loc = e.range.location
        if loc < cached.body { return nil }
        // Line-leading edits can create or destroy a fence, which is recognized only near the start of a line.
        let line = ns.lineRange(for: NSRange(location: min(loc, ns.length), length: 0))
        if loc - line.location < 4 { return nil }
        if cached.body > 0 && loc <= cached.body { return nil }
        let windowStart = max(0, loc - 4)
        let windowEnd = min(ns.length, loc + newLen + 4)
        if Self.windowHasShapeSyntax(ns, from: windowStart, to: windowEnd) { return nil }

        var code: [NSRange] = []
        for r in cached.codeBlocks {
            guard let m = Self.shift(r, edit: e) else { return nil }
            code.append(m)
        }
        var comments: [NSRange] = []
        for r in cached.comments {
            guard let m = Self.shift(r, edit: e) else { return nil }
            comments.append(m)
        }
        var footnotes: [NSRange] = []
        for r in cached.footnotes {
            guard let m = Self.shift(r, edit: e) else { return nil }
            footnotes.append(m)
        }
        var exclusions: [NSRange] = []
        for r in cached.exclusions {
            guard let m = Self.shift(r, edit: e) else { return nil }
            exclusions.append(m)
        }
        var critics: [CriticSpan] = []
        for var span in cached.criticSpans {
            guard let m = Self.shift(span.range, edit: e) else { return nil }
            span.range = m
            if let c = span.commentRange {
                guard let mc = Self.shift(c, edit: e) else { return nil }
                span.commentRange = mc
            }
            critics.append(span)
        }
        let multiline = critics.map(\.fullRange).filter {
            ns.range(of: "\n", options: [], range: $0).location != NSNotFound
        }
        let shape = Shape(body: cached.body, spans: code + comments + footnotes + multiline + exclusions)
        // The existing partial-restyle check compares the shifted previous shape with the new one.
        // Keep that check meaningful: if the corrected shift disagrees with the old shift rule, rescan.
        guard previous.shifted(by: e) == shape else { return nil }
        return Scan(body: cached.body, codeBlocks: code, comments: comments, footnotes: footnotes, criticSpans: critics, exclusions: exclusions, shape: shape)
    }

    private func restyle(_ ts: NSMutableAttributedString, edit: Edit?, previous: Shape?, editText: EditText?) -> (shape: Shape, region: NSRange) {
        let s = ts.string
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let scan: Scan
        if let reused = reuseScan(ns: ns, edit: edit, previous: previous, editText: editText) {
            scan = reused
        } else {
            scan = scanAll(s, ns: ns, full: full)
        }
        scanBox.scan = scan
        let fmBody = scan.body
        let codeBlocks = scan.codeBlocks
        let comments = scan.comments
        let footnotes = scan.footnotes
        let criticSpans = scan.criticSpans
        func skip(_ r: NSRange) -> Bool {
            r.location < fmBody || codeBlocks.contains { NSIntersectionRange($0, r).length > 0 || NSLocationInRange(r.location, $0) }
        }
        let shape = scan.shape
        var region = full
        if let e = edit, let previous, e.range.location > fmBody,
           NSMaxRange(e.range) <= ns.length, previous.shifted(by: e) == shape {
            let lines = ns.lineRange(for: e.range)
            let before = lines.location > 0 ? ns.lineRange(for: NSRange(location: lines.location - 1, length: 0)).location : 0
            let after = NSMaxRange(lines) < ns.length ? NSMaxRange(ns.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))) : ns.length
            region = NSRange(location: before, length: after - before)
        }
        func clip(_ r: NSRange) -> NSRange? {
            let i = NSIntersectionRange(r, region)
            return i.length > 0 ? i : nil
        }
        ts.beginEditing()
        ts.setAttributes(baseAttributes, range: region)
        if fmBody > 0, let r = clip(NSRange(location: 0, length: fmBody)) {
            ts.addAttributes([.foregroundColor: Theme.faint], range: r)
        }
        for r in codeBlocks { if let r = clip(r) { ts.addAttributes([.font: Theme.editorMonoFont(), .foregroundColor: Theme.muted, .backgroundColor: Theme.paperAlt], range: r) } }

        for f in InlineFields.parse(s, lines: region, bodyOffset: fmBody, codeRanges: codeBlocks) where !f.isFrontmatter {
            let r = NSRange(location: f.keyRange.location, length: f.keyRange.length + 2)
            ts.addAttributes([.foregroundColor: Theme.muted, .backgroundColor: Theme.paperAlt], range: r)
        }

        // Line-level: headings, quotes, lists, rules, tasks
        var loc = max(fmBody, region.location)
        while loc < NSMaxRange(region) {
            let lr = ns.lineRange(for: NSRange(location: loc, length: 0))
            defer { loc = NSMaxRange(lr) }
            if lr.length == 0 { break }
            if skip(NSRange(location: lr.location, length: 0)) { continue }
            let line = ns.substring(with: lr)
            if line.hasPrefix("#") {
                var level = 0
                for ch in line { if ch == "#" { level += 1 } else { break } }
                if level <= 6, line.dropFirst(level).hasPrefix(" ") {
                    let scale: [CGFloat] = [1.44, 1.2, 1.1, 1, 1, 1]
                    let size = (Theme.editorBodySize * scale[level - 1]).rounded()
                    let p = baseParagraph(); p.minimumLineHeight = max(lineHeight, size * 1.6); p.maximumLineHeight = p.minimumLineHeight
                    if level <= 2 { p.paragraphSpacingBefore = lineHeight * 0.35 }
                    ts.addAttributes([.font: Theme.editorFont(size, bold: true), .paragraphStyle: p], range: lr)
                    ts.addAttributes([.foregroundColor: Theme.faint], range: NSRange(location: lr.location, length: level))
                    continue
                }
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(">") {
                ts.addAttributes([.foregroundColor: Theme.muted], range: lr)
                if let gt = line.firstIndex(of: ">") {
                    let off = line.utf16.distance(from: line.utf16.startIndex, to: gt.samePosition(in: line.utf16)!)
                    ts.addAttributes([.foregroundColor: Theme.faint], range: NSRange(location: lr.location + off, length: 1))
                }
                if let c = trimmed.range(of: #"^>\s*\[![\w-]+\][+-]?"#, options: .regularExpression) {
                    let len = trimmed.utf16.distance(from: c.lowerBound, to: c.upperBound)
                    let start = line.utf16.count - line.drop(while: { $0 == " " }).utf16.count
                    ts.addAttributes([.font: Theme.editorFont(bold: true), .foregroundColor: Theme.ink], range: NSRange(location: lr.location + start, length: len))
                }
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { ts.addAttributes([.foregroundColor: Theme.faint], range: lr) }
            if let prefix = ListHangingIndent.prefix(of: line) {
                let len = prefix.utf16.count
                ts.addAttributes([.foregroundColor: Theme.faint], range: NSRange(location: lr.location, length: len))
                // hanging indent for wrapped list lines
                let base = baseParagraph()
                let p = baseParagraph(indent: Self.prefixWidth(prefix, font: Theme.editorFont(), kern: Theme.editorKern, paragraph: base))
                ts.addAttributes([.paragraphStyle: p], range: lr)
                // A checked task's text is faint, an open box muted (as before; the prefix is faint).
                if let mk = line.range(of: #"^\s*([-*+]|\d+[.)])\s*"#, options: .regularExpression) {
                    let markerEnd = line.utf16.distance(from: line.utf16.startIndex, to: mk.upperBound.samePosition(in: line.utf16)!)
                    let rest = line[mk.upperBound...]
                    if rest.hasPrefix("[x]") || rest.hasPrefix("[X]") {
                        ts.addAttributes([.foregroundColor: Theme.faint], range: NSRange(location: lr.location + markerEnd, length: lr.length - markerEnd))
                    } else if rest.hasPrefix("[ ]") {
                        ts.addAttributes([.foregroundColor: Theme.muted], range: NSRange(location: lr.location + markerEnd, length: 3))
                    }
                }
            }
        }

        func each(_ re: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            let from = max(fmBody, region.location)
            guard NSMaxRange(region) > from else { return }
            for m in re.matches(in: s, range: NSRange(location: from, length: NSMaxRange(region) - from)) where !skip(m.range) { body(m) }
        }
        let faint: [NSAttributedString.Key: Any] = [.foregroundColor: Theme.faint]
        each(Self.bold) { m in
            ts.addAttributes([.font: Theme.editorFont(currentSize(ts, m.range.location), bold: true)], range: m.range)
            ts.addAttributes(faint, range: NSRange(location: m.range.location, length: 2))
            ts.addAttributes(faint, range: NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        each(Self.italic) { m in
            ts.addAttributes([.font: Theme.editorFont(currentSize(ts, m.range.location), italic: true)], range: m.range)
            ts.addAttributes(faint, range: NSRange(location: m.range.location, length: 1))
            ts.addAttributes(faint, range: NSRange(location: NSMaxRange(m.range) - 1, length: 1))
        }
        each(Self.strike) { m in ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Theme.muted], range: m.range(at: 2)) }
        each(Self.highlight) { m in
            // CriticMarkup `{==…==}` is styled below; bare `==` is Obsidian's highlighter.
            let at = m.range.location
            if at > 0, (s as NSString).character(at: at - 1) == 0x7B { return }
            ts.addAttributes(faint, range: m.range(at: 1)); ts.addAttributes(faint, range: m.range(at: 3))
            let inner = m.range(at: 2)
            let body = (s as NSString).substring(with: inner)
            if let peeled = HighlightColor.peel(body) {
                let emoji = NSRange(location: inner.location, length: peeled.emojiLength)
                let rest = NSRange(location: inner.location + peeled.emojiLength, length: inner.length - peeled.emojiLength)
                if let e = clip(emoji) { ts.addAttributes(faint, range: e) }
                let wash = rest.length > 0 ? rest : inner
                if let w = clip(wash) {
                    let hex = HighlightColor.table.first { $0.color == peeled.color }?.hex ?? 0xFFF3A3
                    ts.addAttributes([.backgroundColor: NSColor(hex: hex, alpha: 0.55)], range: w)
                }
            } else {
                ts.addAttributes([.backgroundColor: Theme.highlight], range: inner)
            }
        }
        // CriticMarkup: proposed edits. Markers faint; content washed (add / del / sub / mark / note).
        for span in criticSpans {
            guard let r = clip(span.fullRange) else { continue }
            let mark = NSIntersectionRange(span.range, r)
            if mark.length > 0 {
                let inner = NSRange(location: span.range.location + 3, length: max(0, span.range.length - 6))
                let wash = NSIntersectionRange(inner, r).length > 0 ? NSIntersectionRange(inner, r) : mark
                switch span.kind {
                case .addition:
                    ts.addAttributes([.backgroundColor: NSColor(hex: 0x3f7a5c, alpha: 0.14)], range: wash)
                case .deletion:
                    ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Theme.muted, .backgroundColor: NSColor(hex: 0xa8423c, alpha: 0.10)], range: wash)
                case .substitution:
                    ts.addAttributes([.backgroundColor: NSColor(hex: 0x5a7a9e, alpha: 0.12)], range: wash)
                case .highlight:
                    ts.addAttributes([.backgroundColor: Theme.highlight], range: wash)
                case .comment:
                    ts.addAttributes([.foregroundColor: Theme.muted, .obliqueness: 0.15], range: wash)
                }
                let head = NSRange(location: span.range.location, length: min(3, span.range.length))
                let tailLoc = NSMaxRange(span.range) - 3
                if tailLoc >= span.range.location {
                    if let h = clip(head) { ts.addAttributes(faint, range: h) }
                    if let t = clip(NSRange(location: tailLoc, length: 3)) { ts.addAttributes(faint, range: t) }
                }
            }
            if let cr = span.commentRange, let c = clip(cr) {
                ts.addAttributes([.foregroundColor: Theme.faint, .obliqueness: 0.15], range: c)
            }
        }
        each(Self.mark) { m in
            let name = (s as NSString).substring(with: m.range(at: 1)).lowercased()
            let hex = Theme.highlighters.first { $0.0.lowercased() == name }?.1 ?? 0xFFF3A3
            ts.addAttributes(faint, range: m.range)
            ts.addAttributes([.backgroundColor: NSColor(hex: hex, alpha: 0.55), .foregroundColor: Theme.ink], range: m.range(at: 2))
        }
        each(Self.code) { m in
            ts.addAttributes([.font: Theme.editorMonoFont(currentSize(ts, m.range.location)), .foregroundColor: Theme.muted, .backgroundColor: Theme.paperAlt], range: m.range)
            // Inline code keeps its font, but still belongs to the proposed edit around it.
            var lo = 0, hi = criticSpans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if NSMaxRange(criticSpans[mid].range) <= m.range.location { lo = mid + 1 } else { hi = mid }
            }
            var index = lo
            while index < criticSpans.count, criticSpans[index].range.location < NSMaxRange(m.range) {
                let span = criticSpans[index]
                index += 1
                let inner = NSRange(location: span.range.location + 3, length: max(0, span.range.length - 6))
                let overlap = NSIntersectionRange(inner, m.range)
                guard overlap.length > 0 else { continue }
                switch span.kind {
                case .addition:
                    ts.addAttribute(.backgroundColor, value: NSColor(hex: 0x3f7a5c, alpha: 0.14), range: overlap)
                case .deletion:
                    ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .backgroundColor: NSColor(hex: 0xa8423c, alpha: 0.10)], range: overlap)
                case .substitution:
                    ts.addAttribute(.backgroundColor, value: NSColor(hex: 0x5a7a9e, alpha: 0.12), range: overlap)
                case .highlight:
                    ts.addAttribute(.backgroundColor, value: Theme.highlight, range: overlap)
                case .comment:
                    break
                }
            }
        }
        each(Self.url) { m in ts.addAttributes([.foregroundColor: Theme.muted, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.border], range: m.range) }
        each(Self.mdLink) { m in
            ts.addAttributes(faint, range: m.range)
            ts.addAttributes([.foregroundColor: Theme.ink, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.faint], range: m.range(at: 2))
        }
        each(Self.wiki) { m in
            ts.addAttributes(faint, range: m.range(at: 1)); ts.addAttributes(faint, range: m.range(at: 3))
            let inner = m.range(at: 2)
            let innerStr = ns.substring(with: inner)
            var visible = inner
            if let bar = innerStr.range(of: "|") {
                let off = innerStr.utf16.distance(from: innerStr.utf16.startIndex, to: bar.lowerBound.samePosition(in: innerStr.utf16)!)
                ts.addAttributes(faint, range: NSRange(location: inner.location, length: off + 1))
                visible = NSRange(location: inner.location + off + 1, length: inner.length - off - 1)
            }
            ts.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.faint, .cursor: NSCursor.pointingHand], range: visible)
        }
        each(Self.tag) { m in ts.addAttributes([.foregroundColor: Theme.muted], range: m.range) }
        for f in footnotes { if let r = clip(f) { ts.addAttributes([.foregroundColor: Theme.faint], range: r) } }
        for c in comments { if let r = clip(c) { ts.addAttributes([.foregroundColor: Theme.faint], range: r) } }
        ts.endEditing()
        return (shape, region)
    }

    private func currentSize(_ ts: NSAttributedString, _ loc: Int) -> CGFloat {
        (ts.attribute(.font, at: loc, effectiveRange: nil) as? NSFont)?.pointSize ?? Theme.editorBodySize
    }
}

extension CGFloat { func nonZero(_ d: CGFloat) -> CGFloat { self > 0 ? self : d } }
