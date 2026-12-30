import XCTest
@testable import OnyxCore

final class SplitLayoutTests: XCTestCase {
    func testEncodeDecodeRoundTrip() {
        let layout = SplitLayout(
            axis: .horizontal,
            ratios: [0.35, 0.65],
            panes: [SplitLayout.Pane(path: "Home.md"), SplitLayout.Pane(path: "Daily/2026-11-20.md")],
            focused: 1
        )
        let data = layout.encoded()
        XCTAssertNotNil(data)
        let back = SplitLayout.decode(data!)
        XCTAssertEqual(back, layout)

        // Stable keys, so an older build can still read this.
        let json = try! JSONSerialization.jsonObject(with: data!) as! [String: Any]
        XCTAssertEqual(json["axis"] as? String, "horizontal")
        XCTAssertEqual(json["focused"] as? Int, 1)
        XCTAssertEqual((json["ratios"] as? [Double])?.count, 2)
        XCTAssertEqual((json["panes"] as? [[String: Any]])?.count, 2)
    }

    func testDecodeRejectsGarbage() {
        XCTAssertNil(SplitLayout.decode(Data()))
        XCTAssertNil(SplitLayout.decode(Data("not json".utf8)))
        XCTAssertNil(SplitLayout.decode(Data("{\"axis\":1}".utf8)))
    }

    func testDecodeGraphPane() {
        let src = SplitLayout(
            axis: .vertical,
            ratios: [0.5, 0.5],
            panes: [SplitLayout.Pane(path: "Home.md"), SplitLayout.Pane(path: nil, isGraph: true)],
            focused: 0
        )
        XCTAssertEqual(SplitLayout.decode(src.encoded()!), src)
    }

    func testClampLiftsATooSmallPane() {
        // 0.1 of 1000.8 available would be 100pt; floor is 240.
        let r = PaneRatios.clamped([0.1, 0.9], total: 1000.8)
        let sizes = PaneRatios.sizes(r, total: 1000.8)
        XCTAssertEqual(sizes[0], 240, accuracy: 0.01)
        XCTAssertEqual(sizes[1], 760, accuracy: 0.01)
        XCTAssertEqual(r[0] + r[1], 1, accuracy: 0.0001)
        XCTAssertEqual(r[0], 240 / 1000, accuracy: 0.0001)
    }

    func testClampShrinksFloorWhenWindowIsTight() {
        let r = PaneRatios.clamped([0.2, 0.8], total: 400.8)
        let sizes = PaneRatios.sizes(r, total: 400.8)
        XCTAssertEqual(sizes[0], 200, accuracy: 0.01)
        XCTAssertEqual(sizes[1], 200, accuracy: 0.01)
        XCTAssertEqual(r[0], 0.5, accuracy: 0.0001)
    }

    func testClampSingleAndEmpty() {
        XCTAssertEqual(PaneRatios.clamped([], count: 0, total: 1000), [])
        XCTAssertEqual(PaneRatios.clamped([0.3, 0.7], count: 1, total: 1000), [1])
    }

    func testSanitizeDropsMissingNotesAndClamps() {
        let raw = SplitLayout(
            axis: .vertical,
            ratios: [0.1, 0.2, 0.7],
            panes: [
                SplitLayout.Pane(path: "Gone.md"),
                SplitLayout.Pane(path: "Home.md"),
                SplitLayout.Pane(path: "Kept.md"),
            ],
            focused: 0  // the missing note; should land on Home
        )
        let out = raw.sanitized(existing: { $0 != "Gone.md" }, total: 1000.8)
        XCTAssertEqual(out?.axis, .vertical)
        XCTAssertEqual(out?.panes.map(\.path), ["Home.md", "Kept.md"])
        XCTAssertEqual(out?.focused, 0)
        let sizes = PaneRatios.sizes(out!.ratios, total: 1000.8)
        XCTAssertEqual(sizes[0], 240, accuracy: 0.5)  // 0.2 of leftover would be under the floor
        XCTAssertEqual(sizes[1], 760, accuracy: 0.5)
    }

