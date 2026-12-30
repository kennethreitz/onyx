import AppKit
import SwiftUI
import OnyxCore

/// Bookmarks at the top of the file sidebar. Always shown so a note can be
/// dropped here even when the list is still empty.
struct BookmarksSection: View {
    @Bindable var ws: Workspace
    @State private var headerArmed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(Motion.quick) { ws.setBookmarksExpanded(!ws.bookmarksExpanded) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(ws.bookmarksExpanded ? 90 : 0))
                        .foregroundStyle(Color.faint)
                        .frame(width: 12)
                    Text("BOOKMARKS")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Color.faint)
                    Spacer(minLength: 0)
                    if leafCount > 0 {
                        Text("\(leafCount)")
                            .font(.system(size: TypeScale.caption).monospacedDigit())
                            .foregroundStyle(Color.faint)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: Radius.control)
                    .fill(headerArmed ? Color.cursorBlue.opacity(0.12) : Color.clear)
                    .padding(.horizontal, 5)
            )
            .overlay {
                if headerArmed {
                    RoundedRectangle(cornerRadius: Radius.control)
                        .stroke(Color.cursorBlue.opacity(0.55), lineWidth: 1.2)
                        .padding(.horizontal, 5)
                }
            }
            .overlay {
                BookmarksDropCatcher(ws: ws, parent: nil, before: nil) { headerArmed = $0 }
            }
            .help("Bookmarks from this vault, shared with Obsidian")

            if ws.bookmarksExpanded {
                BookmarksList(ws: ws, items: ws.bookmarkStore.items, parent: nil, depth: 0)
                if ws.bookmarkStore.items.isEmpty {
                    BookmarksEmptyDrop(ws: ws, parent: nil)
                }
                BookmarksAppendTarget(ws: ws, parent: nil, visibleWhenEmpty: false)
            }
        }
        Divider().overlay(Color.hairline).padding(.vertical, 4)
    }

    var leafCount: Int { countLeaves(ws.bookmarkStore.items) }
    func countLeaves(_ items: [BookmarkItem]) -> Int {
        items.reduce(0) { $0 + ($1.isGroup ? countLeaves($1.items ?? []) : 1) }
    }
}

struct BookmarksList: View {
    @Bindable var ws: Workspace
    var items: [BookmarkItem]
    var parent: UUID?
    var depth: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                BookmarkRow(ws: ws, item: item, parent: parent, depth: depth)
            }
        }
    }
}

struct BookmarkRow: View {
    @Bindable var ws: Workspace
    var item: BookmarkItem
    var parent: UUID?
    var depth: Int
    @State private var hover = false
    @State private var groupOpen = true
    @State private var dropArmed = false

    var isCurrent: Bool {
        switch item.type {
        case "file": return item.path == ws.currentPath && BookmarkSubpath.normalize(item.subpath) == nil
        case "folder": return item.path == ws.selectedFolder
        default: return false
        }
    }

