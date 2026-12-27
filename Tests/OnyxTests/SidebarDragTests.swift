import AppKit
import SwiftUI
import XCTest
import OnyxCore
@testable import Onyx

@MainActor
private final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any?
    var draggingSourceOperationMask: NSDragOperation = [.move, .copy, .link, .generic]
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(items: [NSDraggingItem], source: Any?) {
        draggingPasteboard = NSPasteboard.withUniqueName()
        draggingSource = source
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting })
    }
    deinit { draggingPasteboard.releaseGlobally() }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor
final class SidebarDragTests: XCTestCase {
    private var dir: URL!
    private var ws: Workspace!
    private var captured: [[NSDraggingItem]] = []
    private var savedTab: Any?
    private var commandHeld = true

    override func setUp() async throws {
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        savedTab = UserDefaults.standard.object(forKey: "onyx.sidebarTab")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-sidebar-drag-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        for name in ["A.md", "B.md", "C.md", "Folder/D.md"] {
            try "text".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        ws = Workspace()
        ws.open(vault: dir, restoreSplits: false)
        for _ in 0..<100 where ws.snapshot == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(ws.snapshot)
        captured = []
        SidebarDrag.sessionOverride = { [weak self] _, items, _, _ in self?.captured.append(items) }
        commandHeld = true
        SidebarDrag.modifierOverride = { [weak self] in self?.commandHeld == true ? .command : [] }
    }

    override func tearDown() async throws {
        SidebarDrag.finish(cancelled: true)
        SidebarDrag.sessionOverride = nil
        SidebarDrag.modifierOverride = nil
        ws.closeVault()
        ws = nil
        try? FileManager.default.removeItem(at: dir)
        if let savedTab { UserDefaults.standard.set(savedTab, forKey: "onyx.sidebarTab") }
        else { UserDefaults.standard.removeObject(forKey: "onyx.sidebarTab") }
    }

    private func event(_ type: NSEvent.EventType, x: CGFloat = 60, y: CGFloat = 12, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private func tree(_ path: String, folder: Bool = false, commandOnly: Bool = false, clicks: @escaping (NSEvent.ModifierFlags) -> Void = { _ in }) -> TreeClickCatcher.Catcher {
        let w = ws!
        let root = dir!
        var c = TreeClickCatcher(path: path, isFolder: folder, commandOnly: commandOnly, ws: w, onClick: clicks)
        c.onCommandDrag = { commandOnly ? [$0] : w.pathsForTreeDrag(from: $0) }
        c.onMoveDrag = { w.beginTreeDrag($0) }
        c.urlForPath = { root.appendingPathComponent($0) }
        c.isFolderPath = { w.snapshot?.folders.contains($0) == true }
        if !commandOnly {
            c.onDragHover = { w.treeDragHover(on: $0, isFolder: $1) }
            c.onDrop = { w.performTreeDrop(on: $0, isFolder: $1) }
        }
        c.onDragEnded = { w.endTreeDrag() }
        let v = TreeClickCatcher.Catcher(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        v.apply(c)
        return v
    }

    private func bookmark(_ id: UUID?, armed: @escaping (Bool) -> Void = { _ in }, click: @escaping (NSEvent.ModifierFlags) -> Void = { _ in }) -> BookmarksDropCatcher.Catcher {
        let v = BookmarksDropCatcher.Catcher(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        v.apply(BookmarksDropCatcher(ws: ws, parent: nil, before: id, itemID: id, dragTitle: "Bookmark",
                                     onClick: id == nil ? nil : click, onArmed: armed))
        return v
    }

    private func paths(_ items: [NSDraggingItem]) -> String? {
        (items.first?.item as? NSPasteboardItem)?.string(forType: .onyxTreePaths)
    }

    private func assertIdle(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(SidebarDrag.isActive, file: file, line: line)
        XCTAssertFalse(TreeClickCatcher.Catcher.moving, file: file, line: line)
        XCTAssertTrue(ws.draggingPaths.isEmpty, file: file, line: line)
        XCTAssertNil(ws.dropTarget, file: file, line: line)
        XCTAssertFalse(ws.dropForbidden, file: file, line: line)
    }

    func testPlainDragStartsAndPlainClickStillWorks() {
        for commandOnly in [false, true] {
            captured = []
            commandHeld = false
            var clicks = 0
            let row = tree("A.md", commandOnly: commandOnly) { _ in clicks += 1 }

            row.mouseDown(with: event(.leftMouseDown))
            row.mouseDragged(with: event(.leftMouseDragged, x: 62))
            row.mouseUp(with: event(.leftMouseUp, x: 62))
            XCTAssertEqual(clicks, 1)
            XCTAssertTrue(captured.isEmpty)
            assertIdle()

            row.mouseDown(with: event(.leftMouseDown))
            row.mouseDragged(with: event(.leftMouseDragged, x: 120))
            row.mouseDragged(with: event(.leftMouseDragged, x: 140))
            XCTAssertEqual(captured.count, 1)
            XCTAssertEqual(paths(captured.first ?? []), "A.md")
            XCTAssertNotNil(captured.first?.first?.imageComponentsProvider)
            XCTAssertTrue(SidebarDrag.isActive)
            row.mouseUp(with: event(.leftMouseUp, x: 140))
            // The file tree opens on mouse-down; other lists open on mouse-up.
            XCTAssertEqual(clicks, commandOnly ? 1 : 2)
            SidebarDrag.finish(source: row, cancelled: true)
            assertIdle()
        }
    }

    func testPlainDragPreservesMultiSelection() {
        ws.treeSelection.click("B.md")
        ws.treeSelection.toggle("C.md")
        var clicks = 0
        let b = tree("B.md") { _ in clicks += 1 }
        b.mouseDown(with: event(.leftMouseDown))
        XCTAssertEqual(clicks, 0)
        b.mouseDragged(with: event(.leftMouseDragged, x: 100))
        XCTAssertEqual(paths(captured.last ?? []), "B.md\nC.md")
        SidebarDrag.finish(cancelled: true)
        XCTAssertEqual(clicks, 0)

        b.mouseDown(with: event(.leftMouseDown))
        b.mouseUp(with: event(.leftMouseUp))
        XCTAssertEqual(clicks, 1)
    }

    func testFolderAndRootRequireCommandAtDropAndUpdateWhileHovering() async throws {
        let a = tree("A.md")
        a.mouseDown(with: event(.leftMouseDown))
        a.mouseDragged(with: event(.leftMouseDragged, x: 100))
        let info = FakeDrag(items: captured[0], source: a)
        let folder = tree("Folder", folder: true)
        let file = tree("Folder/D.md")

        commandHeld = false
        XCTAssertTrue(folder.wantsPeriodicDraggingUpdates())
        XCTAssertEqual(folder.draggingEntered(info), [])
        XCTAssertEqual(ws.dropTarget, "Folder")
        XCTAssertTrue(ws.dropForbidden)
        XCTAssertEqual(SidebarBlockedFeedback.kind(on: folder), .holdCommand)

        commandHeld = true
        XCTAssertEqual(folder.draggingUpdated(info), .move)
        XCTAssertFalse(ws.dropForbidden)
        XCTAssertNil(SidebarBlockedFeedback.overlay)

        commandHeld = false
        XCTAssertEqual(folder.draggingUpdated(info), [])
        XCTAssertTrue(ws.dropForbidden)
        XCTAssertFalse(folder.prepareForDragOperation(info))

        folder.draggingExited(info)
        XCTAssertNil(SidebarBlockedFeedback.overlay)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(ws.dropTarget)
        XCTAssertFalse(ws.dropForbidden)

        // Dropping onto a file targets that file's parent folder.
        XCTAssertEqual(file.draggingEntered(info), [])
        XCTAssertEqual(SidebarBlockedFeedback.kind(on: file), .holdCommand)
        XCTAssertFalse(file.performDragOperation(info))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("A.md").path))
        XCTAssertNil(SidebarBlockedFeedback.overlay)

        XCTAssertEqual(folder.draggingEntered(info), [])
        commandHeld = true
        XCTAssertEqual(folder.draggingUpdated(info), .move)
        XCTAssertTrue(folder.performDragOperation(info))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder/A.md").path))
        SidebarDrag.finish(source: a)
        assertIdle()

        let moved = tree("Folder/A.md", commandOnly: true)
        moved.mouseDown(with: event(.leftMouseDown))
        moved.mouseDragged(with: event(.leftMouseDragged, x: 100))
        let w = ws!
        var config = TreeClickCatcher(path: "", isFolder: true, dropOnly: true, ws: w, onClick: { _ in })
        config.onDragHover = { w.treeDragHover(on: $0, isFolder: $1) }
        config.onDrop = { w.performTreeDrop(on: $0, isFolder: $1) }
        let root = TreeClickCatcher.Catcher(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        root.apply(config)
        let back = FakeDrag(items: captured.last!, source: moved)

        commandHeld = false
        XCTAssertEqual(root.draggingEntered(back), [])
        XCTAssertEqual(ws.dropTarget, "")
        XCTAssertTrue(ws.dropForbidden)
        XCTAssertEqual(SidebarBlockedFeedback.kind(on: root), .holdCommand)
        XCTAssertFalse(root.performDragOperation(back))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder/A.md").path))

        commandHeld = true
        XCTAssertEqual(root.draggingUpdated(back), .move)
        XCTAssertNil(SidebarBlockedFeedback.overlay)
        XCTAssertFalse(ws.dropForbidden)
        commandHeld = false
        XCTAssertEqual(root.draggingUpdated(back), [])
        SidebarDrag.finish(source: moved, cancelled: true)
        XCTAssertNil(SidebarBlockedFeedback.overlay)
        assertIdle()
    }

    func testBookmarkPinningAndReorderingToggleWithCommand() {
        let first = BookmarkItem.file(path: "A.md", subpath: nil, ctime: 1)
        let second = BookmarkItem.file(path: "B.md", subpath: nil, ctime: 2)
        ws.bookmarkStore = BookmarkStore(items: [first, second])

        let row = bookmark(first.id)
        row.mouseDown(with: event(.leftMouseDown))
        row.mouseDragged(with: event(.leftMouseDragged, x: 100))
        XCTAssertEqual(captured.count, 1)
        let info = FakeDrag(items: captured[0], source: row)
        var highlighted = false
        let target = bookmark(nil, armed: { highlighted = $0 })

        commandHeld = false
        XCTAssertTrue(target.wantsPeriodicDraggingUpdates())
        XCTAssertEqual(target.draggingEntered(info), [])
        XCTAssertFalse(highlighted)
        XCTAssertEqual(SidebarBlockedFeedback.kind(on: target), .holdCommand)
        XCTAssertFalse(target.prepareForDragOperation(info))
        XCTAssertFalse(target.performDragOperation(info))
        XCTAssertEqual(ws.bookmarkStore.items.map(\.id), [first.id, second.id])

        commandHeld = true
        XCTAssertEqual(target.draggingUpdated(info), .move)
        XCTAssertTrue(highlighted)
        XCTAssertNil(SidebarBlockedFeedback.overlay)

        commandHeld = false
        XCTAssertEqual(target.draggingUpdated(info), [])
        XCTAssertFalse(highlighted)
        target.draggingExited(info)
        XCTAssertNil(SidebarBlockedFeedback.overlay)

        _ = target.draggingEntered(info)
        commandHeld = true
        XCTAssertTrue(target.performDragOperation(info))
        XCTAssertEqual(ws.bookmarkStore.items.map(\.id), [second.id, first.id])
        SidebarDrag.finish(source: row)
        assertIdle()

        let c = tree("C.md")
        c.mouseDown(with: event(.leftMouseDown))
        c.mouseDragged(with: event(.leftMouseDragged, x: 100))
        let pin = FakeDrag(items: captured.last!, source: c)
        commandHeld = false
        XCTAssertEqual(target.draggingEntered(pin), [])
        XCTAssertEqual(SidebarBlockedFeedback.kind(on: target), .holdCommand)
        XCTAssertFalse(target.performDragOperation(pin))
        XCTAssertEqual(ws.bookmarkStore.items.count, 2)

        commandHeld = true
        XCTAssertEqual(target.draggingUpdated(pin), .copy)
        XCTAssertTrue(target.performDragOperation(pin))
        XCTAssertEqual(ws.bookmarkStore.items.compactMap(\.path), ["B.md", "A.md", "C.md"])

        commandHeld = false
        _ = target.draggingEntered(pin)
        SidebarDrag.finish(source: c, cancelled: true)
        XCTAssertNil(SidebarBlockedFeedback.overlay)
        assertIdle()
    }

    func testInvalidFolderDropDoesNotSuggestHoldingCommand() {
        let folder = tree("Folder", folder: true)
        folder.mouseDown(with: event(.leftMouseDown))
        folder.mouseDragged(with: event(.leftMouseDragged, x: 100))
        let info = FakeDrag(items: captured[0], source: folder)
        for held in [false, true] {
            commandHeld = held
            XCTAssertEqual(folder.draggingUpdated(info), [])
            XCTAssertEqual(SidebarBlockedFeedback.kind(on: folder), .invalid)
        }
        SidebarDrag.finish(cancelled: true)
        XCTAssertNil(SidebarBlockedFeedback.overlay)
        assertIdle()
    }

    func testCommandClickIsDeferredAndSmallMovementRemainsAClick() {
        for commandOnly in [false, true] {
            var clicks: [NSEvent.ModifierFlags] = []
            let row = tree("A.md", commandOnly: commandOnly) { clicks.append($0) }
            row.mouseDown(with: event(.leftMouseDown, flags: .command))
            XCTAssertTrue(clicks.isEmpty)
            row.mouseDragged(with: event(.leftMouseDragged, x: 62, flags: .command))
            XCTAssertTrue(captured.isEmpty)
            row.mouseUp(with: event(.leftMouseUp, x: 62))
            row.mouseUp(with: event(.leftMouseUp, x: 62))
            XCTAssertEqual(clicks.count, 1)
            XCTAssertTrue(clicks[0].contains(.command))
        }
    }

    func testCommandDragStartsOnceSuppressesClickAndCleansUpOnCancel() {
        for commandOnly in [false, true] {
            captured = []
            var clicks = 0
            let row = tree("A.md", commandOnly: commandOnly) { _ in clicks += 1 }
            row.mouseDown(with: event(.leftMouseDown, flags: [.command, .capsLock]))
            row.mouseDragged(with: event(.leftMouseDragged, x: 64, flags: .command))
            row.mouseDragged(with: event(.leftMouseDragged, x: 90, flags: .command))
            XCTAssertEqual(captured.count, 1)
            XCTAssertEqual(paths(captured[0]), "A.md")
            XCTAssertTrue(SidebarDrag.isActive)
            XCTAssertEqual(ws.draggingPaths, ["A.md"])

            let folder = tree("Folder", folder: true)
            let info = FakeDrag(items: captured[0], source: row)
            XCTAssertEqual(folder.draggingEntered(info), .move)
            XCTAssertEqual(ws.dropTarget, "Folder")

            row.mouseUp(with: event(.leftMouseUp, x: 90))
            XCTAssertEqual(clicks, 0)
            SidebarDrag.finish(source: row, cancelled: true)
            assertIdle()

            row.mouseDown(with: event(.leftMouseDown, flags: .command))
            row.mouseUp(with: event(.leftMouseUp))
            XCTAssertEqual(clicks, 1)
        }
    }

    func testUnselectedAndMultipleNotesDragAndMoveToFolderAndRoot() {
        ws.treeSelection.click("B.md")
        ws.treeSelection.toggle("C.md")
        let a = tree("A.md")
        a.mouseDown(with: event(.leftMouseDown, flags: .command))
        a.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        XCTAssertEqual(paths(captured.last ?? []), "A.md")
        SidebarDrag.finish(cancelled: true)

        let b = tree("B.md")
        b.mouseDown(with: event(.leftMouseDown, flags: .command))
        b.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        XCTAssertEqual(paths(captured.last ?? []), "B.md\nC.md")
        XCTAssertEqual(captured.last?.count, 2)

        let folder = tree("Folder", folder: true)
        let info = FakeDrag(items: captured.last!, source: b)
        XCTAssertTrue(folder.prepareForDragOperation(info))
        XCTAssertTrue(folder.performDragOperation(info))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder/B.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder/C.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("A.md").path))
        SidebarDrag.finish(source: b)
        assertIdle()

        let moved = tree("Folder/B.md", commandOnly: true)
        moved.mouseDown(with: event(.leftMouseDown, flags: .command))
        moved.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        let w = ws!
        var rootConfig = TreeClickCatcher(path: "", isFolder: true, dropOnly: true, ws: w, onClick: { _ in })
        rootConfig.onDragHover = { w.treeDragHover(on: $0, isFolder: $1) }
        rootConfig.onDrop = { w.performTreeDrop(on: $0, isFolder: $1) }
        let root = TreeClickCatcher.Catcher(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        root.apply(rootConfig)
        let back = FakeDrag(items: captured.last!, source: moved)
        XCTAssertEqual(root.draggingUpdated(back), .move)
        XCTAssertTrue(root.performDragOperation(back))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("B.md").path))
        SidebarDrag.finish(source: moved)
        assertIdle()
    }

