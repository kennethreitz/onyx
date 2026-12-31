import Foundation

/// Pure tab-strip operations shared between Workspace and unit tests.
public enum TabStrip {
    /// Auto-hide rule: a pane's tab bar is shown only when it holds 2 or more tabs.
    public static func shouldShowTabBar(tabCount: Int) -> Bool {
        tabCount >= 2
    }

    /// Insert a new tab immediately after the active tab and make it active.
    public static func open<T>(_ item: T, in tabs: [T], activeIndex: Int) -> (tabs: [T], activeIndex: Int) {
        var next = tabs
        if next.isEmpty {
            return ([item], 0)
        }
        let clamped = min(max(activeIndex, 0), next.count - 1)
        let insertAt = clamped + 1
        next.insert(item, at: insertAt)
        return (next, insertAt)
    }

    /// Insert immediately after the active tab without selecting the new tab.
    public static func openInBackground<T>(_ item: T, in tabs: [T], activeIndex: Int) -> (tabs: [T], activeIndex: Int) {
        let opened = open(item, in: tabs, activeIndex: activeIndex)
        if tabs.isEmpty { return opened }
        return (opened.tabs, min(max(activeIndex, 0), tabs.count - 1))
    }

    /// Close the tab at `index`. Returns nil when the pane has 1 or fewer tabs (closing the
    /// last tab is handled at the pane/window level).
    public static func close<T>(in tabs: [T], activeIndex: Int, at index: Int) -> (tabs: [T], activeIndex: Int, closed: T)? {
        guard tabs.count > 1, tabs.indices.contains(index) else { return nil }
        var next = tabs
        let closed = next.remove(at: index)
        let newActive: Int
        if index < activeIndex {
            newActive = activeIndex - 1
        } else if index == activeIndex {
            newActive = min(index, next.count - 1)
        } else {
            newActive = activeIndex
        }
        return (next, min(max(newActive, 0), next.count - 1), closed)
    }

    /// Close every tab except `keepIndex`. Returns closed tabs in left-to-right order.
    public static func closeOthers<T>(in tabs: [T], keeping keepIndex: Int) -> (tabs: [T], activeIndex: Int, closed: [T]) {
        guard tabs.indices.contains(keepIndex) else { return (tabs, max(0, min(keepIndex, tabs.count - 1)), []) }
        let kept = tabs[keepIndex]
        let closed = tabs.enumerated().compactMap { $0.offset == keepIndex ? nil : $0.element }
        return ([kept], 0, closed)
    }

    /// Close all tabs strictly to the right of `index`. Returns closed tabs in left-to-right order.
    public static func closeToRight<T>(in tabs: [T], activeIndex: Int, of index: Int) -> (tabs: [T], activeIndex: Int, closed: [T]) {
        guard tabs.indices.contains(index), index + 1 < tabs.count else {
            return (tabs, tabs.isEmpty ? 0 : min(max(activeIndex, 0), tabs.count - 1), [])
        }
        let kept = Array(tabs[...index])
        let closed = Array(tabs[(index + 1)...])
        let newActive = min(max(activeIndex, 0), kept.count - 1)
        return (kept, newActive, closed)
    }

    /// Duplicate the tab at `index` using `makeCopy`, inserting the copy right after `index`.
    public static func duplicate<T>(in tabs: [T], at index: Int, makeCopy: (T) -> T) -> (tabs: [T], activeIndex: Int)? {
        guard tabs.indices.contains(index) else { return nil }
        var next = tabs
        let copy = makeCopy(tabs[index])
        let insertAt = index + 1
        next.insert(copy, at: insertAt)
        return (next, insertAt)
    }

    /// Reorder a tab from `source` to `destination` while keeping `activeIndex` on the same tab.
    public static func reorder<T>(in tabs: [T], activeIndex: Int, from source: Int, to destination: Int) -> (tabs: [T], activeIndex: Int) {
        guard tabs.indices.contains(source), tabs.indices.contains(destination), source != destination else {
            return (tabs, tabs.isEmpty ? 0 : min(max(activeIndex, 0), tabs.count - 1))
        }
        var next = tabs
        let moved = next.remove(at: source)
        next.insert(moved, at: destination)
        let newActive: Int
        if activeIndex == source {
            newActive = destination
        } else if source < activeIndex && destination >= activeIndex {
            newActive = activeIndex - 1
        } else if source > activeIndex && destination <= activeIndex {
            newActive = activeIndex + 1
        } else {
            newActive = activeIndex
        }
        return (next, newActive)
    }

