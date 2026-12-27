import AppKit
import SwiftUI
import OnyxCore

/// Shared state for a sidebar drag. The source is retained until AppKit ends or
/// cancels the session, even if scrolling or switching tabs removes its row.
@MainActor
enum SidebarDrag {
    private(set) static var source: NSView?
    private(set) static weak var workspace: Workspace?
    private(set) static var root: URL?
    private static var cleanup: (() -> Void)?
    private static var originalTab: SidebarTab?
    private static var switchedTab = false
    private static var finishedPasteboardChange: Int?

    static func isFinishedDrag(_ pb: NSPasteboard) -> Bool {
        finishedPasteboardChange == pb.changeCount
    }

    /// Lets tests observe the native session without entering AppKit's drag loop.
    static var sessionOverride: ((NSView, [NSDraggingItem], NSEvent, NSDraggingSource) -> Void)?

    static var isActive: Bool { source != nil }

    static func isCommand(_ flags: NSEvent.ModifierFlags) -> Bool {
        let f = flags.intersection(.deviceIndependentFlagsMask)
        return f.contains(.command) && !f.contains(.control)
    }

    static func operations(for context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication: return [.copy, .link, .generic]
        default: return [.move, .copy, .link, .generic]
        }
    }

    static func preferredOperation(_ mask: NSDragOperation, _ choices: [NSDragOperation]) -> NSDragOperation {
        for choice in choices where mask.contains(choice) { return choice }
        return []
    }

    static func items(paths: [String], urlForPath: (String) -> URL?, image: NSImage, at loc: NSPoint, bookmarkID: UUID? = nil) -> [NSDraggingItem] {
        let size = image.size
        var result: [NSDraggingItem] = []
        let count = max(paths.count, bookmarkID == nil ? 0 : 1)
        for i in 0..<count {
            let pb = NSPasteboardItem()
            if i == 0 {
                if !paths.isEmpty { pb.setString(paths.joined(separator: "\n"), forType: .onyxTreePaths) }
                if let bookmarkID { pb.setString(bookmarkID.uuidString, forType: .onyxBookmarkID) }
            }
            if i < paths.count, let url = urlForPath(paths[i]) {
                pb.setString(url.absoluteString, forType: .fileURL)
            }
            let item = NSDraggingItem(pasteboardWriter: pb)
            if i == 0 {
                item.draggingFrame = NSRect(x: loc.x - 16, y: loc.y - size.height / 2, width: size.width, height: size.height)
                item.imageComponentsProvider = {
                    let c = NSDraggingImageComponent(key: .icon)
                    c.contents = image
                    c.frame = NSRect(origin: .zero, size: size)
                    return [c]
                }
            } else {
                item.draggingFrame = NSRect(x: loc.x - 16, y: loc.y - size.height / 2, width: 1, height: 1)
            }
            result.append(item)
        }
        return result
    }

    static func start(from view: NSView, items: [NSDraggingItem], event: NSEvent, source dragSource: NSDraggingSource,
                      workspace ws: Workspace?, cleanup end: @escaping () -> Void) {
        if source != nil { finish(cancelled: true) }
        source = view
        workspace = ws
        root = ws?.root
        cleanup = end
        originalTab = ws?.sidebarTab
        switchedTab = false
        GraphPreviewController.shared.close()
        if let sessionOverride {
            sessionOverride(view, items, event, dragSource)
        } else {
            _ = view.beginDraggingSession(with: items, event: event, source: dragSource)
        }
    }

    static func finish(source view: NSView? = nil, cancelled: Bool = false) {
        if let view, source !== view { return }
        guard source != nil else { return }
        finishedPasteboardChange = NSPasteboard(name: .drag).changeCount
        let end = cleanup
        let ws = workspace
        let tab = originalTab
        let restore = cancelled && switchedTab
        source = nil
        workspace = nil
        root = nil
        cleanup = nil
        originalTab = nil
        switchedTab = false
        end?()
        if restore, let ws, let tab { ws.sidebarTab = tab }
    }

    static func switchTab(to tab: SidebarTab, in ws: Workspace) {
        guard isActive, accepts(ws), ws.sidebarTab != tab else { return }
        switchedTab = true
        ws.clearTreeDropTarget()
        ws.sidebarTab = tab
    }

    /// Internal drags may only change the vault and workspace they came from.
    static func accepts(_ ws: Workspace?) -> Bool {
        guard isActive else { return false }
        guard let workspace else { return true }
        guard let ws else { return false }
        return workspace === ws && workspace.root == root
    }

    static func accepts(_ sender: NSDraggingInfo, workspace ws: Workspace?) -> Bool {
        guard let view = sender.draggingSource as? NSView else {
            // External Finder drags are handled by Bookmarks only.
            return sender.draggingSource == nil
        }
        return source === view && accepts(ws)
    }
}

extension NSView {
    /// hitTest receives a point in the superview's coordinates.
    func containsSidebarPoint(_ point: NSPoint) -> Bool {
        guard !isHidden, alphaValue > 0 else { return false }
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return false }
        // Don't claim clicks on the part of a row scrolled out of view.
        if window != nil, !visibleRect.isEmpty, !visibleRect.contains(local) { return false }
        return true
    }
}

/// Hovering a dragged note over the Files or Bookmarks tab opens that panel,
/// so a note can be moved or pinned from Search, Recent, Tags, Links, or Outline.
struct SidebarTabDropCatcher: NSViewRepresentable {
    var ws: Workspace
    var tab: SidebarTab

    func makeNSView(context: Context) -> Catcher {
        let v = Catcher()
        v.registerForDraggedTypes([.onyxTreePaths, .onyxBookmarkID])
        updateNSView(v, context: context)
        return v
    }
    func updateNSView(_ v: Catcher, context: Context) {
        v.ws = ws
        v.tab = tab
    }
    static func dismantleNSView(_ v: Catcher, coordinator: ()) { v.cancel() }

    final class Catcher: NSView {
        weak var ws: Workspace?
        var tab: SidebarTab = .files
        private var timer: Timer?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard containsSidebarPoint(point), SidebarDrag.isActive, SidebarDrag.accepts(ws) else { return nil }
            return self
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let ws, SidebarDrag.accepts(sender, workspace: ws) else { return [] }
            cancel()
            if ws.sidebarTab != tab {
                let t = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let ws = self.ws else { return }
                        self.timer = nil
                        SidebarDrag.switchTab(to: self.tab, in: ws)
                    }
                }
                timer = t
                RunLoop.main.add(t, forMode: .common)
                RunLoop.main.add(t, forMode: .eventTracking)
            }
            return []
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
        override func draggingExited(_ sender: NSDraggingInfo?) { cancel() }
        override func draggingEnded(_ sender: NSDraggingInfo) { cancel() }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { cancel(); return false }

        func cancel() {
            timer?.invalidate()
            timer = nil
        }
    }
}