    var dropParent: UUID? { item.isGroup ? item.id : parent }
    var dropBefore: UUID? { item.isGroup ? nil : item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if item.isGroup {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(groupOpen ? 90 : 0))
                        .foregroundStyle(Color.faint)
                        .frame(width: 12)
                } else if let symbol = symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.faint)
                        .frame(width: 12)
                } else {
                    Spacer().frame(width: 12)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayTitle)
                        .font(.system(size: 12.5, weight: item.isGroup ? .medium : .regular))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    if let detail = item.displayDetail, !item.isGroup {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.faint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 13 + 8)
            .padding(.trailing, 8)
            .padding(.vertical, item.displayDetail == nil || item.isGroup ? 3 : 4)
            .frame(minHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: Radius.control)
                    .fill(dropArmed ? Color.cursorBlue.opacity(0.12) : Color.ink.opacity(isCurrent ? 0.08 : (hover ? 0.04 : 0)))
                    .padding(.horizontal, 5)
            )
            .overlay {
                if dropArmed {
                    RoundedRectangle(cornerRadius: Radius.control)
                        .stroke(Color.cursorBlue.opacity(0.55), lineWidth: 1.2)
                        .padding(.horizontal, 5)
                }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .contextMenu { menu }
            .overlay {
                BookmarksDropCatcher(
                    ws: ws,
                    parent: dropParent,
                    before: dropBefore,
                    itemID: item.id,
                    dragTitle: item.displayTitle,
                    onClick: { flags in activate(command: flags.contains(.command)) }
                ) { dropArmed = $0 }
            }

            if item.isGroup, groupOpen {
                BookmarksList(ws: ws, items: item.items ?? [], parent: item.id, depth: depth + 1)
            }
        }
    }

    var symbol: String? {
        switch item.type {
        case "folder": return "folder"
        case "search": return "magnifyingglass"
        case "url": return "link"
        case "graph": return "point.3.connected.trianglepath.dotted"
        case "file" where BookmarkSubpath.normalize(item.subpath) != nil: return "text.alignleft"
        default: return nil
        }
    }

    func activate(command: Bool = false) {
        switch BookmarkActivation.action(type: item.type, command: command) {
        case .toggleGroup:
            withAnimation(Motion.quick) { groupOpen.toggle() }
        case .open:
            ws.openBookmark(item)
        case .openInNewPane:
            ws.openBookmark(item, inNewPane: true)
        }
    }

    @ViewBuilder var menu: some View {
        if !item.isGroup {
            Button("Open") { ws.openBookmark(item) }
            if item.type == "file" {
                Button("Open in New Tab") { ws.openBookmark(item, inNewTab: true) }
            }
        }
        Button("Remove Bookmark") { ws.removeBookmark(id: item.id) }
        if let path = item.path, item.type == "file" || item.type == "folder" {
            Divider()
            let folderNote = item.type == "folder" ? FolderIndex.notePath(forFolder: path).flatMap { ws.snapshot?.notes[$0] != nil ? $0 : nil } : nil
            FileMenu(ws: ws, path: path, isFolder: item.type == "folder", folderNote: folderNote)
        }
    }
}

/// Drop at the end of a list to append.
struct BookmarksAppendTarget: View {
    @Bindable var ws: Workspace
    var parent: UUID?
    var visibleWhenEmpty: Bool = true
    @State private var dropArmed = false
    var body: some View {
        if visibleWhenEmpty || !ws.bookmarkStore.items.isEmpty || parent != nil {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 10)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control)
                        .fill(dropArmed ? Color.cursorBlue.opacity(0.12) : Color.clear)
                        .padding(.horizontal, 5)
                )
                .overlay {
                    if dropArmed {
                        RoundedRectangle(cornerRadius: Radius.control)
                            .stroke(Color.cursorBlue.opacity(0.55), lineWidth: 1.2)
                            .padding(.horizontal, 5)
                    }
                }
                .overlay {
                    BookmarksDropCatcher(ws: ws, parent: parent, before: nil) { dropArmed = $0 }
                }
        }
    }
}

/// Visible empty-list drop zone: "Drop notes here".
struct BookmarksEmptyDrop: View {
    @Bindable var ws: Workspace
    var parent: UUID?
    @State private var dropArmed = false
    var body: some View {
        Text("Drop notes here")
            .font(.system(size: 11.5).italic())
            .foregroundStyle(Color.faint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 24)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Radius.control)
                    .fill(dropArmed ? Color.cursorBlue.opacity(0.12) : Color.clear)
                    .padding(.horizontal, 5)
            )
            .overlay {
                if dropArmed {
                    RoundedRectangle(cornerRadius: Radius.control)
                        .stroke(Color.cursorBlue.opacity(0.55), lineWidth: 1.2)
                        .padding(.horizontal, 5)
                }
            }
            .contentShape(Rectangle())
            .overlay {
                BookmarksDropCatcher(ws: ws, parent: parent, before: nil) { dropArmed = $0 }
            }
    }
}

