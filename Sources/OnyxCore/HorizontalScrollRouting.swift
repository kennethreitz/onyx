import Foundation
import CoreGraphics

/// One horizontally scrollable region in a reader, in the web view's CSS pixels
/// (viewport coordinates, origin at the top left).
public struct ReaderHScrollRegion: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Current horizontal scroll offset.
    public var scrollLeft: Double
    /// Maximum horizontal scroll offset (scrollWidth - clientWidth).
    public var maxScroll: Double

    public init(x: Double, y: Double, width: Double, height: Double, scrollLeft: Double, maxScroll: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scrollLeft = scrollLeft
        self.maxScroll = maxScroll
    }

    public func contains(_ point: CGPoint) -> Bool {
        point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
    }
}

/// Decides whether a horizontal trackpad scroll should reach the reader
/// instead of starting Back/Forward swipe tracking.
public enum ReaderHScrollRouting {
    /// `scrollingDeltaX` uses AppKit's sign: positive moves the content to the
    /// right, which decreases `scrollLeft`. The value already includes the
    /// user's natural-scrolling setting.
    ///
    /// Returns true when the pointer is over a horizontally scrollable region
    /// that can still move in the gesture's direction. At that region's edge,
    /// or when nothing scrollable is under the pointer, returns false so the
    /// existing swipe navigation can run.
    public static func contentCanScroll(_ regions: [ReaderHScrollRegion], at point: CGPoint, scrollingDeltaX: Double) -> Bool {
        let hits = regions.filter { $0.contains(point) && $0.maxScroll > 1 }
        guard let inner = hits.min(by: { $0.width * $0.height < $1.width * $1.height }) else { return false }
        if scrollingDeltaX > 0 {
            // Content moves right: scrollLeft decreases.
            return inner.scrollLeft > 1
        }
        if scrollingDeltaX < 0 {
            // Content moves left: scrollLeft increases.
            return inner.scrollLeft < inner.maxScroll - 1
        }
        return inner.scrollLeft > 1 || inner.scrollLeft < inner.maxScroll - 1
    }
}
