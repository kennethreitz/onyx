
import XCTest
@testable import OnyxCore

final class DataviewJSTests: XCTestCase {
    let now: Date = {
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 21; c.hour = 15; c.minute = 30
        return Calendar.current.date(from: c)!
    }()

    func snap() -> VaultSnapshot {
        var s = VaultSnapshot(root: URL(fileURLWithPath: "/tmp/none"))
        let files = [
            "Knowledge/Astrology/Planets/Sun.md": "---\ntype: planet\norder: 1\nmetal: Gold\n---\n# Sun\n[[Moon]]\n- [ ] Watch sunrise\n",
            "Knowledge/Astrology/Planets/Moon.md": "---\ntype: planet\norder: 2\nmetal: Silver\n---\n# Moon\n[[Sun]]\n",
            "Projects/Launch.md": "---\ntype: project\n---\n# Launch\n",
        ]
        for (p, c) in files { s.notes[p] = VaultSnapshot.makeRecord(rel: p, content: c, mtime: now, ctime: now, size: c.utf8.count) }
        s.rebuildDerived()
        return s
    }

    func html(_ src: String, from path: String = "Knowledge/Astrology/Planets/Sun.md") -> String {
        switch DataviewJS.run(src, in: snap(), from: path, now: now) {
        case .html(let h): return h
        case .error(let e): return "ERROR:" + e
        }
    }

    func testPagesCurrentAndPage() {
        let h = html("""
        dv.list(dv.pages('"Knowledge/Astrology/Planets"').where(p => p.type == "planet").sortBy(p => p.order).map(p => p.file.name))
        """)
        XCTAssertTrue(h.contains("Sun"))
        XCTAssertTrue(h.contains("Moon"))
        XCTAssertFalse(h.contains("Launch"))
        let cur = html("dv.paragraph(dv.current().file.name)")
        XCTAssertTrue(cur.contains("Sun"))
        let page = html("dv.paragraph(dv.page('Moon').metal)")
        XCTAssertTrue(page.contains("Silver"))
    }

    func testTableListHeaderAndDate() {
        let h = html("""
        dv.header("Planets", 3)
        dv.table(["Name", "Metal"], dv.pages('#none or "Knowledge"').where(p => p.metal).sortBy(p => p.file.name).map(p => [p.file.link, p.metal]))
        const d = dv.date("today"); dv.paragraph("today is " + d.getFullYear() + "-" + String(d.getMonth()+1).padStart(2,"0") + "-" + String(d.getDate()).padStart(2,"0"))
        """)
        XCTAssertTrue(h.contains("<h3>Planets</h3>"))
        XCTAssertTrue(h.contains("<table"))
        XCTAssertTrue(h.contains("Gold"))
        XCTAssertTrue(h.contains("Silver"))
        XCTAssertTrue(h.contains("internal-link"))
        XCTAssertTrue(h.contains("today is 2026-11-21"))
    }

    func testGroupByLimitAndTaskList() {
        let h = html("""
        const groups = dv.pages().groupBy(p => p.type).limit(10)
        dv.list(groups.map(g => g.key + ": " + g.rows.length))
        dv.taskList(dv.current().file.tasks)
        """)
        XCTAssertTrue(h.contains("planet:"))
        XCTAssertTrue(h.contains("data-dv-task"))
        XCTAssertTrue(h.contains("Watch sunrise"))
    }

    func testErrorsUseMessage() {
        switch DataviewJS.run("dv.nope()", in: snap(), from: "Knowledge/Astrology/Planets/Sun.md", now: now) {
        case .html: XCTFail("should be an error")
        case .error(let e): XCTAssertFalse(e.isEmpty)
        }
        switch DataviewJS.run("throw new Error('boom')", in: snap(), from: "Knowledge/Astrology/Planets/Sun.md", now: now) {
        case .html: XCTFail("should be an error")
        case .error(let e): XCTAssertTrue(e.contains("boom"))
        }
    }

    func testNoWriteAPI() {
        let h = html("dv.paragraph(typeof dv.io + ' ' + typeof dv.io.load + ' ' + typeof dv.fileWrite + ' ' + typeof dv.io.write)")
        XCTAssertTrue(h.contains("object function undefined undefined"), h)
    }

    func testInlineExpr() {
        let s = snap()
        let path = "Knowledge/Astrology/Planets/Sun.md"
        XCTAssertEqual(DataviewJS.evalInline("dv.current().file.name", in: s, from: path, now: now), "Sun")
        XCTAssertEqual(DataviewJS.evalInline("1 + 2", in: s, from: path, now: now), "3")
        XCTAssertTrue(DataviewJS.evalInline("@@@", in: s, from: path, now: now).contains("dataview-inline-error"))
    }