    func testSanitizeOneSurvivorDropsTheSplit() {
        let raw = SplitLayout(
            axis: .horizontal,
            ratios: [0.5, 0.5],
            panes: [SplitLayout.Pane(path: "Home.md"), SplitLayout.Pane(path: "Gone.md")],
            focused: 1
        )
        let out = raw.sanitized(existing: { $0 == "Home.md" }, total: 800)
        XCTAssertEqual(out?.panes.map(\.path), ["Home.md"])
        XCTAssertEqual(out?.ratios, [1])
        XCTAssertEqual(out?.focused, 0)
        XCTAssertEqual(out?.axis, .horizontal)
    }

    func testSanitizeNilWhenNothingRemains() {
        let raw = SplitLayout(
            axis: .vertical,
            ratios: [0.5, 0.5],
            panes: [SplitLayout.Pane(path: "A.md"), SplitLayout.Pane(path: nil, isGraph: true)],
            focused: 0
        )
        XCTAssertNil(raw.sanitized(existing: { _ in false }, total: 1000))
    }

    func testSanitizeSkipsAFocusedGraph() {
        let raw = SplitLayout(
            axis: .vertical,
            ratios: [0.5, 0.5],
            panes: [SplitLayout.Pane(path: "Home.md"), SplitLayout.Pane(path: nil, isGraph: true)],
            focused: 1
        )
        let out = raw.sanitized(existing: { $0 == "Home.md" }, total: 1000)
        XCTAssertEqual(out?.focused, 0)
        XCTAssertEqual(out?.panes.count, 2)
        XCTAssertEqual(out?.panes[1].isGraph, true)
    }

