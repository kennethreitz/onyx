import AppKit
import SwiftUI
import XCTest
import OnyxCore
@testable import Onyx

/// Gives a synthetic scroll event a window and a location within that window.
private final class WindowScrollEvent: NSEvent {
    nonisolated(unsafe) static var target: NSWindow?
    nonisolated(unsafe) static var point: NSPoint = .zero
    override var window: NSWindow? { Self.target }
    override var windowNumber: Int { Self.target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { Self.point }
}

@MainActor
final class SettingsScrollTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var dir: URL!
    private var ws: Workspace!

    override func setUp() async throws {
        _ = NSApplication.shared
        setenv("ONYX_NO_GIT", "1", 1)
        setenv("ONYX_NO_SYNC", "1", 1)
        setenv("ONYX_NO_STARTUP_GRAPH", "1", 1)
        setenv("ONYX_UPDATE_LINKS", "skip", 1)
        ScrollMonitorCapture.install()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-settings-scroll-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "text".write(to: dir.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
        ws = Workspace()
        ws.open(vault: dir, restoreSplits: false)
        for _ in 0..<100 where ws.snapshot == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(ws.snapshot)
    }

    override func tearDown() async throws {
        for w in windows {
            w.contentView = nil
            w.orderOut(nil)
            w.close()
        }
        windows = []
        pump()
        WindowScrollEvent.target = nil
        ScrollMonitorCapture.uninstall()
        ws.closeVault()
        ws = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func pump(_ seconds: Double = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func window<V: View>(_ view: V, size: NSSize = NSSize(width: 560, height: 560)) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view)
        w.contentView = host
        if !(V.self == GraphView.self) {
            let fitting = host.fittingSize
            if fitting.width > 0, fitting.height > 0 { w.setContentSize(fitting) }
        }
        w.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        windows.append(w)
        pump()
        if V.self == GraphView.self {
            for _ in 0..<50 where ws.graphStore.atlasEscapesToFit == nil {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                pump(0.05)
            }
            XCTAssertNotNil(ws.graphStore.atlasEscapesToFit, "Graph did not appear")
        }
        return w
    }

    private func scrolls(_ v: NSView) -> [NSScrollView] {
        ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap { scrolls($0) }
    }

    private func scroll(_ w: NSWindow?, precise: Bool = false) -> NSEvent {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                         wheelCount: 1, wheel1: precise ? -100 : -5, wheel2: 0, wheel3: 0)!
        let e = NSEvent(cgEvent: cg)!
        WindowScrollEvent.target = w
        WindowScrollEvent.point = NSPoint(x: 200, y: (w?.contentView?.bounds.height ?? 560) - 200)
        object_setClass(e, WindowScrollEvent.self)
        return e
    }

    private func pages() -> [(SettingsTab, AnyView)] {
        [
            (.general, AnyView(GeneralSettingsPage(ws: ws))),
            (.files, AnyView(FilesSettingsPage(ws: ws))),
            (.daily, AnyView(DailySettingsPage(ws: ws))),
            (.editor, AnyView(EditorSettingsPage(ws: ws))),
            (.linter, AnyView(LinterSettingsPage())),
            (.shortcuts, AnyView(ShortcutsSettingsPage())),
            (.reading, AnyView(ReadingSettingsPage(ws: ws))),
            (.graph, AnyView(GraphSettingsPage(ws: ws))),
            (.sync, AnyView(SyncSettingsPage(ws: ws))),
            (.updates, AnyView(UpdatesSettingsPage()))
        ]
    }

    func testDockedGraphOnlyCapturesScrollingInItsOwnWindow() throws {
        try checkGraph(docked: true)
    }

    func testOverlayGraphOnlyCapturesScrollingInItsOwnWindow() throws {
        try checkGraph(docked: false)
    }

    private func checkGraph(docked: Bool) throws {
        ws.overlay = docked ? .none : .graph
        let main = window(GraphView(ws: ws, docked: docked), size: NSSize(width: 900, height: 700))
        let settings = window(ShortcutsSettingsPage())
        let settingsScroll = try XCTUnwrap(scrolls(try XCTUnwrap(settings.contentView)).first)

        for precise in [false, true] {
            ws.graphStore.zoomReport = "unchanged"
            let before = settingsScroll.contentView.bounds.origin.y
            let e = scroll(settings, precise: precise)
            let forwarded = dispatch(e)
            XCTAssertTrue(forwarded === e, "Settings scrolling must pass through the graph monitor")
            if let forwarded { settingsScroll.scrollWheel(with: forwarded) }
            pump(0.05)
            XCTAssertEqual(ws.graphStore.zoomReport, "unchanged", "Settings scrolling must not move the graph")
            XCTAssertGreaterThan(settingsScroll.contentView.bounds.origin.y, before)

            ws.graphStore.zoomReport = "unchanged"
            let windowless = scroll(nil, precise: precise)
            XCTAssertTrue(dispatch(windowless) === windowless)
            XCTAssertEqual(ws.graphStore.zoomReport, "unchanged", "Windowless events must not move the graph")

            ws.graphStore.zoomReport = "unchanged"
            XCTAssertNil(dispatch(scroll(main, precise: precise)), "The graph must consume its own scrolling")
            XCTAssertNotEqual(ws.graphStore.zoomReport, "unchanged", "Scrolling over the graph must still move it")
        }
    }

