import AppKit
import WebKit
import XCTest
import OnyxCore
@testable import Onyx

@MainActor
final class SearchEscapeTests: XCTestCase {
    private var dir: URL!
    private var ws: Workspace!
    private var window: NSWindow!
    private var editor: OnyxTextView!
    private var field: NSTextField!
    private var web: WKWebView!
    private var reader: ReaderView.Coordinator!
    private var previousWindow: NSWindow?
    private var defaults: [String: Any?] = [:]

    override func setUp() async throws {
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        for key in ["onyx.sidebarOpen", "onyx.sidebarTab"] {
            defaults[key] = .some(UserDefaults.standard.object(forKey: key))
        }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-search-escape-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "# Home\n\nSearchable text\n".write(to: dir.appendingPathComponent("Home.md"), atomically: true, encoding: .utf8)
        ws = Workspace()
        ws.open(vault: dir, initialNote: "Home.md", restoreSplits: false)
        for _ in 0..<100 where ws.snapshot == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(ws.snapshot)
        ws.openNote("Home.md")

        previousWindow = MainWindow.current
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        field = NSTextField(frame: NSRect(x: 0, y: 560, width: 200, height: 24))
        editor = OnyxTextView(frame: NSRect(x: 250, y: 0, width: 550, height: 300))
        editor.string = "# Home\n\nSearchable text\n"
        web = WKWebView(frame: NSRect(x: 250, y: 300, width: 550, height: 300))
        content.addSubview(field)
        content.addSubview(editor)
        content.addSubview(web)
        reader = ReaderView.Coordinator(ws: ws)
        reader.webView = web
        ws.liveEditor = editor
        ws.liveReader = reader
        MainWindow.current = window

        ws.overlay = .none
        ws.finder.visible = false
        ws.inspectorVisible = false
        ws.focusMode = false
        ws.holdHints = false
        ws.sidebarVisible = false
        ws.sidebarPinned = true
        ws.sidebarTab = .files
        ws.mode = .edit
    }

    override func tearDown() async throws {
        try await Task.sleep(nanoseconds: 20_000_000)
        MainWindow.current = previousWindow
        ws.closeVault()
        window.contentView = nil
        window = nil
        reader = nil
        ws = nil
        try? FileManager.default.removeItem(at: dir)
        for (key, value) in defaults {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        defaults = [:]
    }

    private func escape() -> Bool { ws.handleEscape(eventWindow: window) }

    private func settle() async throws {
        try await Task.sleep(nanoseconds: 20_000_000)
    }

    func testEscapeClosesFocusedTextSearchAndReturnsToEditor() async throws {
        ws.searchVault("Searchable")
        ws.mode = .edit
        XCTAssertTrue(ws.sidebarVisible)
        XCTAssertTrue(ws.sidebarPinned)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(window.firstResponder === editor)
        editor.setSelectedRange(NSRange(location: 2, length: 3))

        XCTAssertEqual(ws.escapeSituation(eventWindow: window).vaultSearchVisible, true)
        XCTAssertTrue(escape())
        XCTAssertFalse(ws.sidebarVisible)
        XCTAssertEqual(ws.mode, .edit)
        XCTAssertEqual(ws.searchQuery, "Searchable")
        XCTAssertEqual(UserDefaults.standard.object(forKey: "onyx.sidebarOpen") as? Bool, false)
        XCTAssertTrue(window.firstResponder === editor)
        try await settle()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 3))
        XCTAssertFalse(ws.escapeSituation(eventWindow: window).vaultSearchVisible)
    }

    func testEscapeClosesSemanticSearchWithoutSearchFieldFocusAndReturnsToReader() async throws {
        ws.openSemanticSearch()
        ws.searchMode = .meaning
        ws.mode = .read
        window.makeFirstResponder(nil)

        XCTAssertTrue(escape())
        XCTAssertFalse(ws.sidebarVisible)
        XCTAssertEqual(ws.mode, .read)
        try await settle()
        let responder = window.firstResponder as? NSView
        XCTAssertTrue(responder === web || responder?.isDescendant(of: web) == true)
    }

    func testSearchClosesBeforeDockedInspectorAndHigherLayersKeepPrecedence() {
        ws.searchVault("Searchable")
        ws.inspectorVisible = true
        ws.inspectorPinned = true

        for overlay: Overlay in [.switcher, .palette, .criticReview, .findReplace] {
            ws.overlay = overlay
            XCTAssertTrue(escape())
            XCTAssertEqual(ws.overlay, .none)
            XCTAssertTrue(ws.sidebarVisible)
            XCTAssertEqual(ws.sidebarTab, .search)
        }

        ws.finder.visible = true
        XCTAssertTrue(escape())
        XCTAssertFalse(ws.finder.visible)
        XCTAssertTrue(ws.sidebarVisible)

        XCTAssertTrue(escape())
        XCTAssertFalse(ws.sidebarVisible)
        XCTAssertTrue(ws.inspectorVisible)
    }

    func testOtherWindowsAndIMECompositionKeepTheirEscape() {
        ws.searchVault("Searchable")
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.title = "Settings"
        XCTAssertFalse(ws.handleEscape(eventWindow: settings))
        XCTAssertTrue(ws.sidebarVisible)

        XCTAssertTrue(window.makeFirstResponder(field))
        if let text = window.firstResponder as? NSTextView {
            text.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(text.hasMarkedText())
            XCTAssertFalse(escape())
            XCTAssertTrue(ws.sidebarVisible)
            text.unmarkText()
        } else {
            XCTFail("Search field did not become first responder")
        }
    }

    func testOtherSidebarTabsAndEditorEscapeAreUnchanged() {
        ws.sidebarVisible = true
        ws.sidebarTab = .files
        ws.mode = .read
        XCTAssertFalse(escape())
        XCTAssertTrue(ws.sidebarVisible)
        XCTAssertEqual(ws.sidebarTab, .files)

        ws.mode = .edit
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        XCTAssertEqual(EscPrecedence.action(ws.escapeSituation(eventWindow: window)), .collapseSelection)
        XCTAssertTrue(escape())
        XCTAssertEqual(editor.selectedRange().length, 0)
        XCTAssertTrue(ws.sidebarVisible)
    }
}