    /// Drag distance (points) before a press on a tab becomes a reorder drag.
    /// Smaller movements stay clicks, so selecting, closing, and middle-clicking still work.
    public static let reorderDragThreshold: Double = 5

    public static func dragExceedsThreshold(dx: Double, dy: Double, threshold: Double = reorderDragThreshold) -> Bool {
        (dx * dx + dy * dy) >= threshold * threshold
    }

    /// Insertion slot (0...count, the gap before tab slot) for a pointer x, given each tab's midpoint
    /// in strip order. Before a tab's midpoint inserts ahead of it; past the last midpoint appends.
    public static func insertionSlot(pointerX: Double, midpoints: [Double]) -> Int {
        for (i, mid) in midpoints.enumerated() where pointerX < mid {
            return i
        }
        return midpoints.count
    }

    /// Destination index for reorder when the tab at source is dropped into gap slot.
    /// Returns nil when the drop leaves the order unchanged (the gaps on either side of the dragged tab).
    public static func destinationIndex(from source: Int, insertionSlot slot: Int, count: Int) -> Int? {
        guard count > 0, (0..<count).contains(source), (0...count).contains(slot) else { return nil }
        if slot == source || slot == source + 1 { return nil }
        return slot > source ? slot - 1 : slot
    }

    // MARK: Moving a tab to another pane

    /// Where a dragged tab would land, given the pointer in window coordinates (top-left origin).
    public enum TabDropTarget: Equatable, Sendable {
        /// Inside the source pane: reorder within it, into gap `slot`.
        case reorder(slot: Int)
        /// Over another pane's visible tab strip: insert into gap `slot` of that pane.
        case insert(pane: Int, slot: Int)
        /// Over another pane's content (or a pane whose strip is hidden): append to that pane.
        case append(pane: Int)
    }

    /// A pane as the drop resolver sees it.
    public struct DropPane: Equatable, Sendable {
        /// Whole pane, including its tab strip and the titlebar area above it.
        public var frame: CGRect
        /// The visible tab strip, or nil when the strip is hidden (a single-tab pane, focus mode).
        public var stripFrame: CGRect?
        /// Midpoints (x) of the pane's tabs in strip order, window coordinates.
        public var tabMidpoints: [Double]
        /// Docked graph panes never hold note tabs.
        public var acceptsTabs: Bool

        public init(frame: CGRect, stripFrame: CGRect?, tabMidpoints: [Double], acceptsTabs: Bool = true) {
            self.frame = frame
            self.stripFrame = stripFrame
            self.tabMidpoints = tabMidpoints
            self.acceptsTabs = acceptsTabs
        }
    }

    /// Resolve a tab drag. Inside the source pane the drag reorders by x, as before, wherever the
    /// pointer is vertically. Over another note pane, the strip (when visible) picks an insertion
    /// gap and anywhere else appends. Outside every pane, or over a graph pane, nothing happens.
    public static func dropTarget(pointer: CGPoint, sourcePane: Int, panes: [DropPane]) -> TabDropTarget? {
        guard panes.indices.contains(sourcePane) else { return nil }
        if panes[sourcePane].frame.contains(pointer) {
            return .reorder(slot: insertionSlot(pointerX: Double(pointer.x), midpoints: panes[sourcePane].tabMidpoints))
        }
        guard let hit = panes.indices.first(where: { panes[$0].frame.contains(pointer) }) else { return nil }
        let pane = panes[hit]
        guard pane.acceptsTabs else { return nil }
        if let strip = pane.stripFrame, strip.contains(pointer), !pane.tabMidpoints.isEmpty {
            return .insert(pane: hit, slot: insertionSlot(pointerX: Double(pointer.x), midpoints: pane.tabMidpoints))
        }
        return .append(pane: hit)
    }

    /// Outcome of moving one tab into another pane.
    public struct PaneTabMove<T>: Equatable where T: Equatable {
        public var sourceTabs: [T]
        public var sourceActiveIndex: Int
        /// True when the source pane has no tabs left and should close.
        public var sourceEmptied: Bool
        public var targetTabs: [T]
        public var targetActiveIndex: Int
        /// True when the target already showed the same note, so the existing tab was focused
        /// and the dragged tab was dropped instead of inserted.
        public var focusedExisting: Bool
    }

