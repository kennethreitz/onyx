
import AppKit
import SwiftUI
import XCTest
import OnyxCore
@testable import Onyx

@MainActor
final class EditingLatencyTests: XCTestCase {
    /// Reusing the previous block scan for a plain edit must style exactly like a full restyle,
    /// including edits around table hyphens and CriticMarkup marks next to braces.
    func testScanReuseMatchesFullRestyle() {
        let pieces = ["x", " ", "-", "--", "=", "+", "{", "}", "{--", "--}", "{++", "++}", "*", "`", "[", "]", "#", "%", "^", "!", "<", ">", "~", "|", ":", "\n"]
        var seed: UInt64 = 7
        func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let base = LatencyBenchTests.doc(12_000) + "\n| a | b |\n| --- | --- |\n| c | d |\n\nText {--deleted--} and {++added++} and {==marked==}.\n"
        let inc = NSTextStorage(string: base)
        let incremental = MarkdownHighlighter()
        var shape = incremental.apply(to: inc)
        for step in 0..<220 {
            let ns = inc.string as NSString
            let loc = rnd(ns.length + 1)
            let delete = rnd(3) == 0 && loc < ns.length
            let edit: MarkdownHighlighter.Edit
            let editText: MarkdownHighlighter.EditText
            if delete {
                let len = min(ns.length - loc, 1 + rnd(2))
                let replaced = ns.substring(with: NSRange(location: loc, length: len))
                inc.replaceCharacters(in: NSRange(location: loc, length: len), with: "")
                edit = .init(range: NSRange(location: loc, length: 0), delta: -len)
                editText = .init(replaced: replaced, replacement: "")
            } else {
                let piece = pieces[rnd(pieces.count)].replacingOccurrences(of: "\\n", with: "\n")
                inc.replaceCharacters(in: NSRange(location: loc, length: 0), with: piece)
                let plen = (piece as NSString).length
                edit = .init(range: NSRange(location: loc, length: plen), delta: plen)
                editText = .init(replaced: "", replacement: piece)
            }
            shape = incremental.apply(to: inc, edit: edit, previous: shape, editText: editText)
            if step % 5 == 4 {
                let full = NSTextStorage(string: inc.string)
                _ = MarkdownHighlighter().apply(to: full)
                if !inc.isEqual(to: full) {
                    var first = -1
                    for i in 0..<min(inc.length, full.length) {
                        if !(inc.attributes(at: i, effectiveRange: nil) as NSDictionary).isEqual(to: full.attributes(at: i, effectiveRange: nil)) { first = i; break }
                    }
                    let at = max(0, first)
                    let ctx = (inc.string as NSString).substring(with: NSRange(location: max(0, at - 50), length: min(100, inc.length - max(0, at - 50))))
                    XCTFail("step=\(step) mismatch at \(first) near \(ctx.debugDescription)")
                    return
                }
            }
        }
    }

    func findEditor(_ v: NSView) -> OnyxTextView? {
        if let t = v as? OnyxTextView, t.isEditable { return t }
        for s in v.subviews { if let t = findEditor(s) { return t } }
        return nil
    }

    func testDirtySaveUndoAndLiveCounts() async throws {
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-dirty-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let note = "# Title\n\nHello world\n\n## Next\n"
        try note.write(to: dir.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        let ws = Workspace()
        ws.open(vault: dir, initialNote: "Note.md", restoreSplits: false)
        for _ in 0..<200 where ws.snapshot == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        ws.openNote("Note.md")
        ws.mode = .edit
        ws.inspectorVisible = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RootView(ws: ws, appearance: { _ in }))
        window.contentView = host
        window.orderFrontRegardless()
        var tv: OnyxTextView?
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            tv = findEditor(host)
            if tv != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let tv else { return XCTFail("no editor") }
        window.makeFirstResponder(tv)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(ws.isDirty)
        let beforeSettled = ws.settledText
        let beforeWords = NoteParser.countWords(ws.settledText)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(ws.isDirty, "first keystroke should mark the note unsaved")
        XCTAssertTrue(ws.text.hasSuffix("Z"))
        XCTAssertNotEqual(ws.settledText, beforeSettled, "short notes update counts and outline text on every keystroke")
        XCTAssertEqual(ws.settledText, ws.text)
        XCTAssertGreaterThanOrEqual(NoteParser.countWords(ws.settledText), beforeWords)
        let headings = OutlineTree.headings(for: "Note.md", currentPath: "Note.md", currentText: ws.settledText, in: ws.snapshot!)
        XCTAssertFalse(headings.isEmpty)

        tv.undoManager?.undo()
        XCTAssertFalse(ws.isDirty, "undo back to the saved text should clear the unsaved state")
        XCTAssertEqual(ws.text, note)

        tv.insertText("Q", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(ws.isDirty)
        ws.save()
        XCTAssertFalse(ws.isDirty, "save should clear the unsaved state")
        XCTAssertEqual(ws.lastSaved, ws.text)

        window.orderOut(nil)
        ws.closeVault()
    }
}
