import XCTest
@testable import OnyxCore

final class ListHangingIndentTests: XCTestCase {
    func testPrefixEndsWhereTheItemTextStarts() {
        let cases: [(String, String?)] = [
            ("- a", "- "), ("* a", "* "), ("+ a", "+ "),
            ("\t- Unsure what my intentions are", "\t- "),
            ("  - a", "  - "), ("    * a", "    * "), ("\t\t1. a", "\t\t1. "),
            ("1. a", "1. "), ("12) a", "12) "),
            ("- [ ] a", "- [ ] "), ("- [x] a", "- [x] "), ("\t- [X] a", "\t- [X] "),
            ("3. [ ] a", "3. [ ] "), ("-   wide gap", "-   "),
            ("> - quoted", "> - "),
            ("- [link](x) y", "- "),
            ("---", nil), ("***", nil), ("*em* x", nil), ("plain text", nil), ("1.5 not a list", nil), ("", nil),
        ]
        for (line, want) in cases {
            XCTAssertEqual(ListHangingIndent.prefix(of: line + "\n"), want, line.debugDescription)
        }
    }
}
