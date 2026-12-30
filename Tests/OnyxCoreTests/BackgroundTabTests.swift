import XCTest
@testable import OnyxCore

final class BackgroundTabTests: XCTestCase {
    func testBackgroundOpenInsertsAfterActiveAndKeepsSelection() {
        let first = TabStrip.openInBackground("B", in: ["A"], activeIndex: 0)
        XCTAssertEqual(first.tabs, ["A", "B"])
        XCTAssertEqual(first.activeIndex, 0)
        XCTAssertFalse(TabStrip.shouldShowTabBar(tabCount: 1))
        XCTAssertTrue(TabStrip.shouldShowTabBar(tabCount: first.tabs.count))

        let middle = TabStrip.openInBackground("X", in: ["A", "B", "C"], activeIndex: 1)
        XCTAssertEqual(middle.tabs, ["A", "B", "X", "C"])
        XCTAssertEqual(middle.tabs[middle.activeIndex], "B")

        let last = TabStrip.openInBackground("X", in: ["A", "B"], activeIndex: 1)
        XCTAssertEqual(last.tabs, ["A", "B", "X"])
        XCTAssertEqual(last.activeIndex, 1)
    }

    func testBackgroundOpenOnEmptyStripAndInvalidIndex() {
        let empty = TabStrip.openInBackground("A", in: [String](), activeIndex: 0)
        XCTAssertEqual(empty.tabs, ["A"])
        XCTAssertEqual(empty.activeIndex, 0)
        let clamped = TabStrip.openInBackground("X", in: ["A", "B"], activeIndex: 9)
        XCTAssertEqual(clamped.tabs, ["A", "B", "X"])
        XCTAssertEqual(clamped.activeIndex, 1)
    }
}