    func testBookmarksRequireCommandAndCanMoveOrReorder() {
        let first = BookmarkItem.file(path: "A.md", subpath: nil, ctime: 1)
        let second = BookmarkItem.file(path: "B.md", subpath: nil, ctime: 2)
        ws.bookmarkStore = BookmarkStore(items: [first, second])
        var clicks = 0
        let row = bookmark(first.id, click: { _ in clicks += 1 })

        row.mouseDown(with: event(.leftMouseDown))
        row.mouseDragged(with: event(.leftMouseDragged, x: 100))
        row.mouseUp(with: event(.leftMouseUp, x: 100))
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(clicks, 0)
        SidebarDrag.finish(source: row, cancelled: true)
        captured = []
        assertIdle()

        row.mouseDown(with: event(.leftMouseDown))
        row.mouseUp(with: event(.leftMouseUp))
        XCTAssertEqual(clicks, 1)

        row.mouseDown(with: event(.leftMouseDown, flags: .command))
        row.mouseUp(with: event(.leftMouseUp))
        XCTAssertEqual(clicks, 2)

        row.mouseDown(with: event(.leftMouseDown, flags: .command))
        row.mouseDragged(with: event(.leftMouseDragged, x: 100, flags: .command))
        row.mouseUp(with: event(.leftMouseUp, x: 100))
        XCTAssertEqual(clicks, 2)
        XCTAssertEqual(captured.count, 1)
        let info = FakeDrag(items: captured[0], source: row)
        XCTAssertEqual(paths(captured[0]), "A.md")

        XCTAssertTrue(row.draggingEntered(info).isEmpty)
        let other = bookmark(nil)
        XCTAssertEqual(other.draggingEntered(info), .move)
        XCTAssertTrue(other.performDragOperation(info))
        XCTAssertEqual(ws.bookmarkStore.items.map(\.id), [second.id, first.id])

        let folder = tree("Folder", folder: true)
        XCTAssertTrue(folder.performDragOperation(info))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder/A.md").path))
        SidebarDrag.finish(source: row)
        assertIdle()
    }

