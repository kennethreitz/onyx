import XCTest
@testable import OnyxCore

final class TabStateTests: XCTestCase {
    func testAutoHideTabBarRule() {
        XCTAssertFalse(TabStrip.shouldShowTabBar(tabCount: 0))
        XCTAssertFalse(TabStrip.shouldShowTabBar(tabCount: 1))
        XCTAssertTrue(TabStrip.shouldShowTabBar(tabCount: 2))
        XCTAssertTrue(TabStrip.shouldShowTabBar(tabCount: 5))
    }

    func testOpenInsertsAfterActiveAndSelectsNew() {
        let res = TabStrip.open("C.md", in: ["A.md", "B.md"], activeIndex: 0)
        XCTAssertEqual(res.tabs, ["A.md", "C.md", "B.md"])
        XCTAssertEqual(res.activeIndex, 1)

        let empty = TabStrip.open("A.md", in: [], activeIndex: 0)
        XCTAssertEqual(empty.tabs, ["A.md"])
        XCTAssertEqual(empty.activeIndex, 0)
    }

    func testCloseActiveBeforeAndAfter() {
        // Closing active tab selects the next tab (or previous if last).
        let c1 = TabStrip.close(in: ["A", "B", "C"], activeIndex: 1, at: 1)
        XCTAssertEqual(c1?.tabs, ["A", "C"])
        XCTAssertEqual(c1?.activeIndex, 1)
        XCTAssertEqual(c1?.closed, "B")

        let cLast = TabStrip.close(in: ["A", "B"], activeIndex: 1, at: 1)
        XCTAssertEqual(cLast?.tabs, ["A"])
        XCTAssertEqual(cLast?.activeIndex, 0)
        XCTAssertEqual(cLast?.closed, "B")

        // Closing a tab before active shifts activeIndex left.
        let cBefore = TabStrip.close(in: ["A", "B", "C"], activeIndex: 2, at: 0)
        XCTAssertEqual(cBefore?.tabs, ["B", "C"])
        XCTAssertEqual(cBefore?.activeIndex, 1)

        // Closing a tab after active keeps activeIndex unchanged.
        let cAfter = TabStrip.close(in: ["A", "B", "C"], activeIndex: 0, at: 2)
        XCTAssertEqual(cAfter?.tabs, ["A", "B"])
        XCTAssertEqual(cAfter?.activeIndex, 0)

        // Closing the sole remaining tab returns nil (handled at pane/window level).
        XCTAssertNil(TabStrip.close(in: ["A"], activeIndex: 0, at: 0))
    }

    func testCloseOthers() {
        let res = TabStrip.closeOthers(in: ["A", "B", "C", "D"], keeping: 2)
        XCTAssertEqual(res.tabs, ["C"])
        XCTAssertEqual(res.activeIndex, 0)
        XCTAssertEqual(res.closed, ["A", "B", "D"])
    }

    func testCloseToRight() {
        let res = TabStrip.closeToRight(in: ["A", "B", "C", "D"], activeIndex: 3, of: 1)
        XCTAssertEqual(res.tabs, ["A", "B"])
        XCTAssertEqual(res.activeIndex, 1)
        XCTAssertEqual(res.closed, ["C", "D"])

        // Active tab on the left stays unchanged.
        let res2 = TabStrip.closeToRight(in: ["A", "B", "C"], activeIndex: 0, of: 1)
        XCTAssertEqual(res2.tabs, ["A", "B"])
        XCTAssertEqual(res2.activeIndex, 0)
        XCTAssertEqual(res2.closed, ["C"])
    }

    func testDuplicate() {
        let res = TabStrip.duplicate(in: ["A", "B"], at: 0) { $0 + "-copy" }
        XCTAssertEqual(res?.tabs, ["A", "A-copy", "B"])
        XCTAssertEqual(res?.activeIndex, 1)
    }

    func testReorderKeepsActiveTabSelected() {
        // Moving active tab forward.
        let r1 = TabStrip.reorder(in: ["A", "B", "C", "D"], activeIndex: 1, from: 1, to: 3)
        XCTAssertEqual(r1.tabs, ["A", "C", "D", "B"])
        XCTAssertEqual(r1.activeIndex, 3)
        XCTAssertEqual(r1.tabs[r1.activeIndex], "B")

        // Moving inactive tab from left of active to right of active.
        let r2 = TabStrip.reorder(in: ["A", "B", "C", "D"], activeIndex: 2, from: 0, to: 3)
        XCTAssertEqual(r2.tabs, ["B", "C", "D", "A"])
        XCTAssertEqual(r2.activeIndex, 1)
        XCTAssertEqual(r2.tabs[r2.activeIndex], "C")

        // Moving inactive tab from right of active to left of active.
        let r3 = TabStrip.reorder(in: ["A", "B", "C", "D"], activeIndex: 1, from: 3, to: 0)
        XCTAssertEqual(r3.tabs, ["D", "A", "B", "C"])
        XCTAssertEqual(r3.activeIndex, 2)
        XCTAssertEqual(r3.tabs[r3.activeIndex], "B")
    }