    func testElAndSpan() {
        let h = html("""
        dv.span('hello')
        dv.el('strong', 'world')
        """)
        XCTAssertTrue(h.contains("<span>hello</span>"))
        XCTAssertTrue(h.contains("<strong>world</strong>"))
    }

    func testLinkSourcesAndPagePaths() {
        let names = html("""
        dv.list(dv.pages('outgoing([[Sun]])').map(p => p.file.name))
        """)
        XCTAssertTrue(names.contains("Moon"), names)
        XCTAssertFalse(names.contains("Launch"), names)
        let incoming = html("""
        dv.list(dv.pages('incoming([[Sun]])').map(p => p.file.name))
        """)
        XCTAssertTrue(incoming.contains("Moon"), incoming)
        let wiki = html("""
        dv.list(dv.pages('[[Sun]]').map(p => p.file.name))
        """)
        XCTAssertTrue(wiki.contains("Moon"), wiki)
        let selfLinks = html("""
        dv.list(dv.pages('[[]]').map(p => p.file.name))
        """, from: "Knowledge/Astrology/Planets/Sun.md")
        XCTAssertTrue(selfLinks.contains("Moon"), selfLinks)
        let paths = html("dv.paragraph(dv.pagePaths('\"Knowledge/Astrology/Planets\"').length)")
        XCTAssertTrue(paths.contains("2"), paths)
    }

    func testQueryExecuteEvaluateAndMarkdown() {
        let h = html("""
        const q = await dv.query('LIST FROM outgoing([[Sun]])');
        dv.paragraph(q.successful + ' ' + q.value.type + ' ' + q.value.values.length);
        const md = await dv.queryMarkdown('LIST FROM "Projects"');
        dv.paragraph(md.value);
        dv.execute('LIST FROM "Projects"');
        dv.executeJs('dv.span("from-exec")');
        dv.paragraph(String(dv.tryEvaluate("2 + 2")));
        dv.paragraph(String(dv.tryEvaluate("x + 2", {x: 3})));
        dv.paragraph(dv.markdownList([1, 2, 3]));
        """)
        XCTAssertTrue(h.contains("true list"), h)
        XCTAssertTrue(h.contains("[[Launch]]") || h.contains("Launch"), h)
        XCTAssertTrue(h.contains("from-exec"), h)
        XCTAssertTrue(h.contains("4"), h)
        XCTAssertTrue(h.contains("5"), h)
        XCTAssertTrue(h.contains("- 1"), h)
    }

    func testTryQueryThrows() {
        let h = html("""
        try { await dv.tryQuery('CHART file.day FROM "Daily"'); dv.paragraph("ok"); }
        catch (e) { dv.paragraph("caught " + e); }
        """)
        XCTAssertTrue(h.contains("caught"), h)
        XCTAssertFalse(h.contains(">ok<") || h.contains(">ok</p>"), h)
    }

    func testUtilitiesParseLinksAndDuration() {
        let h = html("""
        dv.paragraph(dv.isArray(dv.array(1)) + ' ' + dv.equal(1, 1) + ' ' + (dv.compare(1, 2) < 0));
        const link = dv.fileLink("Moon", false, "The Moon");
        dv.paragraph(link.name);
        const d = dv.duration("8 minutes");
        dv.paragraph(d && d.minutes);
        const parsed = dv.parse("2020-08-14");
        dv.paragraph(parsed instanceof Date ? parsed.toISOString().slice(0, 10) : "nope");
        """)
        XCTAssertTrue(h.contains("true true true"), h)
        XCTAssertTrue(h.contains("The Moon"), h)
        XCTAssertTrue(h.contains("8"), h)
        XCTAssertTrue(h.contains("2020-08-14"), h)
    }