    func testPinningAcceptsCompatibleOperationsAndClearsHighlight() {
        let row = tree("A.md")
        row.mouseDown(with: event(.leftMouseDown, flags: .command))
        row.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        var highlighted = false
        let target = bookmark(nil, armed: { highlighted = $0 })
        let info = FakeDrag(items: captured[0], source: row)

        info.draggingSourceOperationMask = [.move]
        XCTAssertEqual(target.draggingEntered(info), .move)
        XCTAssertTrue(highlighted)
        target.draggingExited(info)
        XCTAssertFalse(highlighted)

        info.draggingSourceOperationMask = []
        XCTAssertEqual(target.draggingUpdated(info), [])
        XCTAssertFalse(highlighted)

        info.draggingSourceOperationMask = [.move, .copy]
        XCTAssertEqual(target.draggingUpdated(info), .copy)
        XCTAssertTrue(target.performDragOperation(info))
        XCTAssertFalse(highlighted)
        XCTAssertEqual(ws.bookmarkStore.items.compactMap(\.path), ["A.md"])
        SidebarDrag.finish(source: row)
        assertIdle()
    }

    func testDragSourcesIgnoreCommandModifierFiltering() {
        let selector = NSSelectorFromString("ignoreModifierKeysForDraggingSession:")
        let row = tree("A.md")
        let mark = bookmark(nil)
        XCTAssertTrue(row.responds(to: selector))
        XCTAssertTrue(mark.responds(to: selector))
        XCTAssertTrue(SidebarDrag.operations(for: .withinApplication).contains([.move, .copy]))
        XCTAssertFalse(SidebarDrag.operations(for: .outsideApplication).contains(.move))
    }