/// AppKit click, reorder, and drop target for Bookmarks rows. SwiftUI's
/// `.draggable` was swallowing taps, and leftover drag-pasteboard types on the
/// drop overlay could steal a click after a previous drag. A row click is
/// deferred until mouse-up; a ⌘-drag to reorder or move starts only after 4pt of movement.
/// File-tree, Finder, search, and backlinks drops still pin a note here.
struct BookmarksDropCatcher: NSViewRepresentable {
    var ws: Workspace
    var parent: UUID?
    var before: UUID?
    var itemID: UUID? = nil
    var dragTitle: String? = nil
    var onClick: ((NSEvent.ModifierFlags) -> Void)? = nil
    var onArmed: (Bool) -> Void

    func makeNSView(context: Context) -> Catcher {
        let v = Catcher()
        v.registerForDraggedTypes(Catcher.dropTypes)
        v.apply(self)
        return v
    }
    func updateNSView(_ v: Catcher, context: Context) { v.apply(self) }

    final class Catcher: NSView, NSDraggingSource {
        static let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        static let fileTypes: [NSPasteboard.PasteboardType] = [
            .onyxTreePaths, .onyxVaultPaths, .fileURL, filenames,
        ]
        static let dropTypes: [NSPasteboard.PasteboardType] = fileTypes + [.onyxBookmarkID]

        var ws: Workspace?
        var parent: UUID?
        var before: UUID?
        var itemID: UUID?
        var dragTitle: String?
        var onClick: ((NSEvent.ModifierFlags) -> Void)?
        var onArmed: ((Bool) -> Void)?
        private var pointer = TreePointerSession()
        private var pendingClick: NSEvent?
        private var pendingID: UUID?
        private var armed = false {
            didSet { if armed != oldValue { onArmed?(armed) } }
        }

        func apply(_ s: BookmarksDropCatcher) {
            ws = s.ws
            parent = s.parent
            before = s.before
            itemID = s.itemID
            dragTitle = s.dragTitle
            onClick = s.onClick
            onArmed = s.onArmed
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard containsSidebarPoint(point) else { return nil }
            let e = NSApp.currentEvent
            let pb = NSPasteboard(name: .drag)
            let live = SidebarDrag.isActive
                ? SidebarDrag.accepts(ws)
                : (Self.hasDrop(pb) && !SidebarDrag.isFinishedDrag(pb))
            let claims = BookmarkPointerHit.claimsHit(
                isRow: onClick != nil,
                isLeftMouseDown: e?.type == .leftMouseDown,
                isLeftMouseUp: e?.type == .leftMouseUp,
                isControlClick: e?.modifierFlags.contains(.control) == true,
                mouseButtonHeld: NSEvent.pressedMouseButtons & 1 != 0,
                eventIsDrag: e?.type == .leftMouseDragged,
                pasteboardHasDrop: live
            )
            return claims ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            if SidebarDrag.isActive { SidebarDrag.finish(cancelled: true) }
            pointer.cancel()
            pendingClick = nil
            if event.modifierFlags.contains(.control) {
                nextResponder?.mouseDown(with: event)
                return
            }
            guard onClick != nil else { return }
            // Bookmark clicks fire on release. Any drag shows a preview;
            // dropping requires ⌘.
            _ = pointer.mouseDown(deferClick: true, canDrag: itemID != nil)
            pendingClick = event
            pendingID = itemID
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pendingClick, let id = itemID else { return }
            guard pendingID == id else {
                pointer.cancel()
                pendingClick = nil
                return
            }
            let distance = TreePointerSession.distanceSquared(from: start.locationInWindow, to: event.locationInWindow)
            guard pointer.mouseDragged(distanceSquared: distance) == .startDrag else { return }
            pendingClick = nil
            guard !start.modifierFlags.contains(.control) else { pointer.cancel(); return }
            beginReorderDrag(id: id, event: event)
        }

