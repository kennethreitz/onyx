import SwiftUI
import AppKit
import WebKit
import XCTest
import OnyxCore
@testable import Onyx

@MainActor
final class LatencyBenchTests: XCTestCase {
    static func doc(_ target: Int) -> String {
        var s = "---\ntitle: Bench\ntags: [bench, perf]\n---\n# Bench Note\n\n"
        var i = 0
        while s.utf16.count < target {
            i += 1
            switch i % 8 {
            case 0: s += "## Section \(i)\n\n"
            case 1: s += "Paragraph \(i) with **bold** and *italic* and a [[Wiki Link \(i % 7)|alias]] plus [a link](https://example.com/\(i)) and #tag/nested and `code` and ==highlight==.\n\n"
            case 2: s += "- item one \(i)\n- item two with [[Other Note]]\n  - nested item\n- [ ] task \(i)\n- [x] done task\n\n"
            case 3: s += "1. first\n2. second \(i)\n3. third\n\n"
            case 4: s += "> [!note] Callout \(i)\n> quoted text with [[Wiki Link 2]] and more words here.\n\n"
            case 5: s += "```swift\nlet x = \(i)\nprint(x)\n```\n\n"
            case 6: s += "| Col A | Col B | Col C |\n| --- | --- | --- |\n| [[Wiki Link 1]] | \(i) | text |\n| b | c | d |\n\n"
            default: s += "Some prose %%comment%% and ~~struck~~ text, footnote[^\(i)], key:: value, https://example.com plain.\n\n"
            }
        }
        return s
    }

    func ms(_ block: () -> Void) -> Double {
        let t = DispatchTime.now().uptimeNanoseconds
        block()
        return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }

    func testHighlighter() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        for size in [5_000, 20_000, 100_000] {
            let text = Self.doc(size)
            let storage = NSTextStorage()
            let lm = FoldLayoutManager()
            storage.addLayoutManager(lm)
            let tc = NSTextContainer(size: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
            lm.addTextContainer(tc)
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 800), textContainer: tc)
            storage.setAttributedString(NSAttributedString(string: text))
            let h = MarkdownHighlighter()
            var shape = h.apply(to: storage)
            lm.ensureLayout(for: tc)
            let mid = (text as NSString).length / 2
            // find a spot inside a paragraph
            var loc = mid
            let ns0 = text as NSString
            loc = ns0.lineRange(for: NSRange(location: mid, length: 0)).location + 3
            var full: [Double] = [], partial: [Double] = [], layout: [Double] = []
            for k in 0..<20 {
                storage.replaceCharacters(in: NSRange(location: loc + k, length: 0), with: "x")
                let edit = MarkdownHighlighter.Edit(range: NSRange(location: loc + k + 1, length: 0), delta: 1)
                var s2 = shape
                partial.append(ms { s2 = h.apply(to: storage, edit: edit, previous: shape) })
                shape = s2
                layout.append(ms { lm.ensureLayout(for: tc) })
            }
            func stat(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "med %.2f p90 %.2f", s[s.count/2], s[Int(Double(s.count)*0.9)]) }
            print("BENCH highlighter size=\(storage.length) partial=[\(stat(partial))] layout=[\(stat(layout))]")
        }
    }

    func findEditor(_ v: NSView) -> OnyxTextView? {
        if let t = v as? OnyxTextView, t.isEditable { return t }
        for s in v.subviews { if let t = findEditor(s) { return t } }
        return nil
    }

    func testAppTyping() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        for size in [5_000, 20_000, 100_000] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-latency-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try "# Home\n".write(to: dir.appendingPathComponent("Home.md"), atomically: true, encoding: .utf8)
            try Self.doc(size).write(to: dir.appendingPathComponent("Bench.md"), atomically: true, encoding: .utf8)
            let ws = Workspace()
            ws.open(vault: dir, initialNote: "Home.md", restoreSplits: false)
            for _ in 0..<200 where ws.snapshot == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            ws.openNote("Bench.md")
            ws.mode = .edit
            ws.inspectorVisible = true
            ws.sidebarTab = .files
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: RootView(ws: ws, appearance: { _ in }))
            window.contentView = host
            window.orderFrontRegardless()
            var tv: OnyxTextView?
            for _ in 0..<100 { host.layoutSubtreeIfNeeded(); tv = findEditor(host); if tv != nil { break }; try await Task.sleep(nanoseconds: 50_000_000) }
            guard let tv else { print("BENCH app size=\(size) no editor"); continue }
            window.makeFirstResponder(tv)
            try await Task.sleep(nanoseconds: 300_000_000)
            let len = (tv.string as NSString).length
            var loc = (tv.string as NSString).lineRange(for: NSRange(location: len / 2, length: 0)).location + 3
            tv.setSelectedRange(NSRange(location: loc, length: 0))
            // warm
            for _ in 0..<3 { tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)); host.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
            var keys: [Double] = [], draws: [Double] = [], layouts: [Double] = [], displays: [Double] = []
            let reps = ProcessInfo.processInfo.environment["ONYX_BENCH_REPS"].flatMap(Int.init) ?? 20
            for _ in 0..<reps {
                let t0 = DispatchTime.now().uptimeNanoseconds
                tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                let t1 = DispatchTime.now().uptimeNanoseconds
                host.layoutSubtreeIfNeeded()
                let tL = DispatchTime.now().uptimeNanoseconds
                window.displayIfNeeded()
                let t2 = DispatchTime.now().uptimeNanoseconds
                layouts.append(Double(tL - t1) / 1e6); displays.append(Double(t2 - tL) / 1e6)
                keys.append(Double(t1 - t0) / 1e6); draws.append(Double(t2 - t1) / 1e6)
                loc += 1
            }
            // let SwiftUI settle, measure deferred work
            try await Task.sleep(nanoseconds: 50_000_000)
            func stat(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "med %.2f p90 %.2f max %.2f", s[s.count/2], s[Int(Double(s.count)*0.9)], s.last!) }
            print("BENCH app size=\(len) insertText=[\(stat(keys))] swiftui+draw=[\(stat(draws))] layout=[\(stat(layouts))] display=[\(stat(displays))] total=[\(stat(zip(keys, draws).map(+)))]")
            window.orderOut(nil)
            ws.closeVault()
        }
    }
}