    func testInvalidAndForeignDropsAreRejectedAndHighlightsClear() async throws {
        let folder = tree("Folder", folder: true)
        folder.mouseDown(with: event(.leftMouseDown, flags: .command))
        folder.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        let info = FakeDrag(items: captured[0], source: folder)
        XCTAssertEqual(folder.draggingEntered(info), [])
        XCTAssertFalse(folder.performDragOperation(info))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Folder").path))
        SidebarDrag.finish(cancelled: true)
        assertIdle()

        let a = tree("A.md")
        a.mouseDown(with: event(.leftMouseDown, flags: .command))
        a.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        let drag = FakeDrag(items: captured.last!, source: a)
        XCTAssertEqual(folder.draggingEntered(drag), .move)
        folder.draggingExited(drag)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(ws.dropTarget)

        let foreign = Workspace()
        let foreignRow = TreeClickCatcher.Catcher(frame: .zero)
        var config = TreeClickCatcher(path: "Folder", isFolder: true, ws: foreign, onClick: { _ in })
        var dropped = false
        config.onDragHover = { _, _ in true }
        config.onDrop = { _, _ in dropped = true }
        foreignRow.apply(config)
        XCTAssertEqual(foreignRow.draggingEntered(drag), [])
        XCTAssertFalse(foreignRow.performDragOperation(drag))
        XCTAssertFalse(dropped)
        SidebarDrag.finish(cancelled: true)
        assertIdle()
    }

