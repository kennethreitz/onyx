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

    /// Test override for the modifier keys held during a drag.
    static var modifierOverride: (() -> NSEvent.ModifierFlags)?

    static var dropCommandHeld: Bool {
        (modifierOverride?() ?? NSEvent.modifierFlags).intersection(.deviceIndependentFlagsMask).contains(.command)
    }

    static func isInternal(_ sender: NSDraggingInfo) -> Bool {
        if let view = sender.draggingSource as? NSView, source === view { return true }
        return sender.draggingPasteboard.availableType(from: [.onyxTreePaths, .onyxVaultPaths, .onyxBookmarkID]) != nil
    }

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
        SidebarBlockedFeedback.clear()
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
        SidebarBlockedFeedback.clear()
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


/// Feedback drawn directly over the hovered drop target, in the file tree or Bookmarks.
@MainActor
enum SidebarBlockedFeedback {
    enum Kind: Equatable { case holdCommand, invalid }
    private(set) static var overlay: SidebarBlockedOverlay?

    static func show(_ kind: Kind, on view: NSView) {
        if overlay?.superview !== view {
            overlay?.removeFromSuperview()
            let o = SidebarBlockedOverlay(frame: view.bounds)
            o.autoresizingMask = [.width, .height]
            view.addSubview(o)
            overlay = o
        }
        if overlay?.kind != kind {
            overlay?.kind = kind
            overlay?.needsDisplay = true
        }
        NSCursor.operationNotAllowed.set()
    }

    static func clear(from view: NSView? = nil) {
        if let view, overlay?.superview !== view { return }
        guard let o = overlay else { return }
        o.removeFromSuperview()
        overlay = nil
        NSCursor.arrow.set()
    }

    static func kind(on view: NSView) -> Kind? {
        overlay?.superview === view ? overlay?.kind : nil
    }
}

final class SidebarBlockedOverlay: NSView {
    var kind: SidebarBlockedFeedback.Kind = .holdCommand
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 5, dy: 0.6)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        Theme.warn.withAlphaComponent(0.08).setFill()
        shape.fill()
        Theme.warn.withAlphaComponent(0.55).setStroke()
        shape.lineWidth = 1.2
        shape.stroke()

        let text = kind == .holdCommand ? "Hold ⌘" : ""
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: Theme.muted,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = 9
        let height: CGFloat = 17
        let width = text.isEmpty ? height : 6 + iconSize + 4 + ceil(textSize.width) + 6
        let badge = NSRect(x: max(bounds.minX, bounds.maxX - 10 - width),
                           y: bounds.midY - height / 2, width: width, height: height)
        let capsule = NSBezierPath(roundedRect: badge, xRadius: height / 2, yRadius: height / 2)
        Theme.paper.withAlphaComponent(0.96).setFill()
        capsule.fill()
        Theme.border.setStroke()
        capsule.lineWidth = 0.8
        capsule.stroke()

        let config = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [Theme.warn]))
        if let icon = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Drop unavailable")?
            .withSymbolConfiguration(config) {
            let x = text.isEmpty ? badge.midX - iconSize / 2 : badge.minX + 6
            icon.draw(in: NSRect(x: x, y: badge.midY - iconSize / 2, width: iconSize, height: iconSize),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if !text.isEmpty {
            (text as NSString).draw(at: NSPoint(x: badge.minX + 6 + iconSize + 4,
                                                y: badge.midY - textSize.height / 2), withAttributes: attrs)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? {
        kind == .holdCommand ? "Hold Command to drop" : "Cannot drop here"
    }
}