extension LatencyBenchTests {
    func testLayoutBreakdown() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        for size in [20_000, 100_000] {
            let text = Self.doc(size)
            let storage = NSTextStorage()
            let lm = FoldLayoutManager()
            storage.addLayoutManager(lm)
            let tc = NSTextContainer(size: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
            lm.addTextContainer(tc)
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 800), textContainer: tc)
            _ = tv
            storage.setAttributedString(NSAttributedString(string: text))
            let h = MarkdownHighlighter()
            var shape = h.apply(to: storage)
            lm.ensureLayout(for: tc)
            let ns0 = text as NSString
            let loc = ns0.lineRange(for: NSRange(location: ns0.length / 2, length: 0)).location + 3
            var insert: [Double] = [], styleOnly: [Double] = [], lay: [Double] = [], layNoStyle: [Double] = [], noop: [Double] = []
            for k in 0..<15 {
                insert.append(ms { storage.replaceCharacters(in: NSRange(location: loc + k, length: 0), with: "x") })
                let edit = MarkdownHighlighter.Edit(range: NSRange(location: loc + k + 1, length: 0), delta: 1)
                var s2 = shape
                styleOnly.append(ms { s2 = h.apply(to: storage, edit: edit, previous: shape) })
                shape = s2
                lay.append(ms { lm.ensureLayout(for: tc) })
                noop.append(ms { lm.ensureLayout(for: tc) })
            }
            // insert without restyle
            for k in 0..<15 {
                storage.replaceCharacters(in: NSRange(location: loc + 100 + k, length: 0), with: "y")
                layNoStyle.append(ms { lm.ensureLayout(for: tc) })
            }
            func stat(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "med %.2f", s[s.count/2]) }
            print("BENCH layout size=\(storage.length) insert=[\(stat(insert))] style=[\(stat(styleOnly))] layoutAfterStyle=[\(stat(lay))] layoutNoop=[\(stat(noop))] layoutAfterInsertNoStyle=[\(stat(layNoStyle))] noncontig=\(lm.allowsNonContiguousLayout)")
        }
    }
}

extension LatencyBenchTests {
    func testLayoutPositions() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        let text = Self.doc(100_000)
        for frac in [0.05, 0.5, 0.95] {
            let storage = NSTextStorage()
            let lm = FoldLayoutManager()
            storage.addLayoutManager(lm)
            let tc = NSTextContainer(size: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
            lm.addTextContainer(tc)
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 800), textContainer: tc)
            _ = tv
            storage.setAttributedString(NSAttributedString(string: text))
            let h = MarkdownHighlighter()
            var shape = h.apply(to: storage)
            lm.ensureLayout(for: tc)
            let ns0 = text as NSString
            let loc = ns0.lineRange(for: NSRange(location: Int(Double(ns0.length) * frac), length: 0)).location + 3
            var lay: [Double] = [], attrs: [Double] = []
            for k in 0..<10 {
                storage.replaceCharacters(in: NSRange(location: loc + k, length: 0), with: "x")
                let edit = MarkdownHighlighter.Edit(range: NSRange(location: loc + k + 1, length: 0), delta: 1)
                shape = h.apply(to: storage, edit: edit, previous: shape)
                lay.append(ms { lm.ensureLayout(for: tc) })
            }
            // re-setting identical attributes on one line
            for _ in 0..<5 {
                let a = storage.attributes(at: loc, effectiveRange: nil)
                storage.beginEditing()
                storage.setAttributes(a, range: ns0.lineRange(for: NSRange(location: loc, length: 0)))
                storage.endEditing()
                attrs.append(ms { lm.ensureLayout(for: tc) })
            }
            func stat(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "med %.2f", s[s.count/2]) }
            print("BENCH layoutpos frac=\(frac) layoutAfterPartial=[\(stat(lay))] layoutAfterSameAttrs=[\(stat(attrs))]")
        }
        let storage = NSTextStorage()
        let lm = NSLayoutManager(); storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)); lm.addTextContainer(tc)
        storage.setAttributedString(NSAttributedString(string: text, attributes: MarkdownHighlighter().baseAttributes))
        let t = ms { lm.ensureLayout(for: tc) }
        print("BENCH layout full cold 100k = \(t)")
    }
}

