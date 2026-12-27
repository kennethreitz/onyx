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