    func testIOAndViewFromTempVault() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("onyx-dvjs-\(UUID().uuidString)")
        let views = root.appendingPathComponent("views/custom", isDirectory: true)
        try FileManager.default.createDirectory(at: views, withIntermediateDirectories: true)
        try "name,metal\nSun,Gold\nMoon,Silver\n".write(to: root.appendingPathComponent("planets.csv"), atomically: true, encoding: .utf8)
        try "dv.paragraph('view-arg-' + input.label);".write(to: views.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        try "p.view-color { color: #123; }".write(to: views.appendingPathComponent("view.css"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        var s = snap()
        s.root = root
        let path = "Knowledge/Astrology/Planets/Sun.md"
        func run(_ src: String) -> String {
            switch DataviewJS.run(src, in: s, from: path, now: now) {
            case .html(let h): return h
            case .error(let e): return "ERROR:" + e
            }
        }

        let io = run("""
        const text = await dv.io.load("Sun");
        dv.paragraph(text.includes("Gold") ? "loaded" : "missing");
        const rows = await dv.io.csv("planets.csv");
        dv.paragraph(rows.map(r => r.metal).join(","));
        dv.paragraph(dv.io.normalize("planets.csv"));
        await dv.view("views/custom", { label: "ok" });
        """)
        XCTAssertTrue(io.contains("loaded"), io)
        XCTAssertTrue(io.contains("Gold,Silver") || io.contains("Gold, Silver"), io)
        XCTAssertTrue(io.contains("planets.csv"), io)
        XCTAssertTrue(io.contains("view-arg-ok"), io)
        XCTAssertTrue(io.contains("<style>") && io.contains("view-color"), io)

        let escape = run("""
        const a = await dv.io.load("../../../../etc/passwd");
        const b = await dv.io.load("/etc/passwd");
        dv.paragraph(String(a) + " " + String(b) + " " + String(dv.io.normalize("../../etc/passwd")));
        """)
        XCTAssertTrue(escape.contains("undefined undefined undefined") || (escape.contains("undefined") && !escape.contains("root:")), escape)

        let hidden = run("""
        try { await dv.view(".hidden/view", {}); dv.paragraph("opened"); }
        catch (e) { dv.paragraph("hidden " + e); }
        """)
        XCTAssertTrue(hidden.contains("hidden"), hidden)
        XCTAssertFalse(hidden.contains("opened"), hidden)
    }

    func testDataviewAliasAndOfficialHeader() {
        let h = html("""
        dataview.header(3, "Planets");
        """)
        XCTAssertTrue(h.contains("<h3>Planets</h3>"), h)
    }

    /// A few real notes plus a pile of unrelated ones, so a folder query that
    /// serializes the whole vault shows up as extra materialized paths.
    func crowded(extra: Int = 80) -> VaultSnapshot {
        var s = VaultSnapshot(root: URL(fileURLWithPath: "/tmp/none"))
        let examples = [
            "Examples/A.md": """
            ---
            type: example
            order: 1
            due: 2026-11-21
            ---
            # A
            mood:: bright
            #planet
            [[B]]
            - [ ] Write the page
            """,
            "Examples/B.md": """
            ---
            type: example
            order: 2
            ---
            # B
            mood:: calm
            [[A]]
            """,
            "Examples/C.md": """
            ---
            type: note
            order: 3
            ---
            # C
            """,
        ]
        for (p, c) in examples {
            s.notes[p] = VaultSnapshot.makeRecord(rel: p, content: c, mtime: now, ctime: now, size: c.utf8.count)
        }
        for i in 0..<extra {
            let p = String(format: "Bulk/Note%03d.md", i)
            let c = "---\ntype: bulk\n---\n# N\(i)\n"
            s.notes[p] = VaultSnapshot.makeRecord(rel: p, content: c, mtime: now, ctime: now, size: c.utf8.count)
        }
        s.rebuildDerived()
        return s
    }

    func run(_ src: String, in s: VaultSnapshot, from path: String, index: DataviewJS.Index) -> String {
        switch DataviewJS.run(src, in: s, from: path, now: now, index: index) {
        case .html(let h): return h
        case .error(let e): return "ERROR:" + e
        }
    }

    func testSeveralBlocksAndInlineQueriesShareOneIndex() {
        let s = crowded()
        let index = DataviewJS.Index()
        let path = "Examples/A.md"
        let examples: Set<String> = ["Examples/A.md", "Examples/B.md", "Examples/C.md"]

        let table = run("""
        dv.table(["Name", "Mood"], dv.pages('"Examples"').where(p => p.type == "example").sortBy(p => p.order).map(p => [p.file.link, p.mood]))
        """, in: s, from: path, index: index)
        XCTAssertTrue(table.contains("bright"), table)
        XCTAssertTrue(table.contains("calm"), table)
        XCTAssertTrue(table.contains("internal-link"), table)
        XCTAssertFalse(table.contains(">C<") || table.contains(">C</"), table)
        XCTAssertEqual(index.materializedPaths, examples)

        let detail = run("""
        const a = dv.page("Examples/A");
        dv.list(dv.pages('"Examples"').sortBy(p => p.order).map(p => p.file.name));
        dv.paragraph(a.file.tasks[0].text);
        dv.paragraph(a.file.tasks[0].completed ? "done" : "open");
        const due = a.due;
        dv.paragraph(due instanceof Date ? (due.getFullYear() + "-" + String(due.getMonth()+1).padStart(2,"0") + "-" + String(due.getDate()).padStart(2,"0")) : "nodate");
        dv.paragraph((a.file.etags || []).join(" "));
        dv.paragraph("links:" + a.file.outlinks.map(l => l.name).join(","));
        dv.paragraph("mood:" + a.mood);
        dv.paragraph(String(dv.tryEvaluate("2 + order", { order: a.order })));
        dv.paragraph(dv.current().file.name);
        """, in: s, from: path, index: index)
        XCTAssertTrue(detail.contains("A"), detail)
        XCTAssertTrue(detail.contains("B"), detail)
        XCTAssertTrue(detail.contains("C"), detail)
        XCTAssertTrue(detail.contains("Write the page"), detail)
        XCTAssertTrue(detail.contains("open"), detail)
        XCTAssertTrue(detail.contains("2026-11-21"), detail)
        XCTAssertTrue(detail.contains("#planet"), detail)
        XCTAssertTrue(detail.contains("links:B"), detail)
        XCTAssertTrue(detail.contains("mood:bright"), detail)
        XCTAssertTrue(detail.contains(">3<") || detail.contains(">3</p>"), detail)
        XCTAssertTrue(detail.contains("A"), detail)
        XCTAssertFalse(detail.hasPrefix("ERROR:"), detail)
        // The second block, including dv.current() and dv.page(), reused the pages already built.
        XCTAssertEqual(index.materializedPaths, examples)

        let count = run("dv.paragraph(String(dv.pages('\"Examples\"').length))", in: s, from: path, index: index)
        XCTAssertTrue(count.contains("3"), count)
        let missing = run("dv.paragraph(String(dv.pages('\"DoesNotExist\"').length))", in: s, from: path, index: index)
        XCTAssertTrue(missing.contains("0"), missing)
        XCTAssertEqual(index.materializedPaths, examples)

        let inline = Dataview.rewriteInlineQueries(
            "Count: `$= dv.pages('\"Examples\"').length`",
            in: s, from: path, now: now, index: index)
        XCTAssertEqual(inline.html, ["3"])
        XCTAssertEqual(index.materializedPaths, examples, "inline `$=` must not serialize the vault again")

        let one = run("dv.paragraph(dv.page('Bulk/Note000').file.name)", in: s, from: path, index: index)
        XCTAssertTrue(one.contains("Note000"), one)
        XCTAssertEqual(index.materializedPaths, examples.union(["Bulk/Note000.md"]))
        XCTAssertFalse(index.materializedPaths.contains("Bulk/Note001.md"))
    }

    func testFullVaultPagesAreMaterializedOnce() {
        let s = crowded(extra: 40)
        let index = DataviewJS.Index()
        let path = "Examples/A.md"
        let first = run("dv.paragraph(String(dv.pages().length))", in: s, from: path, index: index)
        XCTAssertTrue(first.contains(String(s.notes.count)), first)
        XCTAssertEqual(index.materializedPaths, Set(s.notes.keys))
        let again = run("dv.paragraph(String(dv.pages().length))", in: s, from: path, index: index)
        XCTAssertTrue(again.contains(String(s.notes.count)), again)
        XCTAssertEqual(DataviewJS.evalInline("dv.pages().length", in: s, from: path, now: now, index: index), String(s.notes.count))
        XCTAssertEqual(index.materializedPaths.count, s.notes.count, "a second block and an inline `$=` must not rebuild page JSON")
    }

    func testPageLookupResolvesOneNote() {
        var s = snap()
        let other = "---\nmetal: Other\n---\n# Moon\n"
        s.notes["A/Moon.md"] = VaultSnapshot.makeRecord(rel: "A/Moon.md", content: other, mtime: now, ctime: now, size: other.utf8.count)
        for i in 0..<25 {
            let p = "Bulk/N\(i).md"
            let t = "# N\(i)\n"
            s.notes[p] = VaultSnapshot.makeRecord(rel: p, content: t, mtime: now, ctime: now, size: t.utf8.count)
        }
        s.rebuildDerived()
        let index = DataviewJS.Index()
        let from = "Knowledge/Astrology/Planets/Sun.md"
        XCTAssertEqual(DataviewJS.evalInline("dv.page('Moon').metal", in: s, from: from, now: now, index: index), "Other")
        XCTAssertEqual(index.materializedPaths, ["A/Moon.md"])
        XCTAssertEqual(DataviewJS.evalInline("dv.page('Knowledge/Astrology/Planets/Moon').metal", in: s, from: from, now: now, index: index), "Silver")
        XCTAssertEqual(index.materializedPaths, ["A/Moon.md", "Knowledge/Astrology/Planets/Moon.md"])
    }
}