extension LatencyBenchTests {
    func testModelCost() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        for size in [5_000, 20_000, 100_000] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-latency-m-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let doc = Self.doc(size)
            try doc.write(to: dir.appendingPathComponent("Bench.md"), atomically: true, encoding: .utf8)
            let ws = Workspace()
            ws.open(vault: dir, initialNote: "Bench.md", restoreSplits: false)
            for _ in 0..<200 where ws.snapshot == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            ws.openNote("Bench.md")
            var t = doc
            var set: [Double] = [], dirty: [Double] = [], words: [Double] = [], chars: [Double] = [], outline: [Double] = [], copy: [Double] = []
            for k in 0..<20 {
                let i = t.index(t.startIndex, offsetBy: t.count / 2)
                t.insert("x", at: i)
                let snapshot = t
                copy.append(ms { let c = String(snapshot); _ = c })
                set.append(ms { ws.text = snapshot + String(k) })
                dirty.append(ms { _ = ws.isDirty })
                words.append(ms { _ = NoteParser.countWords(ws.settledText) })
                chars.append(ms { _ = ws.settledText.count })
                outline.append(ms { _ = OutlineTree.headings(for: "Bench.md", currentPath: "Bench.md", currentText: ws.settledText, in: ws.snapshot!) })
            }
            func stat(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "med %.2f", s[s.count/2]) }
            print("BENCH model size=\(size) setText=[\(stat(set))] isDirty=[\(stat(dirty))] countWords=[\(stat(words))] chars=[\(stat(chars))] outlineHeadings=[\(stat(outline))]")
        }
    }
}

extension LatencyBenchTests {
    func testCopyCost() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONYX_LATENCY_BENCH"] != nil)
        for size in [20_000, 100_000] {
            let storage = NSTextStorage(string: Self.doc(size))
            _ = MarkdownHighlighter().apply(to: storage)
            let region = NSRange(location: 1000, length: 120)
            var a: [Double] = [], b: [Double] = []
            for _ in 0..<10 {
                a.append(ms { let c = NSTextStorage(attributedString: storage); _ = c })
                b.append(ms { let c = NSTextStorage(attributedString: storage.attributedSubstring(from: region)); _ = c })
            }
            func stat(_ x: [Double]) -> String { let s = x.sorted(); return String(format: "med %.2f", s[s.count/2]) }
            print("BENCH copy size=\(size) fullCopy=[\(stat(a))] regionCopy=[\(stat(b))]")
        }
    }
}

extension LatencyBenchTests {
    /// Incremental styling must leave exactly the attributes a full restyle would.
    func testIncrementalMatchesFull() {
        let pieces = ["x", "*", "`", "[", "]", "#", "\n", "\n```\n", "\n~~~", "%", "{", "=", "-", " ", "1.", ">", "!", "<", "~", "_", "|", ":", "^", "}"]
        var seed: UInt64 = 42
        func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for size in [3_000, 20_000, 60_000] {
            let base = Self.doc(size)
            let inc = NSTextStorage(string: base)
            let h = MarkdownHighlighter()
            var shape = h.apply(to: inc)
            for step in 0..<150 {
                let ns = inc.string as NSString
                let loc = rnd(ns.length + 1)
                let delete = rnd(4) == 0 && loc < ns.length
                var edited = NSRange()
                if delete {
                    let len = min(ns.length - loc, 1 + rnd(3))
                    // don't split surrogate pairs crudely; markdown is ASCII here
                    inc.replaceCharacters(in: NSRange(location: loc, length: len), with: "")
                    edited = NSRange(location: loc, length: 0)
                    shape = h.apply(to: inc, edit: .init(range: edited, delta: -len), previous: shape)
                } else {
                    let p = pieces[rnd(pieces.count)]
                    inc.replaceCharacters(in: NSRange(location: loc, length: 0), with: p)
                    let plen = (p as NSString).length
                    edited = NSRange(location: loc, length: plen)
                    shape = h.apply(to: inc, edit: .init(range: edited, delta: plen), previous: shape)
                }
                if step % 10 == 9 {
                    let full = NSTextStorage(string: inc.string)
                    _ = h.apply(to: full)
                    if !inc.isEqual(to: full) {
                        var first = -1
                        for i in 0..<min(inc.length, full.length) {
                            if !(inc.attributes(at: i, effectiveRange: nil) as NSDictionary).isEqual(to: full.attributes(at: i, effectiveRange: nil)) { first = i; break }
                        }
                        let ctx = (inc.string as NSString).substring(with: NSRange(location: max(0, first - 60), length: min(120, inc.length - max(0, first - 60))))
                        XCTFail("size=\(size) step=\(step) mismatch at \(first) lens \(inc.length)/\(full.length) near: \(ctx.debugDescription)")
                        return
                    }
                }
            }
        }
    }
}