    func testSessionPersistenceSkipsTestAndShotHooks() {
        let notes = "/Users/kennethreitz/Notes"
        XCTAssertTrue(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_SHOT_QUIET": "1"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_NO_DEFAULT_VAULT": "1"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_TYPE_TEST": "/tmp/script"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_KEY_SELFTEST": "1"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_SCROLL_TEST": "4"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: ["ONYX_OPEN_SETTINGS": "1"], arguments: ["Onyx"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx", "--split", "vertical"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx", "--pane-ratios", "0.3,0.7"], vaultPath: notes))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx"], vaultPath: "/tmp/onyx-vault"))
        XCTAssertFalse(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx"], vaultPath: "/private/tmp/demo"))
        // --vault on a real path is fine; only /tmp vaults and hooks are skipped.
        XCTAssertTrue(SessionPersistence.isEnabled(environment: [:], arguments: ["Onyx", "--vault", notes], vaultPath: notes))
    }

    func testLegacySinglePathPaneJSONDecodesIntoOneTabPane() {
        let legacyJSON = """
        {"axis":"vertical","ratios":[0.5,0.5],"panes":[{"path":"Home.md","isGraph":false},{"path":"Notes/A.md","isGraph":false}],"focused":1}
        """.data(using: .utf8)!
        let decoded = SplitLayout.decode(legacyJSON)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.panes.count, 2)
        XCTAssertEqual(decoded?.panes[0].tabs, [SplitLayout.Tab(path: "Home.md", isGraph: false)])
        XCTAssertEqual(decoded?.panes[0].activeTab, 0)
        XCTAssertEqual(decoded?.panes[1].tabs, [SplitLayout.Tab(path: "Notes/A.md", isGraph: false)])
        XCTAssertEqual(decoded?.panes[1].path, "Notes/A.md")
        XCTAssertEqual(decoded?.focused, 1)
    }

    func testMultiTabRoundTripAndSanitize() {
        let layout = SplitLayout(
            axis: .vertical,
            ratios: [0.5, 0.5],
            panes: [
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "Missing.md"),
                    SplitLayout.Tab(path: "Home.md"),
                    SplitLayout.Tab(path: "Notes/A.md"),
                ], activeTab: 2),
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "Gone.md"),
                ], activeTab: 0),
            ],
            focused: 0
        )
        let data = layout.encoded()!
        let decoded = SplitLayout.decode(data)!
        XCTAssertEqual(decoded, layout)

        // Sanitizing drops missing tabs, remaps activeTab, and drops empty panes.
        let clean = decoded.sanitized(existing: { $0 == "Home.md" || $0 == "Notes/A.md" }, total: 1000)!
        XCTAssertEqual(clean.panes.count, 1)
        XCTAssertEqual(clean.panes[0].tabs.map(\.path), ["Home.md", "Notes/A.md"])
        XCTAssertEqual(clean.panes[0].activeTab, 1)
        XCTAssertEqual(clean.panes[0].path, "Notes/A.md")
    }

    func testReorderedTabOrderSurvivesEncodeAndRestore() {
        // User dragged C in front of A, and B stayed active.
        let layout = SplitLayout(
            axis: .vertical,
            ratios: [1],
            panes: [
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "C.md"),
                    SplitLayout.Tab(path: "A.md"),
                    SplitLayout.Tab(path: "B.md"),
                ], activeTab: 2),
            ],
            focused: 0
        )
        let decoded = SplitLayout.decode(layout.encoded()!)!
        XCTAssertEqual(decoded.panes[0].tabs.map(\.path), ["C.md", "A.md", "B.md"])
        XCTAssertEqual(decoded.panes[0].activeTab, 2)
        let restored = decoded.sanitized(existing: { _ in true }, total: 1000)!
        XCTAssertEqual(restored.panes[0].tabs.map(\.path), ["C.md", "A.md", "B.md"])
        XCTAssertEqual(restored.panes[0].activeTab, 2)
        XCTAssertEqual(restored.panes[0].path, "B.md")
    }

    func testRestoreSkipsMissingTabsAndKeepsActiveNote() {
        let layout = SplitLayout(
            axis: .horizontal,
            ratios: [0.4, 0.6],
            panes: [
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "Gone.md"),
                    SplitLayout.Tab(path: "A.md"),
                    SplitLayout.Tab(path: "B.md"),
                ], activeTab: 2),
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "C.md"),
                    SplitLayout.Tab(path: "Missing.md"),
                    SplitLayout.Tab(path: "D.md"),
                ], activeTab: 1),
            ],
            focused: 1
        )
        let decoded = SplitLayout.decode(layout.encoded()!)!
        let restored = decoded.sanitized(existing: { ["A.md", "B.md", "C.md", "D.md"].contains($0) }, total: 1200)!
        XCTAssertEqual(restored.panes.count, 2)
        XCTAssertEqual(restored.panes[0].tabs.map(\.path), ["A.md", "B.md"])
        XCTAssertEqual(restored.panes[0].tabs[restored.panes[0].activeTab].path, "B.md")
        // The active tab of pane 1 was deleted, so the nearest surviving tab before it stays active.
        XCTAssertEqual(restored.panes[1].tabs.map(\.path), ["C.md", "D.md"])
        XCTAssertEqual(restored.panes[1].tabs[restored.panes[1].activeTab].path, "C.md")
        XCTAssertEqual(restored.focused, 1)
        XCTAssertEqual(restored.axis, .horizontal)
    }

    func testRestoreDropsAPaneWhoseTabsAreAllMissing() {
        let layout = SplitLayout(
            axis: .vertical,
            ratios: [0.5, 0.5],
            panes: [
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "Gone.md"),
                    SplitLayout.Tab(path: "AlsoGone.md"),
                ], activeTab: 1),
                SplitLayout.Pane(tabs: [
                    SplitLayout.Tab(path: "Keep.md"),
                    SplitLayout.Tab(path: "Other.md"),
                ], activeTab: 1),
            ],
            focused: 0
        )
        let restored = layout.sanitized(existing: { $0 == "Keep.md" || $0 == "Other.md" }, total: 1000)!
        XCTAssertEqual(restored.panes.count, 1)
        XCTAssertEqual(restored.panes[0].tabs.map(\.path), ["Keep.md", "Other.md"])
        XCTAssertEqual(restored.panes[0].activeTab, 1)
        XCTAssertEqual(restored.focused, 0)
        XCTAssertEqual(restored.ratios, [1])
    }

}