    /// Move the tab at `sourceIndex` out of `sourceTabs` and into `targetTabs`.
    /// `insertionSlot` is a gap 0...targetTabs.count; nil appends.
    /// When `noteKey` gives the moved tab a key that a target tab already has, the first such
    /// target tab becomes active and nothing is inserted. The moved tab is otherwise made active.
    /// The source keeps its active tab when a different tab leaves; removing the active tab
    /// activates its right neighbor, or the new last tab.
    public static func moveBetweenPanes<T: Equatable>(
        sourceTabs: [T], sourceActiveIndex: Int, sourceIndex: Int,
        targetTabs: [T], targetActiveIndex: Int,
        insertionSlot: Int?,
        noteKey: (T) -> String?
    ) -> PaneTabMove<T>? {
        guard sourceTabs.indices.contains(sourceIndex) else { return nil }
        var source = sourceTabs
        let moved = source.remove(at: sourceIndex)
        let sourceActive: Int
        if source.isEmpty {
            sourceActive = 0
        } else if sourceIndex < sourceActiveIndex {
            sourceActive = sourceActiveIndex - 1
        } else if sourceIndex == sourceActiveIndex {
            sourceActive = min(sourceIndex, source.count - 1)
        } else {
            sourceActive = sourceActiveIndex
        }
        var target = targetTabs
        let targetActive: Int
        var focusedExisting = false
        if let key = noteKey(moved), let existing = target.firstIndex(where: { noteKey($0) == key }) {
            targetActive = existing
            focusedExisting = true
        } else {
            let slot = min(max(insertionSlot ?? target.count, 0), target.count)
            target.insert(moved, at: slot)
            targetActive = slot
        }
        return PaneTabMove(
            sourceTabs: source,
            sourceActiveIndex: source.isEmpty ? 0 : min(max(sourceActive, 0), source.count - 1),
            sourceEmptied: source.isEmpty,
            targetTabs: target,
            targetActiveIndex: targetActive,
            focusedExisting: focusedExisting
        )
    }

    /// Cycle tab index by `step` (+1 next, -1 previous) with wrap-around.
    public static func steppedIndex(current: Int, count: Int, step: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((current + step) % count + count) % count
    }

    /// Browser/VS Code style ⌘1–⌘9 tab jump: 1..8 selects tab 0..7 if present; 9 selects the last tab.
    public static func indexForNumberKey(_ digit: Int, count: Int) -> Int? {
        guard count > 0, (1...9).contains(digit) else { return nil }
        if digit == 9 { return count - 1 }
        let idx = digit - 1
        return idx < count ? idx : nil
    }
}

/// A recently closed tab for Reopen Closed Tab.
public struct ClosedTabRecord: Equatable, Sendable {
    public var path: String
    public var paneIndex: Int
    public var tabIndex: Int

    public init(path: String, paneIndex: Int = 0, tabIndex: Int = 0) {
        self.path = path
        self.paneIndex = paneIndex
        self.tabIndex = tabIndex
    }
}

/// Bounded LIFO stack of recently closed tabs.
public struct ClosedTabStack: Equatable, Sendable {
    public private(set) var items: [ClosedTabRecord] = []
    public let limit: Int

    public init(limit: Int = 50) {
        self.limit = max(1, limit)
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    public mutating func push(_ record: ClosedTabRecord) {
        items.append(record)
        if items.count > limit {
            items.removeFirst(items.count - limit)
        }
    }

    /// Pop the most recent record whose path satisfies `exists`, discarding stale entries.
    public mutating func popValid(existing: (String) -> Bool) -> ClosedTabRecord? {
        while let last = items.popLast() {
            if existing(last.path) { return last }
        }
        return nil
    }

    /// Update stored paths after rename/move.
    public mutating func remapPaths(_ map: (String) -> String) {
        for i in items.indices {
            items[i].path = map(items[i].path)
        }
    }

    /// Remove records matching a predicate (e.g. deleted notes or folders).
    public mutating func removeAll(where shouldRemove: (String) -> Bool) {
        items.removeAll { shouldRemove($0.path) }
    }

    public mutating func clear() {
        items.removeAll()
    }
}