    func testDragThresholdIgnoresTinyMovement() {
        XCTAssertFalse(TabStrip.dragExceedsThreshold(dx: 1, dy: 1))
        XCTAssertFalse(TabStrip.dragExceedsThreshold(dx: 4.9, dy: 0))
        XCTAssertTrue(TabStrip.dragExceedsThreshold(dx: 5, dy: 0))
        XCTAssertTrue(TabStrip.dragExceedsThreshold(dx: 0, dy: -6))
        XCTAssertTrue(TabStrip.dragExceedsThreshold(dx: 4, dy: 4))
    }

    func testInsertionSlotUsesTabMidpoints() {
        let mids = [40.0, 120.0, 200.0]
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 0, midpoints: mids), 0)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 39, midpoints: mids), 0)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 40, midpoints: mids), 1)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 119, midpoints: mids), 1)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 150, midpoints: mids), 2)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 400, midpoints: mids), 3)
        XCTAssertEqual(TabStrip.insertionSlot(pointerX: 10, midpoints: []), 0)
    }

    func testDestinationIndexFromInsertionSlot() {
        // Gaps beside the dragged tab leave the order unchanged.
        XCTAssertNil(TabStrip.destinationIndex(from: 1, insertionSlot: 1, count: 4))
        XCTAssertNil(TabStrip.destinationIndex(from: 1, insertionSlot: 2, count: 4))
        // Drop before the first tab.
        XCTAssertEqual(TabStrip.destinationIndex(from: 2, insertionSlot: 0, count: 4), 0)
        // Drop into the gap before the last tab, moving right.
        XCTAssertEqual(TabStrip.destinationIndex(from: 0, insertionSlot: 3, count: 4), 2)
        // Drop after the last tab.
        XCTAssertEqual(TabStrip.destinationIndex(from: 0, insertionSlot: 4, count: 4), 3)
        // Out of range.
        XCTAssertNil(TabStrip.destinationIndex(from: 4, insertionSlot: 0, count: 4))
        XCTAssertNil(TabStrip.destinationIndex(from: 0, insertionSlot: 5, count: 4))
        XCTAssertNil(TabStrip.destinationIndex(from: 0, insertionSlot: 0, count: 0))
    }

    func testDroppingIntoSlotKeepsTheActiveTabActive() {
        // [A B C D], active C (index 2). Drag A to the end (slot 4).
        let tabs = ["A", "B", "C", "D"]
        let dest = TabStrip.destinationIndex(from: 0, insertionSlot: 4, count: tabs.count)!
        let moved = TabStrip.reorder(in: tabs, activeIndex: 2, from: 0, to: dest)
        XCTAssertEqual(moved.tabs, ["B", "C", "D", "A"])
        XCTAssertEqual(moved.tabs[moved.activeIndex], "C")

        // Drag the active tab D (index 3) to the front (slot 0).
        let dest2 = TabStrip.destinationIndex(from: 3, insertionSlot: 0, count: tabs.count)!
        let moved2 = TabStrip.reorder(in: tabs, activeIndex: 3, from: 3, to: dest2)
        XCTAssertEqual(moved2.tabs, ["D", "A", "B", "C"])
        XCTAssertEqual(moved2.activeIndex, 0)
        XCTAssertEqual(moved2.tabs[moved2.activeIndex], "D")
    }

    func testSteppedIndexWraps() {
        XCTAssertEqual(TabStrip.steppedIndex(current: 0, count: 3, step: 1), 1)
        XCTAssertEqual(TabStrip.steppedIndex(current: 2, count: 3, step: 1), 0)
        XCTAssertEqual(TabStrip.steppedIndex(current: 0, count: 3, step: -1), 2)
    }

    func testIndexForNumberKey() {
        XCTAssertEqual(TabStrip.indexForNumberKey(1, count: 4), 0)
        XCTAssertEqual(TabStrip.indexForNumberKey(4, count: 4), 3)
        XCTAssertNil(TabStrip.indexForNumberKey(5, count: 4))
        XCTAssertEqual(TabStrip.indexForNumberKey(9, count: 4), 3)
        XCTAssertEqual(TabStrip.indexForNumberKey(9, count: 12), 11)
        XCTAssertNil(TabStrip.indexForNumberKey(0, count: 4))
    }

    func testClosedTabStackLifecycle() {
        var stack = ClosedTabStack(limit: 3)
        stack.push(ClosedTabRecord(path: "A.md"))
        stack.push(ClosedTabRecord(path: "B.md"))
        stack.push(ClosedTabRecord(path: "C.md"))
        stack.push(ClosedTabRecord(path: "D.md"))
        XCTAssertEqual(stack.count, 3) // A.md evicted by limit

        stack.remapPaths { $0 == "C.md" ? "Archive/C.md" : $0 }
        stack.removeAll { $0 == "D.md" }
        XCTAssertEqual(stack.count, 2)

        // Pop skips missing paths.
        let popped = stack.popValid { $0 == "B.md" }
        XCTAssertEqual(popped?.path, "B.md")
        XCTAssertTrue(stack.isEmpty)
    }
}

