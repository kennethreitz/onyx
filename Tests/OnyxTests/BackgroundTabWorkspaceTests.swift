import AppKit
import XCTest
import OnyxCore
@testable import Onyx

@MainActor
final class BackgroundTabWorkspaceTests: XCTestCase {
    private var dir: URL!
    private var ws: Workspace!

    override func setUp() async throws {
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("onyx-background-tabs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "# Home\n\n[[B]] [C](C.md)\n".write(to: dir.appendingPathComponent("Home.md"), atomically: true, encoding: .utf8)
        try "# B\n\nIntro\n\n## Section\nMore\n".write(to: dir.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)
        try "# C\n".write(to: dir.appendingPathComponent("C.md"), atomically: true, encoding: .utf8)
        ws = Workspace()
        ws.open(vault: dir, initialNote: "Home.md", restoreSplits: false)
        for _ in 0..<100 where ws.snapshot == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(ws.snapshot)
        ws.openNote("Home.md")
    }

    override func tearDown() async throws {
        ws.closeVault()
        ws = nil
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removeObject(forKey: "onyx." + dir.standardizedFileURL.path + ".recent")
    }

    func testBackgroundLinkPreservesCurrentNoteAndLoadsWhenSelected() throws {
        ws.mode = .edit
        ws.text = "# Home\n\nUnsaved edit\n"
        ws.liveTop = 3
        let token = ws.renderToken
        let history = ws.history
        let historyIndex = ws.historyIndex
        let scroll = ws.scrollRequest
        let recent = ws.recent
        XCTAssertFalse(ws.hasTopTabStrip)

        ws.openLink("B#Section", inNewTab: true, background: true)

        XCTAssertEqual(ws.panes.count, 1)
        let pane = try XCTUnwrap(ws.panes.first)
        XCTAssertEqual(pane.tabs.map(\.path), ["Home.md", "B.md"])
        XCTAssertEqual(pane.activeTabIndex, 0)
        XCTAssertTrue(ws.hasTopTabStrip)
        XCTAssertEqual(ws.currentPath, "Home.md")
        XCTAssertEqual(ws.mode, .edit)
        XCTAssertEqual(ws.text, "# Home\n\nUnsaved edit\n")
        XCTAssertEqual(ws.liveTop, 3)
        XCTAssertEqual(ws.renderToken, token)
        XCTAssertEqual(ws.history.map(\.place), history.map(\.place))
        XCTAssertEqual(ws.historyIndex, historyIndex)
        XCTAssertEqual(ws.scrollRequest, scroll)
        XCTAssertEqual(ws.recent, recent)
        XCTAssertEqual(pane.tabs[1].top, 4)

        ws.selectTab(at: 1)
        XCTAssertEqual(ws.currentPath, "B.md")
        XCTAssertEqual(ws.text, "# B\n\nIntro\n\n## Section\nMore\n")
        XCTAssertEqual(ws.mode, .read)
        XCTAssertEqual(ws.liveTop, 4)

        ws.selectTab(at: 0)
        XCTAssertEqual(ws.currentPath, "Home.md")
        XCTAssertEqual(ws.mode, .edit)
        XCTAssertEqual(ws.liveTop, 3)
    }

    func testForegroundOpenStillActivatesAndInvalidBackgroundTabIsIgnored() {
        ws.openNoteInBackgroundTab("Missing.md")
        XCTAssertTrue(ws.panes.isEmpty)
        ws.openNoteInNewTab("C.md")
        XCTAssertEqual(ws.currentPath, "C.md")
        XCTAssertEqual(ws.panes[0].activeTabIndex, 1)

        ws.selectTab(at: 0)
        ws.openNoteInBackgroundTab("B.md", line: 3)
        XCTAssertEqual(ws.panes[0].tabs.map(\.path), ["Home.md", "B.md", "C.md"])
        XCTAssertEqual(ws.panes[0].activeTabIndex, 0)
        XCTAssertEqual(ws.panes[0].tabs[1].top, 2)
    }

    func testBackgroundLinkInAnotherPaneDoesNotChangeFocusedPane() {
        ws.split(.vertical)
        let left = ws.panes[0].id
        XCTAssertEqual(ws.panes.count, 2)
        ws.focusPane(1)
        ws.openNote("C.md")
        let token = ws.renderToken

        ws.openLink("B", inNewTab: true, background: true, sourcePane: left)

        XCTAssertEqual(ws.focusedPane, 1)
        XCTAssertEqual(ws.currentPath, "C.md")
        XCTAssertEqual(ws.renderToken, token)
        XCTAssertEqual(ws.panes[0].tabs.map(\.path), ["Home.md", "B.md"])
        XCTAssertEqual(ws.panes[0].activeTabIndex, 0)
        XCTAssertEqual(ws.panes[1].tabs.map(\.path), ["C.md"])
    }

    func testUnresolvedBackgroundLinkCreatesNoteWithoutChangingFocus() throws {
        ws.openLink("Brand New", inNewTab: true, background: true)
        XCTAssertEqual(ws.currentPath, "Home.md")
        XCTAssertEqual(ws.panes[0].tabs.map(\.path), ["Home.md", "Brand New.md"])
        XCTAssertEqual(ws.panes[0].activeTabIndex, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Brand New.md").path))
        ws.selectTab(at: 1)
        XCTAssertEqual(ws.currentPath, "Brand New.md")
        XCTAssertEqual(ws.text, "# Brand New\n\n")
    }
}
