import XCTest
import CoreGraphics
@testable import OnyxCore

final class HorizontalScrollRoutingTests: XCTestCase {
    let diagram = ReaderHScrollRegion(x: 100, y: 40, width: 400, height: 180, scrollLeft: 0, maxScroll: 300)

    func testScrollsWhenDiagramCanMoveInGestureDirection() {
        // Negative deltaX moves content left, increasing scrollLeft. At the start, that is possible.
        XCTAssertTrue(ReaderHScrollRouting.contentCanScroll([diagram], at: CGPoint(x: 200, y: 80), scrollingDeltaX: -4))
        // Positive deltaX moves content right. At the start, it cannot.
        XCTAssertFalse(ReaderHScrollRouting.contentCanScroll([diagram], at: CGPoint(x: 200, y: 80), scrollingDeltaX: 4))
    }

    func testAtFarEdgeOppositeDirectionStillScrolls() {
        var end = diagram
        end.scrollLeft = 300
        XCTAssertTrue(ReaderHScrollRouting.contentCanScroll([end], at: CGPoint(x: 200, y: 80), scrollingDeltaX: 4))
        XCTAssertFalse(ReaderHScrollRouting.contentCanScroll([end], at: CGPoint(x: 200, y: 80), scrollingDeltaX: -4))
    }

    func testMiddleCanScrollBothWays() {
        var mid = diagram
        mid.scrollLeft = 120
        let p = CGPoint(x: 250, y: 100)
        XCTAssertTrue(ReaderHScrollRouting.contentCanScroll([mid], at: p, scrollingDeltaX: -3))
        XCTAssertTrue(ReaderHScrollRouting.contentCanScroll([mid], at: p, scrollingDeltaX: 3))
    }

    func testOutsideScrollerLeavesSwipeNavigationAlone() {
        XCTAssertFalse(ReaderHScrollRouting.contentCanScroll([diagram], at: CGPoint(x: 20, y: 80), scrollingDeltaX: -4))
        XCTAssertFalse(ReaderHScrollRouting.contentCanScroll([], at: CGPoint(x: 200, y: 80), scrollingDeltaX: -4))
    }

    func testInnermostScrollerWins() {
        let outer = ReaderHScrollRegion(x: 0, y: 0, width: 800, height: 600, scrollLeft: 0, maxScroll: 200)
        var inner = diagram
        inner.scrollLeft = 300 // at the end
        // Pointer is inside both. Inner is at the end, so a gesture that would increase scrollLeft cannot move it.
        XCTAssertFalse(ReaderHScrollRouting.contentCanScroll([outer, inner], at: CGPoint(x: 200, y: 80), scrollingDeltaX: -4))
        // The other direction can move the inner scroller back.
        XCTAssertTrue(ReaderHScrollRouting.contentCanScroll([outer, inner], at: CGPoint(x: 200, y: 80), scrollingDeltaX: 4))
    }
}
