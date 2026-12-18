import XCTest
@testable import OnyxCore

final class HighlightColorTests: XCTestCase {
    func testPeelKnownEmoji() {
        let y = HighlightColor.peel("🟡warm")!
        XCTAssertEqual(y.color, .yellow)
        XCTAssertEqual(y.rest, "warm")

        let b = HighlightColor.peel("🔵cool")!
        XCTAssertEqual(b.color, .blue)
        XCTAssertEqual(b.rest, "cool")

        let withVS = HighlightColor.peel("\u{1F7E1}\u{FE0F}x")!
        XCTAssertEqual(withVS.color, .yellow)
        XCTAssertEqual(withVS.rest, "x")
    }

    func testUnknownEmojiLeftAlone() {
        XCTAssertNil(HighlightColor.peel("🟤brown"))
        XCTAssertNil(HighlightColor.peel("plain"))
    }
}