    func testSwitchingTabsRetainsSourceAndCancellationRestoresTab() {
        ws.sidebarTab = .search
        weak var weakSource: TreeClickCatcher.Catcher?
        autoreleasepool {
            let row = tree("A.md", commandOnly: true)
            weakSource = row
            row.mouseDown(with: event(.leftMouseDown, flags: .command))
            row.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        }
        XCTAssertNotNil(weakSource)
        SidebarDrag.switchTab(to: .files, in: ws)
        XCTAssertEqual(ws.sidebarTab, .files)
        XCTAssertEqual(ws.draggingPaths, ["A.md"])
        SidebarDrag.finish(cancelled: true)
        XCTAssertEqual(ws.sidebarTab, .search)
        assertIdle()
    }

    func testReusedRowAndEmptyDragDoNotClickOrLeaveState() {
        var clicks = 0
        let row = tree("A.md") { _ in clicks += 1 }
        row.mouseDown(with: event(.leftMouseDown, flags: .command))
        row.apply(TreeClickCatcher(path: "B.md", ws: ws, onClick: { _ in clicks += 1 }))
        row.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        row.mouseUp(with: event(.leftMouseUp, x: 80))
        XCTAssertTrue(captured.isEmpty)
        XCTAssertEqual(clicks, 0)

        let empty = tree("A.md") { _ in clicks += 1 }
        empty.onCommandDrag = { _ in [] }
        empty.mouseDown(with: event(.leftMouseDown, flags: .command))
        empty.mouseDragged(with: event(.leftMouseDragged, x: 80, flags: .command))
        empty.mouseUp(with: event(.leftMouseUp, x: 80))
        XCTAssertTrue(captured.isEmpty)
        XCTAssertEqual(clicks, 0)
        assertIdle()
    }