    /// Invokes the scroll-wheel monitors that the graph installed. AppKit does not
    /// guarantee the order of local monitors, so observing NSApp delivery is unreliable.
    private func dispatch(_ event: NSEvent) -> NSEvent? {
        XCTAssertFalse(ScrollMonitorCapture.entries.isEmpty, "No graph scroll monitor installed")
        var current: NSEvent? = event
        for entry in ScrollMonitorCapture.entries {
            guard let e = current else { break }
            current = entry.handler(e)
        }
        return current
    }

    func testEverySettingsPageScrollsWithoutMovingTheGraph() throws {
        let main = window(GraphView(ws: ws, docked: true), size: NSSize(width: 900, height: 700))
        let all = pages()
        XCTAssertEqual(Set(all.map { $0.0 }), Set(SettingsTab.allCases))
        for (tab, page) in all {
            let w = window(page)
            w.identifier = NSUserInterfaceItemIdentifier("onyx-settings")
            let content = try XCTUnwrap(w.contentView)
            let s = try XCTUnwrap(scrolls(content).first, "\(tab.title) has no scroll view")
            let doc = try XCTUnwrap(s.documentView)
            let point = content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.midY), to: content.superview)
            let hit = content.hitTest(point)
            XCTAssertTrue(hit === s || hit?.enclosingScrollView === s, "\(tab.title) does not receive scrolling")

            for precise in [false, true] {
                ws.graphStore.zoomReport = "unchanged"
                let e = scroll(w, precise: precise)
                XCTAssertTrue(dispatch(e) === e, "\(tab.title) scrolling was captured")
                XCTAssertEqual(ws.graphStore.zoomReport, "unchanged", "\(tab.title) scrolling moved the graph")
            }
            if doc.frame.height > s.contentView.bounds.height + 1 {
                let before = s.contentView.bounds.origin.y
                s.scrollWheel(with: scroll(w, precise: true))
                pump(0.05)
                XCTAssertGreaterThan(s.contentView.bounds.origin.y, before, "\(tab.title) did not scroll")
            }
            w.contentView = nil
            w.orderOut(nil)
        }
        ws.graphStore.zoomReport = "unchanged"
        XCTAssertNil(dispatch(scroll(main)))
        XCTAssertNotEqual(ws.graphStore.zoomReport, "unchanged")
    }
}

private typealias ScrollHandler = @convention(block) (NSEvent) -> NSEvent?

private final class ScrollMonitorCapture: NSObject {
    nonisolated(unsafe) static var entries: [(monitor: AnyObject, handler: ScrollHandler)] = []
    nonisolated(unsafe) static var installed = false

    static let addOriginal = class_getClassMethod(NSEvent.self, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:"))!
    static let removeOriginal = class_getClassMethod(NSEvent.self, NSSelectorFromString("removeMonitor:"))!
    static let addHook = class_getClassMethod(ScrollMonitorCapture.self, #selector(ScrollMonitorCapture.add(mask:handler:)))!
    static let removeHook = class_getClassMethod(ScrollMonitorCapture.self, #selector(ScrollMonitorCapture.remove(_:)))!

    static func install() {
        guard !installed else { return }
        entries = []
        method_exchangeImplementations(addOriginal, addHook)
        method_exchangeImplementations(removeOriginal, removeHook)
        installed = true
    }

    static func uninstall() {
        guard installed else { return }
        method_exchangeImplementations(addOriginal, addHook)
        method_exchangeImplementations(removeOriginal, removeHook)
        installed = false
        entries = []
    }

    @objc(addWithMask:handler:)
    class func add(mask: UInt64, handler: @escaping ScrollHandler) -> AnyObject? {
        // After exchanging implementations, calling the hook selector calls the original method.
        let call = unsafeBitCast(method_getImplementation(addHook), to: (@convention(c) (AnyObject, Selector, UInt64, ScrollHandler) -> AnyObject?).self)
        let monitor = call(NSEvent.self, NSSelectorFromString("addWithMask:handler:"), mask, handler)
        if let monitor, mask & NSEvent.EventTypeMask.scrollWheel.rawValue != 0 {
            entries.append((monitor, handler))
        }
        return monitor
    }

    @objc(remove:)
    class func remove(_ monitor: AnyObject) {
        entries.removeAll { $0.monitor === monitor }
        let call = unsafeBitCast(method_getImplementation(removeHook), to: (@convention(c) (AnyObject, Selector, AnyObject) -> Void).self)
        call(NSEvent.self, NSSelectorFromString("remove:"), monitor)
    }
}
