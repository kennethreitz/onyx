import AppKit
import WebKit
import OnyxCore

/// Readers currently on screen, so the Back/Forward scroll monitor can ask
/// whether the pointer is over a horizontally scrollable diagram, table, or code block.
@MainActor
final class ReaderHScrollRegistry {
    static let shared = ReaderHScrollRegistry()
    private let readers = NSHashTable<ReaderView.Coordinator>.weakObjects()

    func add(_ reader: ReaderView.Coordinator) {
        readers.add(reader)
    }

    static func regions(from raw: Any?) -> [ReaderHScrollRegion] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let x = num(item["x"]), let y = num(item["y"]),
                  let w = num(item["w"]), let h = num(item["h"]),
                  let left = num(item["left"]), let max = num(item["max"]) else { return nil }
            return ReaderHScrollRegion(x: x, y: y, width: w, height: h, scrollLeft: left, maxScroll: max)
        }
    }

    private static func num(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    /// True when this horizontal scroll should be delivered to the reader
    /// rather than consumed to start Back/Forward swipe tracking.
    func contentCanScroll(_ event: NSEvent) -> Bool {
        guard let window = event.window else { return false }
        for reader in readers.allObjects {
            guard let webView = reader.webView, webView.window === window,
                  !webView.isHiddenOrHasHiddenAncestor else { continue }
            let local = webView.convert(event.locationInWindow, from: nil)
            guard webView.bounds.contains(local) else { continue }
            var x = local.x
            var y = webView.isFlipped ? local.y : webView.bounds.height - local.y
            let mag = webView.magnification
            if mag > 0, mag != 1 {
                x /= mag
                y /= mag
            }
            return ReaderHScrollRouting.contentCanScroll(reader.hscrollRegions, at: CGPoint(x: x, y: y), scrollingDeltaX: event.scrollingDeltaX)
        }
        return false
    }
}