    func testHitTestingUsesSuperviewCoordinatesAndPassesThroughScrollEvents() {
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let row = tree("A.md")
        row.frame = NSRect(x: 100, y: 50, width: 200, height: 24)
        parent.addSubview(row)
        XCTAssertTrue(row.containsSidebarPoint(NSPoint(x: 150, y: 60)))
        XCTAssertFalse(row.containsSidebarPoint(NSPoint(x: 10, y: 10)))

        let down = event(.leftMouseDown, flags: .command)
        NSApp.postEvent(down, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseDown, until: Date(), inMode: .default, dequeue: true)
        if NSApp.currentEvent?.type == .leftMouseDown {
            XCTAssertTrue(row.hitTest(NSPoint(x: 150, y: 60)) === row)
        }
        TreeClickCatcher.Catcher.moving = false
        let other = tree("B.md", commandOnly: true)
        parent.addSubview(other)
        other.frame = row.frame
        let plain = event(.leftMouseDown)
        NSApp.postEvent(plain, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseDown, until: Date(), inMode: .default, dequeue: true)
        if NSApp.currentEvent?.type == .leftMouseDown {
            XCTAssertTrue(other.hitTest(NSPoint(x: 150, y: 60)) === other)
            other.excludedRect = CGRect(x: 40, y: 0, width: 20, height: 24)
            XCTAssertNil(other.hitTest(NSPoint(x: 150, y: 60)))
        }
    }
}


