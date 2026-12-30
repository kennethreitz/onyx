import XCTest
@testable import OnyxCore

final class CriticMarkupRegressionTests: XCTestCase {
    private func raw(_ text: String, _ spans: [CriticSpan]? = nil) -> [String] {
        (spans ?? CriticMarkup.find(text)).map { (text as NSString).substring(with: $0.fullRange) }
    }

    private func resolved(_ text: String, accept: Bool) -> String {
        var result = text
        for span in CriticMarkup.find(text).reversed() {
            result = CriticMarkup.resolve(result, span: span, accept: accept).applied(to: result)
        }
        return result
    }

    func testLinksWithInlineCodeAndAdjacentFollowingLink() {
        let content = "Pages [One (\u{60}example.com/one\u{60})](https://example.com/one), [Two (\u{60}example.com/two\u{60})](https://example.com/two) (\"description\"), and [Three](https://example.com/A_(b)) (lists \u{60}mail@example.com\u{60}); "
        let addition = "{++" + content + "++}"
        let following = "[Following](https://example.org)"
        let text = "- **Accounts:** " + addition + following
        let spans = CriticMarkup.find(text)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.kind, .addition)
        XCTAssertEqual(spans.first?.content, content)
        XCTAssertEqual(raw(text), [addition])
        XCTAssertEqual(CriticMarkup.span(in: text, raw: addition), spans.first)
        XCTAssertEqual(resolved(text, accept: true), "- **Accounts:** " + content + following)
        XCTAssertEqual(resolved(text, accept: false), "- **Accounts:** " + following)
    }

    func testEveryKindCanContainInlineCode() {
        let code = "\u{60}value\u{60}"
        let cases: [(String, CriticKind, String, String)] = [
            ("{++**new** " + code + "++}", .addition, "**new** " + code, ""),
            ("{--old " + code + "--}", .deletion, "", "old " + code),
            ("{~~old " + code + "~>new " + code + "~~}", .substitution, "new " + code, "old " + code),
            ("{==marked " + code + "==}", .highlight, "marked " + code, "marked " + code),
            ("{>>comment " + code + "<<}", .comment, "", ""),
        ]
        for (text, kind, accepted, rejected) in cases {
            let spans = CriticMarkup.find(text)
            XCTAssertEqual(spans.map(\.kind), [kind], text)
            XCTAssertEqual(resolved(text, accept: true), accepted, text)
            XCTAssertEqual(resolved(text, accept: false), rejected, text)
        }
    }

    func testDelimitersInsideCodeRemainLiteral() {
        let t = "\u{60}"
        let literal = t + "{++not a proposal++}" + t
        XCTAssertTrue(CriticMarkup.find(literal).isEmpty)

        let content = "before " + t + "++} {--literal--}" + t + " after"
        let text = literal + " {++" + content + "++}"
        XCTAssertEqual(CriticMarkup.find(text).map(\.content), [content])

        let substitution = "{~~old " + t + "~>" + t + "~>new~~}"
        let span = CriticMarkup.find(substitution).first
        XCTAssertEqual(span?.original, "old " + t + "~>" + t)
        XCTAssertEqual(span?.replacement, "new")

        let fenced = "~~~text\n{++literal++}\n~~~\n"
        XCTAssertTrue(CriticMarkup.find(fenced).isEmpty)
        let containingFence = "{++before\n\n" + fenced + "\nafter++}"
        XCTAssertEqual(raw(containingFence), [containingFence])
        XCTAssertTrue(CriticMarkup.find("%% {++hidden++} %%").isEmpty)
        XCTAssertEqual(raw("{++visible++} %% hidden %%"), ["{++visible++}"])
    }

    func testMismatchedSubstitutionDoesNotConsumeLaterChanges() {
        let malformed = "{~~registered in Winchester in 2008~>organized March 31, 2008 in Winchester++}"
        XCTAssertTrue(CriticMarkup.find(malformed).isEmpty)
        XCTAssertEqual(resolved(malformed, accept: true), malformed)
        XCTAssertEqual(resolved(malformed, accept: false), malformed)

        let valid = "{~~old~>new~~}"
        let addition = "{++added \u{60}code\u{60}++}"
        let text = malformed + "\n" + addition + "\n" + valid
        XCTAssertEqual(raw(text), [addition, valid])
        XCTAssertEqual(resolved(text, accept: true), malformed + "\nadded \u{60}code\u{60}\nnew")

        let corrected = "{~~registered in Winchester in 2008~>organized March 31, 2008 in Winchester~~}"
        XCTAssertEqual(CriticMarkup.find(corrected).first?.replacement, "organized March 31, 2008 in Winchester")
    }

    func testAllMismatchedClosersRemainLiteral() {
        let opens = ["{++", "{--", "{~~", "{==", "{>>"]
        let closes = ["++}", "--}", "~~}", "==}", "<<}"]
        for i in opens.indices {
            for j in closes.indices where i != j {
                let malformed = opens[i] + (i == 2 ? "old~>new" : "text") + closes[j]
                let text = malformed + " {++later++}"
                XCTAssertEqual(raw(text), ["{++later++}"], text)
            }
        }
        XCTAssertEqual(raw("{~~missing separator~~} {--later--}"), ["{--later--}"])
    }

    func testAdjacentNestedAndAttachedComments() {
        let t = "\u{60}"
        let first = "{--old--}"
        let second = "{++new " + t + "x" + t + "++}{>>check " + t + "y" + t + "<<}"
        let nested = "{++outer {++inner++} and {--other--}++}"
        let text = first + second + " " + nested
        let spans = CriticMarkup.find(text)
        XCTAssertEqual(raw(text), [first, second, nested])
        XCTAssertEqual(spans.count, 3)
        if spans.count == 3 {
            XCTAssertNotNil(spans[1].commentRange)
            XCTAssertEqual(spans[2].content, "outer {++inner++} and {--other--}")
        }
        XCTAssertEqual(resolved(first + second, accept: true), "new " + t + "x" + t)
        XCTAssertEqual(resolved(first + second, accept: false), "old")
        XCTAssertEqual(raw("{++unfinished {--valid--}"), ["{--valid--}"])

        let sub = "{~~old {~~a~>b~~}~>new~~}"
        XCTAssertEqual(CriticMarkup.find(sub).first?.original, "old {~~a~>b~~}")
        XCTAssertEqual(CriticMarkup.find(sub).first?.replacement, "new")
    }

    func testMultilineParagraphsListsAndQuotes() {
        let cases = [
            "{++first\nsecond++}",
            "{++first\n\nsecond++}",
            "{--first\r\n\r\nsecond--}",
            "{~~old\n\nparagraph~>new\n\nparagraph~~}",
            "{==first\n\nsecond==}{>>comment\n\nmore<<}",
            "{>>first\n\nsecond<<}",
        ]
        for text in cases {
            XCTAssertEqual(raw(text), [text], text)
        }
        let list = "- {++first\n- second++}\n- {--third--}"
        XCTAssertEqual(raw(list), ["{++first\n- second++}", "{--third--}"])
        let quote = "> {++first\n>\n> second++}"
        XCTAssertEqual(raw(quote), ["{++first\n>\n> second++}"])
    }

    func testUnicodeOffsetsAndEscapedDelimiters() {
        let text = "📚 \\{++escaped++} {++日本語 \u{60}コード\u{60}++} {--終わり--}"
        XCTAssertEqual(raw(text), ["{++日本語 \u{60}コード\u{60}++}", "{--終わり--}"])
        let spans = CriticMarkup.find(text)
        XCTAssertEqual(spans.count, 2)
        if let first = spans.first {
            XCTAssertEqual(CriticMarkup.span(in: text, loc: first.range.location, len: first.range.length), first)
        }
        XCTAssertEqual(raw("\\\\{++visible++}"), ["{++visible++}"])
    }

    func testPrecomputedRangesWithContainedCode() {
        let text = "---\ntitle: test\n---\n{++**bold** \u{60}code\u{60}++}\n\n{--two\n\nparagraphs--}"
        let fm = Frontmatter.parse(text)
        XCTAssertEqual(CriticMarkup.find(text).count, 2)
        XCTAssertEqual(
            CriticMarkup.find(text),
            CriticMarkup.find(text, frontmatter: fm, codeRanges: NoteParser.codeRanges(text), comments: [])
        )
    }
}