        override func mouseUp(with event: NSEvent) {
            let fire = pointer.mouseUp() == .clickNow
            let start = pendingClick
            pendingClick = nil
            if fire, let start {
                // A plain press that moved away from the row is not a click.
                if !SidebarDrag.isCommand(start.modifierFlags),
                   TreePointerSession.distanceSquared(from: start.locationInWindow, to: event.locationInWindow) >= TreePointerSession.dragThresholdSquared,
                   !bounds.contains(convert(event.locationInWindow, from: nil)) {
                    return
                }
                onClick?(start.modifierFlags)
            }
        }

        override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                pointer.cancel()
                pendingClick = nil
                armed = false
            }
            super.viewWillMove(toWindow: newWindow)
        }

        private func beginReorderDrag(id: UUID, event: NSEvent) {
            guard let ws, let bookmark = ws.bookmarkStore.item(id: id) else { pointer.cancel(); return }
            var paths: [String] = []
            if let root = ws.root, let path = bookmark.path, !path.isEmpty,
               bookmark.type == "file" || bookmark.type == "folder",
               ws.renamingPath == nil,
               FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
                paths = [path]
            }
            let img = Self.previewImage(title: dragTitle ?? "Bookmark")
            let loc = convert(event.locationInWindow, from: nil)
            let root = ws.root
            let items = SidebarDrag.items(paths: paths, urlForPath: { root?.appendingPathComponent($0) }, image: img, at: loc, bookmarkID: id)
            if !paths.isEmpty { ws.beginTreeDrag(paths) }
            SidebarDrag.start(from: self, items: items, event: event, source: self, workspace: ws) { [weak self, weak ws] in
                self?.pointer.cancel()
                self?.pendingClick = nil
                self?.armed = false
                ws?.endTreeDrag()
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            SidebarDrag.operations(for: context)
        }
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            SidebarDrag.finish(source: self, cancelled: operation.isEmpty)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
        override func draggingExited(_ sender: NSDraggingInfo?) {
            armed = false
            SidebarBlockedFeedback.clear(from: self)
        }
        override func wantsPeriodicDraggingUpdates() -> Bool { true }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            canDrop(sender) && (!SidebarDrag.isInternal(sender) || SidebarDrag.dropCommandHeld)
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            armed = false
            SidebarBlockedFeedback.clear(from: self)
            guard let ws, acceptsSource(sender) else { return false }
            guard !SidebarDrag.isInternal(sender) || SidebarDrag.dropCommandHeld else { return false }
            let pb = sender.draggingPasteboard
            if let id = Self.bookmarkID(from: pb) {
                guard id != itemID else { return false }
                ws.moveBookmark(id: id, parent: parent, before: before)
                return true
            }
            guard let paths = items(from: pb), !paths.isEmpty else { return false }
            ws.bookmarkDropped(paths: paths, parent: parent, before: before)
            return true
        }
        override func draggingEnded(_ sender: NSDraggingInfo) {
            armed = false
            SidebarBlockedFeedback.clear(from: self)
        }

        private func hover(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard acceptsSource(sender) else {
                armed = false
                SidebarBlockedFeedback.clear(from: self)
                return []
            }
            let mask = sender.draggingSourceOperationMask
            let op: NSDragOperation
            if let id = Self.bookmarkID(from: sender.draggingPasteboard) {
                op = id != itemID ? SidebarDrag.preferredOperation(mask, [.move, .generic, .copy]) : []
                if id == itemID {
                    armed = false
                    SidebarBlockedFeedback.show(.invalid, on: self)
                    return []
                }
            } else {
                let ok = !(items(from: sender.draggingPasteboard)?.isEmpty ?? true)
                // Pinning doesn't move the file. Accept .move as well so a source
                // that only offers moving can still pin a note here.
                op = ok ? SidebarDrag.preferredOperation(mask, [.copy, .link, .generic, .move]) : []
            }
            if !op.isEmpty, SidebarDrag.isInternal(sender), !SidebarDrag.dropCommandHeld {
                armed = false
                SidebarBlockedFeedback.show(.holdCommand, on: self)
                return []
            }
            SidebarBlockedFeedback.clear(from: self)
            armed = !op.isEmpty
            return op
        }

        private func canDrop(_ sender: NSDraggingInfo) -> Bool {
            guard acceptsSource(sender) else { return false }
            if let id = Self.bookmarkID(from: sender.draggingPasteboard) { return id != itemID }
            return !(items(from: sender.draggingPasteboard)?.isEmpty ?? true)
        }

        private func acceptsSource(_ sender: NSDraggingInfo) -> Bool {
            let pb = sender.draggingPasteboard
            let internalPayload = pb.availableType(from: [.onyxTreePaths, .onyxVaultPaths, .onyxBookmarkID]) != nil
            if internalPayload || sender.draggingSource != nil {
                return SidebarDrag.accepts(sender, workspace: ws)
            }
            return true
        }

        private func items(from pb: NSPasteboard) -> [(path: String, isFolder: Bool)]? {
            guard let ws else { return nil }
            let tree = pb.string(forType: .onyxTreePaths) ?? pb.string(forType: .onyxVaultPaths)
            return VaultFileDrop.items(treePaths: tree, urls: Self.urls(from: pb), vaultRoot: ws.root) { path, url in
                Self.isFolder(path, url: url, ws: ws)
            }
        }

        static func hasDrop(_ pb: NSPasteboard) -> Bool {
            pb.availableType(from: dropTypes) != nil
        }

        static func bookmarkID(from pb: NSPasteboard) -> UUID? {
            if let s = pb.string(forType: .onyxBookmarkID) { return UUID(uuidString: s) }
            return pb.pasteboardItems?.compactMap { item in
                item.string(forType: .onyxBookmarkID).flatMap(UUID.init(uuidString:))
            }.first
        }

        static func urls(from pb: NSPasteboard) -> [URL] {
            if let objs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !objs.isEmpty {
                return objs
            }
            if let names = pb.propertyList(forType: filenames) as? [String], !names.isEmpty {
                return names.map { URL(fileURLWithPath: $0) }
            }
            var urls: [URL] = []
            for item in pb.pasteboardItems ?? [] {
                if let s = item.string(forType: .fileURL) {
                    if let url = URL(string: s), url.isFileURL {
                        urls.append(url)
                    } else if s.hasPrefix("/") {
                        urls.append(URL(fileURLWithPath: s))
                    }
                }
            }
            return urls
        }

        static func isFolder(_ path: String, url: URL?, ws: Workspace) -> Bool {
            if ws.snapshot?.folders.contains(path) == true { return true }
            if let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return true }
            if let root = ws.root {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDir) {
                    return isDir.boolValue
                }
            }
            return false
        }

        static func previewImage(title: String) -> NSImage {
            let font = NSFont.systemFont(ofSize: 12.5)
            let attr = NSAttributedString(string: title, attributes: [
                .font: font,
                .foregroundColor: NSColor.labelColor,
            ])
            let textSize = attr.size()
            let size = NSSize(width: min(textSize.width + 16, 260), height: 24)
            let img = NSImage(size: size)
            img.lockFocus()
            attr.draw(at: NSPoint(x: 8, y: (size.height - textSize.height) / 2))
            img.unlockFocus()
            img.isTemplate = false
            return img
        }
    }
}

extension NSPasteboard.PasteboardType {
    static let onyxVaultPaths = NSPasteboard.PasteboardType("app.onyx.vault-paths")
    static let onyxBookmarkID = NSPasteboard.PasteboardType("org.kennethreitz.onyx.bookmark-id")
}