extension SidebarDragTests {
    func testHostedSidebarPanelsContainWorkingDragViews() async throws {
        let panels: [(String, AnyView, String)] = [
            ("files", AnyView(FileTreeView(ws: ws)), "tree-row:A.md"),
            ("recent", AnyView(PathList(ws: ws, paths: ["A.md", "B.md"], empty: "empty")), "note-drag:A.md"),
            ("parts", AnyView(PartRow(ws: ws, path: "B.md")), "note-drag:B.md"),
            ("note", AnyView(NoteRow(ws: ws, path: "C.md")), "note-drag:C.md"),
        ]
        func collect(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(collect) }

        for (name, view, id) in panels {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view)
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 320, height: 600)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 50_000_000)
            host.layoutSubtreeIfNeeded()

            let found = collect(host).compactMap { $0 as? TreeClickCatcher.Catcher }
                .first { $0.identifier?.rawValue == id }
            XCTAssertNotNil(found, name)
            if let found, let parent = found.superview {
                let center = NSPoint(x: found.bounds.midX, y: found.bounds.midY)
                let point = found.convert(center, to: parent)
                XCTAssertTrue(found.containsSidebarPoint(point), name)

                let command = event(.leftMouseDown, flags: .command)
                NSApp.postEvent(command, atStart: true)
                _ = NSApp.nextEvent(matching: .leftMouseDown, until: Date(), inMode: .default, dequeue: true)
                XCTAssertEqual(NSApp.currentEvent?.type, .leftMouseDown, name)
                XCTAssertTrue(found.hitTest(point) === found, name)

                let plain = event(.leftMouseDown)
                NSApp.postEvent(plain, atStart: true)
                _ = NSApp.nextEvent(matching: .leftMouseDown, until: Date(), inMode: .default, dequeue: true)
                XCTAssertEqual(NSApp.currentEvent?.type, .leftMouseDown, name)
                XCTAssertTrue(found.hitTest(point) === found, name)
            }
            window.contentView = nil
            window.close()
        }
    }
}