final class CrossPaneTabMoveTests: XCTestCase {
    private func key(_ s: String) -> String? { s.hasPrefix("untitled") ? nil : s }

    func testInsertAtGapMakesMovedTabActive() {
        // Source [A B C] active B. Drag B into target [X Y Z] (active X) at gap 1.
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B", "C"], sourceActiveIndex: 1, sourceIndex: 1,
            targetTabs: ["X", "Y", "Z"], targetActiveIndex: 0,
            insertionSlot: 1, noteKey: key)!;
        XCTAssertEqual(res.sourceTabs, ["A", "C"])
        XCTAssertEqual(res.sourceActiveIndex, 1) // right neighbor C
        XCTAssertFalse(res.sourceEmptied)
        XCTAssertEqual(res.targetTabs, ["X", "B", "Y", "Z"])
        XCTAssertEqual(res.targetActiveIndex, 1)
        XCTAssertFalse(res.focusedExisting)
    }

    func testInsertAtStartAndEnd() {
        let front = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B"], sourceActiveIndex: 0, sourceIndex: 1,
            targetTabs: ["X", "Y"], targetActiveIndex: 1,
            insertionSlot: 0, noteKey: key)!
        XCTAssertEqual(front.targetTabs, ["B", "X", "Y"])
        XCTAssertEqual(front.targetActiveIndex, 0)
        XCTAssertEqual(front.sourceTabs, ["A"])
        XCTAssertEqual(front.sourceActiveIndex, 0) // inactive tab left; A stays active

        let end = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B"], sourceActiveIndex: 0, sourceIndex: 0,
            targetTabs: ["X", "Y"], targetActiveIndex: 1,
            insertionSlot: 2, noteKey: key)!
        XCTAssertEqual(end.targetTabs, ["X", "Y", "A"])
        XCTAssertEqual(end.targetActiveIndex, 2)
    }

    func testNilOrOutOfRangeSlotAppends() {
        let appended = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B"], sourceActiveIndex: 1, sourceIndex: 0,
            targetTabs: ["X"], targetActiveIndex: 0,
            insertionSlot: nil, noteKey: key)!
        XCTAssertEqual(appended.targetTabs, ["X", "A"])
        XCTAssertEqual(appended.targetActiveIndex, 1)
        XCTAssertEqual(appended.sourceActiveIndex, 0) // B was active and stays active

        let clamped = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B"], sourceActiveIndex: 0, sourceIndex: 0,
            targetTabs: ["X"], targetActiveIndex: 0,
            insertionSlot: 9, noteKey: key)!
        XCTAssertEqual(clamped.targetTabs, ["X", "A"])
    }

    func testRemovingTabBeforeActiveKeepsSameActiveTab() {
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B", "C"], sourceActiveIndex: 2, sourceIndex: 0,
            targetTabs: ["X"], targetActiveIndex: 0,
            insertionSlot: nil, noteKey: key)!
        XCTAssertEqual(res.sourceTabs, ["B", "C"])
        XCTAssertEqual(res.sourceTabs[res.sourceActiveIndex], "C")
    }

    func testTargetWithSameNoteFocusesExistingTab() {
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["A", "B"], sourceActiveIndex: 0, sourceIndex: 1,
            targetTabs: ["X", "B", "Y"], targetActiveIndex: 0,
            insertionSlot: 0, noteKey: key)!
        XCTAssertTrue(res.focusedExisting)
        XCTAssertEqual(res.targetTabs, ["X", "B", "Y"]) // no duplicate
        XCTAssertEqual(res.targetActiveIndex, 1)
        XCTAssertEqual(res.sourceTabs, ["A"])
    }

    func testUntitledTabsAreNotDeduplicated() {
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["untitled-1", "A"], sourceActiveIndex: 0, sourceIndex: 0,
            targetTabs: ["untitled-2"], targetActiveIndex: 0,
            insertionSlot: nil, noteKey: key)!
        XCTAssertFalse(res.focusedExisting)
        XCTAssertEqual(res.targetTabs, ["untitled-2", "untitled-1"])
    }

    func testMovingOnlyTabEmptiesSourcePane() {
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["A"], sourceActiveIndex: 0, sourceIndex: 0,
            targetTabs: ["X"], targetActiveIndex: 0,
            insertionSlot: nil, noteKey: key)!
        XCTAssertTrue(res.sourceEmptied)
        XCTAssertTrue(res.sourceTabs.isEmpty)
        XCTAssertEqual(res.targetTabs, ["X", "A"])
        XCTAssertEqual(res.targetActiveIndex, 1)
    }

    func testMovingOnlyTabOntoPaneThatAlreadyHasItStillEmptiesSource() {
        let res = TabStrip.moveBetweenPanes(
            sourceTabs: ["A"], sourceActiveIndex: 0, sourceIndex: 0,
            targetTabs: ["A", "X"], targetActiveIndex: 1,
            insertionSlot: nil, noteKey: key)!
        XCTAssertTrue(res.sourceEmptied)
        XCTAssertTrue(res.focusedExisting)
        XCTAssertEqual(res.targetTabs, ["A", "X"])
        XCTAssertEqual(res.targetActiveIndex, 0)
    }

    func testInvalidSourceIndexReturnsNil() {
        XCTAssertNil(TabStrip.moveBetweenPanes(
            sourceTabs: ["A"], sourceActiveIndex: 0, sourceIndex: 3,
            targetTabs: ["X"], targetActiveIndex: 0,
            insertionSlot: nil, noteKey: key))
    }

    // Drop resolution

    private var panes: [TabStrip.DropPane] {
        [
            // Left pane, two tabs, visible strip.
            TabStrip.DropPane(frame: CGRect(x: 0, y: 0, width: 400, height: 600),
                              stripFrame: CGRect(x: 0, y: 0, width: 400, height: 57),
                              tabMidpoints: [50, 150]),
            // Right pane, one tab, strip hidden.
            TabStrip.DropPane(frame: CGRect(x: 401, y: 0, width: 400, height: 600),
                              stripFrame: nil,
                              tabMidpoints: []),
        ]
    }

    func testDropInsideSourcePaneReorders() {
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 120, y: 20), sourcePane: 0, panes: panes), .reorder(slot: 1))
        // Below the strip but still in the source pane: still a reorder, as before.
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 300, y: 400), sourcePane: 0, panes: panes), .reorder(slot: 2))
    }

    func testDropOnOtherStripInsertsAtGap() {
        var p = panes
        p[1].stripFrame = CGRect(x: 401, y: 0, width: 400, height: 57)
        p[1].tabMidpoints = [450, 550]
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 420, y: 30), sourcePane: 0, panes: p), .insert(pane: 1, slot: 0))
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 500, y: 30), sourcePane: 0, panes: p), .insert(pane: 1, slot: 1))
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 700, y: 30), sourcePane: 0, panes: p), .insert(pane: 1, slot: 2))
    }

    func testDropOnOtherPaneContentOrHiddenStripAppends() {
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 600, y: 300), sourcePane: 0, panes: panes), .append(pane: 1))
        // Single-tab pane: its top area has no strip, so it appends too.
        XCTAssertEqual(TabStrip.dropTarget(pointer: CGPoint(x: 600, y: 10), sourcePane: 0, panes: panes), .append(pane: 1))
    }

    func testDropOutsidePanesOrOnGraphPaneDoesNothing() {
        XCTAssertNil(TabStrip.dropTarget(pointer: CGPoint(x: 900, y: 300), sourcePane: 0, panes: panes))
        var p = panes
        p[1].acceptsTabs = false
        XCTAssertNil(TabStrip.dropTarget(pointer: CGPoint(x: 600, y: 300), sourcePane: 0, panes: p))
        XCTAssertNil(TabStrip.dropTarget(pointer: CGPoint(x: 10, y: 10), sourcePane: 5, panes: panes))
    }
}
