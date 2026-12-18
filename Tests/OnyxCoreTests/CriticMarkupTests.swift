import XCTest
@testable import OnyxCore

final class CriticMarkupTests: XCTestCase {
    func testFindKinds() {
        let t = "A {++new++} and {--old--} and {~~a~>b~~} and {==hi==}{>>why<<} and {>>alone<<}."
        let spans = CriticMarkup.find(t)
        XCTAssertEqual(spans.map(\.kind), [.addition, .deletion, .substitution, .highlight, .comment])
        XCTAssertEqual(spans[0].content, "new")
        XCTAssertEqual(spans[1].content, "old")
        XCTAssertEqual(spans[2].original, "a")
        XCTAssertEqual(spans[2].replacement, "b")
        XCTAssertEqual(spans[3].content, "hi")
        XCTAssertNotNil(spans[3].commentRange)
        XCTAssertEqual(spans[4].content, "alone")
    }

    func testSkipsCodeAndFrontmatter() {
        let t = """
        ---
        title: {++no++}
        ---
        live {++yes++}
        ```
        {--code--}
        ```
        after
        """
        let spans = CriticMarkup.find(t)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].content, "yes")
    }

    func testAcceptReject() {
        let t = "x {++y++} z"
        let add = CriticMarkup.find(t)[0]
        XCTAssertEqual(CriticMarkup.resolve(t, span: add, accept: true).applied(to: t), "x y z")
        XCTAssertEqual(CriticMarkup.resolve(t, span: add, accept: false).applied(to: t), "x  z")

        let d = "x {--y--} z"
        let del = CriticMarkup.find(d)[0]
        XCTAssertEqual(CriticMarkup.resolve(d, span: del, accept: true).applied(to: d), "x  z")
        XCTAssertEqual(CriticMarkup.resolve(d, span: del, accept: false).applied(to: d), "x y z")

        let s = "x {~~old~>new~~} z"
        let sub = CriticMarkup.find(s)[0]
        XCTAssertEqual(CriticMarkup.resolve(s, span: sub, accept: true).applied(to: s), "x new z")
        XCTAssertEqual(CriticMarkup.resolve(s, span: sub, accept: false).applied(to: s), "x old z")

        let h = "x {==hi==}{>>n<<} z"
        let mark = CriticMarkup.find(h)[0]
        XCTAssertEqual(CriticMarkup.resolve(h, span: mark, accept: true).applied(to: h), "x hi z")
        XCTAssertEqual(CriticMarkup.resolve(h, span: mark, accept: false).applied(to: h), "x hi z")

        let c = "x {>>n<<} z"
        let note = CriticMarkup.find(c)[0]
        XCTAssertEqual(CriticMarkup.resolve(c, span: note, accept: true).applied(to: c), "x  z")
    }

    func testSpanByRaw() {
        let t = "{++a++} and {++a++}"
        let first = CriticMarkup.span(in: t, raw: "{++a++}", occurrence: 0)
        let second = CriticMarkup.span(in: t, raw: "{++a++}", occurrence: 1)
        XCTAssertEqual(first?.range.location, 0)
        XCTAssertEqual(second?.range.location, 12)
        XCTAssertNil(CriticMarkup.span(in: t, raw: "{++a++}", occurrence: 2))
    }

    func testWrap() {
        let t = "say hello"
        let e = CriticMarkup.wrap(t, NSRange(location: 4, length: 5), kind: .addition)
        XCTAssertEqual(e.applied(to: t), "say {++hello++}")
        let u = CriticMarkup.wrap(e.applied(to: t), e.selection, kind: .addition)
        XCTAssertEqual(u.applied(to: e.applied(to: t)), t)

        let sub = CriticMarkup.wrap("ab", NSRange(location: 0, length: 2), kind: .substitution)
        XCTAssertEqual(sub.applied(to: "ab"), "{~~ab~>ab~~}")
    }

    func testMultiline() {
        let t = "{++line\ntwo++}"
        let spans = CriticMarkup.find(t)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].content, "line\ntwo")
    }

    func testLineIndex() {
        let t = "a\nb\n{++c++}"
        let span = CriticMarkup.find(t)[0]
        XCTAssertEqual(CriticMarkup.lineIndex(of: span.range.location, in: t), 2)
        XCTAssertEqual(CriticMarkup.lineIndex(of: 0, in: t), 0)
    }

    func testFastPathAndPrecomputedOverloadMatch() {
        XCTAssertTrue(CriticMarkup.find("plain note with {braces} and {+almost+} but no critic").isEmpty)
        let doc = "---\ntitle: {++ignored++}\n---\n%% {--commented--} %%\nlive {++kept++} and `{~~code~>nope~~}` and {==mark==}{>>note<<}\n"
        let fm = Frontmatter.parse(doc)
        let code = NoteParser.codeRanges(doc)
        let comments = CriticMarkup.commentRe.matches(in: doc, range: NSRange(location: 0, length: (doc as NSString).length)).map(\.range)
        XCTAssertEqual(CriticMarkup.find(doc), CriticMarkup.find(doc, frontmatter: fm, codeRanges: code, comments: comments))
    }
}
