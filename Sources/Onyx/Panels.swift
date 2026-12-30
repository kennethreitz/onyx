import SwiftUI
import OnyxCore

/// The shared look of every summoned surface: paper, a hairline, a soft shadow.
/// `floating` marks a summoned surface that hovers over the page (palettes, sync log, find &
/// replace, the focus-mode toast, first-run hints, the conflict banner): those get Liquid Glass on
/// macOS 26+. Docked panels (`pinned`) and large reading overlays (version history) stay solid.
struct PanelChrome: ViewModifier {
    var pinned: Bool
    var floating = false
    func body(content: Content) -> some View {
        if floating && !pinned {
            content.floatingGlass(radius: Radius.panel, fallback: .secondaryPaper,
                                  stroke: (.hairline, 0.8), shadow: (0.10, 18, 8))
        } else {
            content
                .background(Color.secondaryPaper)
                .clipShape(RoundedRectangle(cornerRadius: pinned ? 0 : Radius.panel, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: pinned ? 0 : Radius.panel, style: .continuous).strokeBorder(Color.hairline, lineWidth: pinned ? 0 : 0.8))
                .shadow(color: .black.opacity(pinned ? 0 : 0.10), radius: 18, x: 0, y: 8)
        }
    }
}
extension View {
    func panelChrome(pinned: Bool = false, floating: Bool = false) -> some View { modifier(PanelChrome(pinned: pinned, floating: floating)) }
}

/// Empty states share one quiet voice: a line of italic serif, and an optional hint of what fills it.
struct QuietEmpty: View {
    var title: String
    var hint: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title).font(Theme.serif(13.5, italic: true)).foregroundStyle(Color.muted)
            if let hint { Text(hint).font(.system(size: TypeScale.caption)).foregroundStyle(Color.faint).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 14).padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelHeader<Tab: Identifiable & Hashable>: View {
    var tabs: [Tab]
    @Binding var selection: Tab
    var symbol: (Tab) -> String
    var label: (Tab) -> String
    @Binding var pinned: Bool
    var onPin: ((Bool) -> Void)? = nil
    var showsPin: Bool = true
    var accessory: AnyView? = nil
    var dragWorkspace: Workspace? = nil
    var body: some View {
        // tabs compress (28pt → 17pt each) so the header still fits a 140pt sidebar
        HStack(spacing: 1) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { _, t in
                Button { withAnimation(Motion.quick) { selection = t } } label: {
                    Image(systemName: symbol(t))
                        .font(.system(size: 12.5, weight: selection == t ? .semibold : .regular))
                        .frame(minWidth: 17, idealWidth: 28, maxWidth: 28, minHeight: 24, maxHeight: 24)
                        .foregroundStyle(selection == t ? Color.ink : Color.control)
                        .background(selection == t ? Color.ink.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: Radius.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay {
                    if let ws = dragWorkspace, let tab = t as? SidebarTab, tab == .files || tab == .bookmarks {
                        SidebarTabDropCatcher(ws: ws, tab: tab)
                    }
                }
                .help(label(t))
            }
            Spacer(minLength: 0)
            if let accessory { accessory }
            if showsPin {
                Button { withAnimation(Motion.layout) { pinned.toggle() }; onPin?(pinned) } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 11)).foregroundStyle(Color.control).frame(width: 20, height: 24)
                }.buttonStyle(.plain).help(pinned ? "Unpin" : "Pin (three-pane layout)")
            }
        }
        .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 4)
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Bindable var ws: Workspace
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tabs: SidebarTab.allCases, selection: $ws.sidebarTab, symbol: \.symbol, label: \.title, pinned: $ws.sidebarPinned,
                        showsPin: false, accessory: ws.sidebarTab == .files ? AnyView(SortMenu(ws: ws)) : nil, dragWorkspace: ws)

            Divider().overlay(Color.hairline)
            Group {
                switch ws.sidebarTab {
                case .files: FileTreeView(ws: ws)
                case .search: SearchPanel(ws: ws)
                case .recent: PathList(ws: ws, paths: ws.recent.filter { ws.snapshot?.notes[$0] != nil || ws.snapshot?.attachments[$0] != nil }, empty: "Nothing opened yet.", hint: "Notes you open land here, newest first.")
                case .bookmarks: BookmarksPanel(ws: ws)
                case .tags: TagsPanel(ws: ws)
                case .links: LinksPane(ws: ws)
                case .git: GitPanel(ws: ws)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if ws.sidebarTab == .files, let snap = ws.snapshot {
                Divider().overlay(Color.hairline)
                HStack {
                    Text("\(snap.notes.count) notes").font(.system(size: 10.5)).foregroundStyle(Color.faint)
                    Spacer()
                    Button { ws.newNote() } label: { Image(systemName: "square.and.pencil") }.buttonStyle(.plain).foregroundStyle(Color.muted).help("New note (⌘N)").accessibilityIdentifier("new-note-button")
                    Button { ws.newFolder() } label: { Image(systemName: "folder.badge.plus") }.buttonStyle(.plain).foregroundStyle(Color.muted).help("New folder (⇧⌘N)")
                }.padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
    }
}

/// A transparent AppKit view that receives left clicks and reports the event's own
/// modifier flags. SwiftUI's onTapGesture often doesn't fire for ⌘-click on macOS,
/// and reading NSEvent.modifierFlags in the gesture callback can miss the key
/// because the callback runs after the event has ended.
struct TreeClickCatcher: NSViewRepresentable {
    var path: String
    var isFolder: Bool = false
    /// When true, the view only participates in an in-flight ⌘-drag (the empty area at the
    /// bottom of the tree, used as a vault-root drop zone). Clicks pass through.
    var dropOnly: Bool = false
    /// Other sidebar lists: capture presses for dragging, and deliver a click on release.
    var commandOnly: Bool = false
    /// An embedded control that keeps its own clicks (the Link button in Links).
    var excludedRect: CGRect = .zero
    var ws: Workspace? = nil
    /// Leading strip reserved for the disclosure chevron (0 for files). Clicks here
    /// toggle expansion and are not treated as a row activation, so a folder with
    /// an index note can still be collapsed.
    var chevronWidth: CGFloat = 0
    var onChevron: (() -> Void)? = nil
    var onClick: (NSEvent.ModifierFlags) -> Void
    var onCommandDrag: ((String) -> [String])? = nil
    var onMoveDrag: (([String]) -> Void)? = nil
    var urlForPath: ((String) -> URL?)? = nil
    var isFolderPath: ((String) -> Bool)? = nil
    var onDragHover: ((String, Bool) -> Bool)? = nil
    var onDrop: ((String, Bool) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    func makeNSView(context: Context) -> Catcher {
        let v = Catcher()
        if !commandOnly { v.registerForDraggedTypes([.onyxTreePaths]) }
        v.apply(self)
        return v
    }
    func updateNSView(_ v: Catcher, context: Context) { v.apply(self) }

    final class Catcher: NSView, NSDraggingSource {
        static var moving = false
        static let pasteboardType = NSPasteboard.PasteboardType.onyxTreePaths

        var path = ""
        var isFolder = false
        var dropOnly = false
        var commandOnly = false
        var excludedRect: CGRect = .zero
        weak var ws: Workspace?
        var onClick: ((NSEvent.ModifierFlags) -> Void)?
        var onChevron: (() -> Void)?
        var chevronWidth: CGFloat = 0
        var onCommandDrag: ((String) -> [String])?
        var onMoveDrag: (([String]) -> Void)?
        var urlForPath: ((String) -> URL?)?
        var isFolderPath: ((String) -> Bool)?
        var onDragHover: ((String, Bool) -> Bool)?
        var onDrop: ((String, Bool) -> Void)?
        var onDragEnded: (() -> Void)?
        private var pendingClick: NSEvent?
        private var pendingPath = ""
        private var pendingRoot: URL?
        private var pointer = TreePointerSession()

        func apply(_ s: TreeClickCatcher) {
            if path != s.path || ws !== s.ws {
                pointer.cancel()
                pendingClick = nil
            }
            path = s.path
            isFolder = s.isFolder
            dropOnly = s.dropOnly
            commandOnly = s.commandOnly
            excludedRect = s.excludedRect
            ws = s.ws
            onClick = s.onClick
            onChevron = s.onChevron
            chevronWidth = s.chevronWidth
            onCommandDrag = s.onCommandDrag
            onMoveDrag = s.onMoveDrag
            urlForPath = s.urlForPath
            isFolderPath = s.isFolderPath
            onDragHover = s.onDragHover
            onDrop = s.onDrop
            onDragEnded = s.onDragEnded
            let id = s.dropOnly ? "tree-root-drop" : (s.commandOnly ? "note-drag:\(s.path)" : "tree-row:\(s.path)")
            identifier = NSUserInterfaceItemIdentifier(id)
            setAccessibilityIdentifier(id)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        /// Steal only a plain left mouse-down (including ⌘/⇧). Right-click, control-click,
        /// and hover pass through so the SwiftUI context menu and onHover keep working.
        /// During a tree-move drag, stay in the hit path so we can highlight and accept the drop.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard containsSidebarPoint(point) else { return nil }
            let e = NSApp.currentEvent
            if !commandOnly, Self.moving, e?.type != .leftMouseDown { return self }
            if dropOnly { return nil }
            guard let e else { return nil }
            if e.type == .leftMouseDown && !e.modifierFlags.contains(.control) {
                if commandOnly && !excludedRect.isEmpty {
                    let local = superview.map { convert(point, from: $0) } ?? point
                    let top = isFlipped ? local.y - bounds.minY : bounds.maxY - local.y
                    if excludedRect.contains(CGPoint(x: local.x - bounds.minX, y: top)) { return nil }
                }
                return self
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            if SidebarDrag.isActive { SidebarDrag.finish(cancelled: true) }
            pointer.cancel()
            pendingClick = nil
            if dropOnly { return }
            if event.modifierFlags.contains(.control) {
                nextResponder?.mouseDown(with: event)
                return
            }
            let loc = convert(event.locationInWindow, from: nil)
            if chevronWidth > 0 && loc.x < chevronWidth {
                onChevron?()
                return
            }
            let command = SidebarDrag.isCommand(event.modifierFlags)
            let canDrag = onCommandDrag != nil
            // Preserve a multi-selection until we know whether this plain press
            // is a click or a drag of the selected rows.
            let preserveSelection = !commandOnly && !event.modifierFlags.contains(.shift)
                && ws?.treeSelection.isMulti == true && ws?.treeSelection.contains(path) == true
            let deferClick = commandOnly || ((command || preserveSelection) && canDrag)
            switch pointer.mouseDown(deferClick: deferClick, canDrag: canDrag) {
            case .clickNow:
                onClick?(event.modifierFlags)
                if canDrag { rememberPress(event) }
            case .deferClick:
                rememberPress(event)
            }
        }

        private func rememberPress(_ event: NSEvent) {
            pendingClick = event
            pendingPath = path
            pendingRoot = ws?.root
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pendingClick, let onCommandDrag else { return }
            let distance = TreePointerSession.distanceSquared(from: start.locationInWindow, to: event.locationInWindow)
            guard pointer.mouseDragged(distanceSquared: distance) == .startDrag else { return }
            pendingClick = nil
            guard !start.modifierFlags.contains(.control), pendingPath == path else { pointer.cancel(); return }
            if let ws, ws.root != pendingRoot { pointer.cancel(); return }
            let paths = onCommandDrag(pendingPath)
            guard !paths.isEmpty else { pointer.cancel(); return }
            let workspace = ws
            let ended = onDragEnded
            onMoveDrag?(paths)
            beginDrag(paths: paths, event: event, workspace: workspace, ended: ended)
        }

        override func mouseUp(with event: NSEvent) {
            let fire = pointer.mouseUp() == .clickNow
            let start = pendingClick
            pendingClick = nil
            if fire, let start {
                if commandOnly {
                    let local = convert(event.locationInWindow, from: nil)
                    guard bounds.contains(local) else { return }
                }
                onClick?(start.modifierFlags)
            }
        }

        override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                pointer.cancel()
                pendingClick = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        private func beginDrag(paths: [String], event: NSEvent, workspace: Workspace?, ended: (() -> Void)?) {
            let img = TreeDragPreview.image(paths: paths, isFolder: isFolderPath ?? { _ in false })
            let loc = convert(event.locationInWindow, from: nil)
            let urls = urlForPath
            let items = SidebarDrag.items(paths: paths, urlForPath: { urls?($0) }, image: img, at: loc)
            Self.moving = true
            SidebarDrag.start(from: self, items: items, event: event, source: self, workspace: workspace) { [weak self] in
                self?.pointer.cancel()
                self?.pendingClick = nil
                Self.moving = false
                if let workspace { workspace.endTreeDrag() } else { ended?() }
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            SidebarDrag.operations(for: context)
        }
        // ⌘ enables sidebar dragging. Don't let AppKit filter the allowed operations
        // down to .generic while that key is held.
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            SidebarDrag.finish(source: self, cancelled: operation.isEmpty)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
        override func draggingExited(_ sender: NSDraggingInfo?) {
            SidebarBlockedFeedback.clear(from: self)
            if !commandOnly { ws?.clearTreeDropTarget(leaving: path, isFolder: isFolder) }
        }
        override func draggingEnded(_ sender: NSDraggingInfo) {
            SidebarBlockedFeedback.clear(from: self)
            if !commandOnly { ws?.clearTreeDropTarget(leaving: path, isFolder: isFolder) }
        }
        override func wantsPeriodicDraggingUpdates() -> Bool { true }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            !hover(sender).isEmpty
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { SidebarBlockedFeedback.clear(from: self) }
            guard valid(sender), let onDrop else { return false }
            guard SidebarDrag.dropCommandHeld else {
                ws?.clearTreeDropTarget()
                return false
            }
            guard onDragHover?(path, isFolder) ?? false else {
                ws?.clearTreeDropTarget()
                return false
            }
            onDrop(path, isFolder)
            return true
        }

        private func hover(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard valid(sender) else {
                SidebarBlockedFeedback.clear(from: self)
                return []
            }
            let op = SidebarDrag.preferredOperation(sender.draggingSourceOperationMask, [.move, .generic])
            guard !op.isEmpty else {
                SidebarBlockedFeedback.clear(from: self)
                return []
            }
            let allowed = onDragHover?(path, isFolder) ?? false
            if !allowed {
                SidebarBlockedFeedback.show(.invalid, on: self)
                return []
            }
            guard SidebarDrag.dropCommandHeld else {
                if let ws, !ws.dropForbidden { ws.dropForbidden = true }
                SidebarBlockedFeedback.show(.holdCommand, on: self)
                return []
            }
            SidebarBlockedFeedback.clear(from: self)
            return op
        }

        private func valid(_ sender: NSDraggingInfo) -> Bool {
            guard !commandOnly, hasTreePaths(sender) else { return false }
            if let ws {
                guard sender.draggingSource != nil, SidebarDrag.accepts(sender, workspace: ws) else { return false }
            }
            return true
        }

        private func hasTreePaths(_ sender: NSDraggingInfo) -> Bool {
            sender.draggingPasteboard.availableType(from: [.onyxTreePaths]) != nil
        }
    }
}


extension NSPasteboard.PasteboardType {
    static let onyxTreePaths = NSPasteboard.PasteboardType("app.onyx.tree-paths")
}


struct FileTreeView: View {
    @Bindable var ws: Workspace
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    BookmarksSection(ws: ws)
                    if let tree = ws.snapshot?.tree {
                        ForEach(ws.treeChildren(tree)) { node in TreeNodeView(ws: ws, node: node, depth: 0) }
                    } else {
                        ProgressView().controlSize(.small).padding()
                    }
                    // Empty area at the bottom of the list, for a vault-root New Note / New Folder menu,
                    // and as a drop zone for ⌘-drag to the vault root.
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 80)
                        .contentShape(Rectangle())
                        .background(
                            RoundedRectangle(cornerRadius: Radius.control)
                                .fill(ws.dropTarget == ""
                                      ? (ws.dropForbidden ? Color.warn.opacity(0.10) : Color.cursorBlue.opacity(0.10))
                                      : Color.clear)
                                .padding(.horizontal, 5)
                        )
                        .overlay(
                            TreeClickCatcher(
                                path: "",
                                isFolder: true,
                                dropOnly: true,
                                ws: ws,
                                onClick: { _ in },
                                onDragHover: { path, isFolder in ws.treeDragHover(on: path, isFolder: isFolder) },
                                onDrop: { path, isFolder in ws.performTreeDrop(on: path, isFolder: isFolder) },
                                onDragEnded: { ws.endTreeDrag() }
                            )
                        )
                        .contextMenu {
                            Button("New Note") { ws.createNote(named: "Untitled", folder: "") }
                            Button("New Folder") { ws.newFolder(in: "") }
                        }
                }.thinScrollers()
                .padding(.vertical, 6)
            }
            .onAppear { if let p = ws.selectedFolder ?? ws.currentPath { DispatchQueue.main.async { proxy.scrollTo(p, anchor: .center) } } }
            .onChange(of: ws.revealToken) {
                let target = ws.renamingPath ?? ws.selectedFolder ?? ws.currentPath
                guard let f = target else { return }
                // let the expansion lay out first, then glide to the row
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { withAnimation(Motion.reduced ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(f, anchor: .center) } }
            }
        }
    }
}

struct TreeNodeView: View {
    @Bindable var ws: Workspace
    let node: FileNode
    let depth: Int
    @State private var hover = false

    var isOpen: Bool { ws.expanded.contains(node.path) }
    var isCurrent: Bool {
        ws.currentPath == node.path || (node.folderNote != nil && ws.currentPath == node.folderNote) || (node.isFolder && ws.selectedFolder == node.path)
    }
    var isSelected: Bool { ws.treeSelection.contains(node.path) }
    /// The Homepage plugin's note when set, otherwise Home.md at the vault root.
    var isHome: Bool { node.path == ws.homePath || node.folderNote == ws.homePath }
    var treeNameWeight: Font.Weight { isHome ? .semibold : (node.isFolder ? .medium : .regular) }
    /// Selected rows get the full highlight; with a multi-selection the open note (if not part
    /// of it) keeps only a faint one so it's clear what a menu or ⌘⌫ will act on.
    var fill: Double {
        if node.isFolder, ws.dropTarget == node.path { return ws.dropForbidden ? 0.10 : 0.14 }
        if isSelected { return 0.16 }
        if isCurrent { return ws.treeSelection.isMulti ? 0.04 : 0.08 }
        return hover ? 0.04 : 0
    }
    var dropFill: Color {
        if node.isFolder, ws.dropTarget == node.path {
            return (ws.dropForbidden ? Color.warn : Color.cursorBlue).opacity(fill)
        }
        return Color.ink.opacity(fill)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if node.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(Color.control)
                        .frame(width: 12)
                        .contentShape(Rectangle())
                } else {
                    Spacer().frame(width: 12)
                }
                if ws.renamingPath == node.path {
                    InlineRenameField(
                        text: Binding(
                            get: { ws.renameDraft },
                            set: { ws.renameDraft = $0; if ws.renameError != nil { ws.renameError = nil } }
                        ),
                        wholeName: node.isNote || node.isFolder,
                        onCommit: { ws.commitInlineRename() },
                        onCancel: { ws.cancelInlineRename() }
                    )
                    .frame(maxWidth: .infinity, minHeight: 18, maxHeight: 22)
                } else {
                    Text(node.displayName)
                        .font(.system(size: 12.5, weight: treeNameWeight))
                        .foregroundStyle(node.isNote || node.isFolder || node.path.isCanvasPath || node.path.isBasePath ? Color.ink : Color.control)
                        .underline(node.folderNote != nil, color: Color.faint.opacity(0.45))
                        .lineLimit(1).truncationMode(.middle)
                    if !node.isFolder && !node.isNote {
                        Text((node.name as NSString).pathExtension.uppercased()).font(.system(size: 8.5, weight: .medium)).foregroundStyle(Color.faint)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 13 + 8).padding(.trailing, 8)
            .frame(minHeight: 24, maxHeight: ws.renamingPath == node.path ? 26 : 24)
            .background(
                RoundedRectangle(cornerRadius: Radius.control)
                    .fill(dropFill)
                    .padding(.horizontal, 5)
            )
            .overlay {
                if node.isFolder, ws.dropTarget == node.path {
                    RoundedRectangle(cornerRadius: Radius.control)
                        .stroke((ws.dropForbidden ? Color.warn : Color.cursorBlue).opacity(0.55), lineWidth: 1.2)
                        .padding(.horizontal, 5)
                }
            }
            .overlay(alignment: .leading) {
                if isSelected && ws.renamingPath != node.path {
                    RoundedRectangle(cornerRadius: 1).fill(Color.ink.opacity(0.5)).frame(width: 2, height: 14).padding(.leading, 8)
                }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .overlay {
                if ws.renamingPath != node.path {
                    TreeClickCatcher(
                        path: node.path,
                        isFolder: node.isFolder,
                        ws: ws,
                        chevronWidth: node.isFolder ? CGFloat(depth) * 13 + 8 + 12 : 0,
                        onChevron: node.isFolder ? { handleChevron() } : nil,
                        onClick: { flags in
                            ws.treeClick(node.path, modifiers: flags) { activate() }
                        },
                        onCommandDrag: { path in
                            guard ws.renamingPath == nil else { return [] }
                            return ws.pathsForTreeDrag(from: path)
                        },
                        onMoveDrag: { ws.beginTreeDrag($0) },
                        urlForPath: { ws.root?.appendingPathComponent($0) },
                        isFolderPath: { ws.snapshot?.folders.contains($0) == true },
                        onDragHover: { path, isFolder in ws.treeDragHover(on: path, isFolder: isFolder) },
                        onDrop: { path, isFolder in ws.performTreeDrop(on: path, isFolder: isFolder) },
                        onDragEnded: { ws.endTreeDrag() }
                    )
                }
            }
            .id(node.path)
            .contextMenu {
                if ws.renamingPath == node.path {
                    // Keep the menu off the field while editing.
                } else if ws.treeSelection.isMulti && isSelected {
                    SelectionMenu(ws: ws, paths: ws.targets(for: node.path))
                } else {
                    FileMenu(ws: ws, path: node.path, isFolder: node.isFolder, folderNote: node.folderNote)
                }
            }
            if ws.renamingPath == node.path, let err = ws.renameError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.warn)
                    .padding(.leading, CGFloat(depth) * 13 + 24)
                    .padding(.trailing, 8)
                    .padding(.bottom, 3)
            }
            if node.isFolder && isOpen {
                ForEach(ws.treeChildren(node)) { c in TreeNodeView(ws: ws, node: c, depth: depth + 1) }
            }
        }
    }

    func toggle() {
        withAnimation(Motion.quick) {
            if isOpen { ws.expanded.remove(node.path) } else { ws.expanded.insert(node.path) }
        }
    }
    func handleChevron() {
        let a = FolderTreeClick.action(.chevron, hasFolderNote: node.folderNote != nil)
        if a.toggleExpansion { toggle() }
    }
    func activate() {
        if node.isFolder {
            let a = FolderTreeClick.action(.row, hasFolderNote: node.folderNote != nil)
            if a.toggleExpansion { toggle() }
            if a.openFolderNote, let fn = node.folderNote { ws.openNote(fn, revealInTree: false) }
        } else { ws.openNote(node.path) }   // notes, canvases, bases, and attachments (FileView)
    }
}

/// The right-click menu wherever a note, file or folder appears (tree, recent, bookmarks, search).
/// The sidebar header's sort control (vault default).
struct SortMenu: View {
    var ws: Workspace
    var body: some View {
        Menu { SortChoices(ws: ws, folder: nil) } label: {
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 10.5)).foregroundStyle(ws.treeOrder.base == .standard ? Color.control : Color.ink)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 22, height: 24)
        .help("Sort: \(ws.treeOrder.base.key.title), \(ws.treeOrder.base.ascending ? "ascending" : "descending")")
    }
}

/// Name / Modified / Created, direction and folders-on-top, for the vault or for one folder.
struct SortChoices: View {
    var ws: Workspace
    var folder: String?
    var body: some View {
        let cur = folder.map { ws.treeOrder.sort(for: $0) } ?? ws.treeOrder.base
        ForEach(TreeSort.Key.allCases, id: \.self) { k in
            Toggle(k.title, isOn: Binding(get: { cur.key == k }, set: { _ in ws.setSort(TreeSort(key: k, foldersFirst: cur.foldersFirst), folder: folder) }))
        }
        Divider()
        Toggle(cur.key == .name ? "A → Z" : "Oldest First", isOn: Binding(get: { cur.ascending }, set: { _ in var s = cur; s.ascending = true; ws.setSort(s, folder: folder) }))
        Toggle(cur.key == .name ? "Z → A" : "Newest First", isOn: Binding(get: { !cur.ascending }, set: { _ in var s = cur; s.ascending = false; ws.setSort(s, folder: folder) }))
        Divider()
        Toggle("Folders on Top", isOn: Binding(get: { cur.foldersFirst }, set: { v in var s = cur; s.foldersFirst = v; ws.setSort(s, folder: folder) }))
        if let f = folder, ws.treeOrder.overrides[f] != nil {
            Divider()
            Button("Use Vault Order") { ws.clearSortOverride(f) }
        }
    }
}

struct FileMenu: View {
    var ws: Workspace
    var path: String
    var isFolder = false
    var folderNote: String? = nil
    var body: some View {
        let note = isFolder ? folderNote : (path.lowercased().hasSuffix(".md") || path.isCanvasPath || path.isBasePath ? path : nil)
        if let note {
            Button("Open") { ws.openNote(note) }
            Button("Open in New Tab") { ws.openNoteInNewTab(note) }
            Button("Open in Split") { ws.split(.vertical); ws.openNote(note) }
        }
        Button(ws.isBookmarked(path, isFolder: isFolder) ? "Remove Bookmark" : "Bookmark") {
            ws.toggleBookmark(path: path, isFolder: isFolder)
        }
        if isFolder {
            Button("New Note Here") { ws.createNote(named: "Untitled", folder: path) }
            if folderNote == nil, FolderIndex.notePath(forFolder: path) != nil {
                Button("New Index Here") { ws.createIndex(in: path) }
            }
            Button("New Folder") { ws.newFolder(in: path) }
            Menu("Sort This Folder By") { SortChoices(ws: ws, folder: path) }
            Button("Lint Notes in Folder…") { DispatchQueue.main.async { ws.previewLintFolder(path) } }
            Button("Export Folder as PDF…") { NoteBookPrinter.run([path], ws: ws) }
        }
        Divider()
        Button("Rename…") { DispatchQueue.main.async { ws.confirmRename(path) } }
        Button("Move to…") { ws.beginMove(path) }
        Divider()
        Button("Copy File Path") { ws.copyFilePath(path) }
        // Adjacent on purpose: ObsidianOptionMenu makes Copy Onyx URL a hidden Option-alternate of Copy File Path.
        Button("Copy Onyx URL") { ws.copyOnyxURL(path) }
        Divider()
        // Adjacent on purpose: Open in Obsidian is a hidden Option-alternate of Reveal in Finder.
        Button("Reveal in Finder") { ws.revealInFinder(path) }
        if let note { Button("Open in Obsidian") { ws.openInObsidian(note) } }
        Divider()
        Button(isFolder ? "Delete Folder…" : "Delete…", role: .destructive) { DispatchQueue.main.async { ws.confirmTrash(path) } }
    }
}

/// Right-click on a row that's part of a multi-selection: batch actions; one-item actions are
/// shown but disabled so the menu doesn't change shape under the pointer.
struct SelectionMenu: View {
    var ws: Workspace
    var paths: [String]
    var body: some View {
        Button("Open") {}.disabled(true)
        Button(selectionAllBookmarked(paths) ? "Remove Bookmarks" : "Bookmark \(paths.count) Items") {
            let pinned = !selectionAllBookmarked(paths)
            ws.setBookmarked(paths.map { ($0, ws.snapshot?.folders.contains($0) == true) }, pinned: pinned)
        }
        Button("Export Selection as PDF…") { NoteBookPrinter.run(paths, ws: ws) }
        Divider()
        Button("Rename…") {}.disabled(true)
        Button("Move \(paths.count) Items to…") { ws.beginMove(paths) }
        Divider()
        // Adjacent on purpose: the disabled Open in Obsidian item is a hidden Option-alternate of Reveal.
        Button("Reveal \(paths.count) Items in Finder") {
            if let r = ws.root { NSWorkspace.shared.activateFileViewerSelecting(paths.map { r.appendingPathComponent($0) }) }
        }
        Button("Open in Obsidian") {}.disabled(true)
        Divider()
        Button("Delete \(paths.count) Items…", role: .destructive) { DispatchQueue.main.async { ws.confirmTrash(paths) } }
    }

    func selectionAllBookmarked(_ paths: [String]) -> Bool {
        paths.allSatisfy { ws.isBookmarked($0, isFolder: ws.snapshot?.folders.contains($0) == true) }
    }
}

struct PathList: View {
    @Bindable var ws: Workspace
    var paths: [String]
    var empty: String
    var hint: String? = nil
    var body: some View {
        if paths.isEmpty {
            QuietEmpty(title: empty, hint: hint).padding(.top, Space.xs)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(paths, id: \.self) { p in NoteRow(ws: ws, path: p) }
                }.padding(.vertical, 6).thinScrollers()
            }
        }
    }
}

struct NoteRow: View {
    @Bindable var ws: Workspace
    var path: String
    var detail: String? = nil
    var preview = false
    /// 0-based source line to open at, when set.
    var line: Int? = nil
    var linkTitle: String? = nil
    var onLink: (() -> Void)? = nil
    @State private var hover = false
    @State private var linkFrame: CGRect = .zero
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(((path as NSString).lastPathComponent as NSString).deletingPathExtension).font(.system(size: 12.5)).foregroundStyle(Color.ink).lineLimit(1)
                Text(detail ?? (path as NSString).deletingLastPathComponent).font(.system(size: 10.5)).foregroundStyle(Color.faint).lineLimit(detail == nil ? 1 : 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onLink, let linkTitle {
                Button(linkTitle, action: onLink)
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.muted)
                    .padding(.top, 2)
                    .background {
                        GeometryReader { g in
                            Color.clear.preference(key: NoteRowLinkFrame.self,
                                                   value: g.frame(in: .named("note-row-drag")))
                        }
                    }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: "note-row-drag")
        .onPreferenceChange(NoteRowLinkFrame.self) { linkFrame = $0 }
        .background(RoundedRectangle(cornerRadius: Radius.control).fill(ws.currentPath == path ? Color.ink.opacity(0.08) : (hover ? Color.ink.opacity(0.04) : .clear)).padding(.horizontal, 5))
        .contentShape(Rectangle())
        .background { if preview { GraphPreviewTrigger(ws: ws, path: path) } }
        .contextMenu { FileMenu(ws: ws, path: path) }
        .onHover { hover = $0 }
        .onTapGesture {
            GraphPreviewController.shared.close()
            if let line { ws.openNote(path, line: line + 1) } else { ws.openNote(path) }
        }
        .vaultPathDraggable(ws: ws, path: path, excludedRect: onLink != nil && linkTitle != nil ? linkFrame : .zero) {
            GraphPreviewController.shared.close()
            if let line { ws.openNote(path, line: line + 1) } else { ws.openNote(path) }
        }
    }
}

private struct NoteRowLinkFrame: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Makes a sidebar or inspector row ⌘-draggable. It uses the same payload and
/// session lifecycle as the file tree, so the note can move into a folder or the
/// vault root, be pinned to Bookmarks, or be dropped into the editor or Finder.
struct VaultPathDraggable: ViewModifier {
    var ws: Workspace
    var path: String
    var excludedRect: CGRect = .zero
    var onCommandClick: () -> Void

    func body(content: Content) -> some View {
        if let root = ws.root, !path.isEmpty {
            content.overlay(
                TreeClickCatcher(
                    path: path,
                    isFolder: ws.snapshot?.folders.contains(path) == true,
                    commandOnly: true,
                    excludedRect: excludedRect,
                    ws: ws,
                    onClick: { _ in onCommandClick() },
                    onCommandDrag: { path in
                        guard ws.renamingPath == nil, let root = ws.root else { return [] }
                        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) else { return [] }
                        return [path]
                    },
                    onMoveDrag: { ws.beginTreeDrag($0) },
                    urlForPath: { root.appendingPathComponent($0) },
                    isFolderPath: { ws.snapshot?.folders.contains($0) == true },
                    onDragEnded: { ws.endTreeDrag() }
                )
            )
        } else {
            content
        }
    }
}

extension View {
    func vaultPathDraggable(ws: Workspace, path: String, excludedRect: CGRect = .zero, onCommandClick: @escaping () -> Void) -> some View {
        modifier(VaultPathDraggable(ws: ws, path: path, excludedRect: excludedRect, onCommandClick: onCommandClick))
    }
}


struct SearchPanel: View {
    @Bindable var ws: Workspace
    @State private var hits: [SearchHit] = []
    @State private var semanticHits: [SemanticHit] = []
    @State private var task: Task<Void, Never>?
    @State private var millis = 0
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.faint)
                TextField(
                    ws.searchMode == .text ? "Search vault  ·  tag:  path:  \"phrase\"" : "Search by meaning or concept…",
                    text: $ws.searchQuery
                )
                    .textFieldStyle(.plain).font(.system(size: 12.5)).focused($focused)
                if ws.searchMode == .text {
                    Button {
                        ws.openVaultReplace(query: ws.searchQuery)
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 11)).foregroundStyle(Color.muted)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Replace in vault (⌥⇧⌘F)")
                }
            }
            .padding(8).background(Color.paper, in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(focused ? Color.cursorBlue.opacity(0.55) : Color.hairline, lineWidth: focused ? 1 : 0.8))
            .animation(Motion.hover, value: focused)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 6)

            // Quiet Text / Meaning mode switch
            HStack(spacing: 2) {
                ForEach(Workspace.SearchMode.allCases, id: \.self) { mode in
                    let active = ws.searchMode == mode
                    Button {
                        withAnimation(Motion.quick) { ws.searchMode = mode }
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Color.ink : Color.faint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(active ? Color.paper : Color.clear, in: RoundedRectangle(cornerRadius: Radius.control - 1))
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.control - 1)
                                    .strokeBorder(active ? Color.hairline : Color.clear, lineWidth: 0.6)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: Radius.control))
            .padding(.horizontal, 10).padding(.bottom, 6)

            if !ws.searchQuery.isEmpty {
                if ws.searchMode == .meaning && ws.semanticIndex == nil && ws.isBuildingSemanticIndex {
                    Text("Indexing notes…").font(.system(size: 10.5)).foregroundStyle(Color.faint)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 4)
                } else {
                    let count = ws.searchMode == .text ? hits.count : semanticHits.count
                    let label = ws.searchMode == .text ? (count == 200 ? "200+" : String(count)) : String(count)
                    let noun = ws.searchMode == .text ? "results" : "related"
                    Text("\(label) \(noun) · \(millis) ms").font(.system(size: 10.5)).foregroundStyle(Color.faint)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 4)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if ws.searchMode == .text {
                        ForEach(hits) { h in NoteRow(ws: ws, path: h.path, detail: h.snippets.first ?? (h.path as NSString).deletingLastPathComponent) }
                        if ws.searchQuery.isEmpty {
                            QuietEmpty(title: "Search every note.", hint: "tag:name  ·  path:folder  ·  \"exact phrase\"")
                        } else if hits.isEmpty && task == nil {
                            QuietEmpty(title: "Nothing matches.", hint: "Try fewer words, or ⌘O to find a note by name.")
                        }
                    } else {
                        ForEach(semanticHits) { h in
                            NoteRow(
                                ws: ws,
                                path: h.path,
                                detail: h.snippet.isEmpty ? (h.path as NSString).deletingLastPathComponent : h.snippet
                            )
                        }
                        if ws.searchQuery.isEmpty {
                            QuietEmpty(title: "Search by meaning.", hint: "Describe an idea in plain language — runs 100% on-device.")
                        } else if ws.semanticIndex == nil && ws.isBuildingSemanticIndex {
                            QuietEmpty(title: "Indexing notes…", hint: "Building the local meaning index in the background.")
                        } else if semanticHits.isEmpty && task == nil {
                            QuietEmpty(title: "No close matches.", hint: "Try rephrasing the idea, or switch to Text search.")
                        }
                    }
                }.thinScrollers()
            }
        }
        .onAppear { focused = true; run() }
        .onChange(of: ws.searchQuery) { run() }
        .onChange(of: ws.searchMode) { run() }
        .onChange(of: ws.semanticGen) { if ws.searchMode == .meaning { run() } }
        .onChange(of: ws.focusSearch) { focused = true }
    }
    func run() {
        task?.cancel()
        let q = ws.searchQuery
        let mode = ws.searchMode
        guard let snap = ws.snapshot, !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            hits = []; semanticHits = []; task = nil; return
        }
        if mode == .text {
            task = Task {
                try? await Task.sleep(nanoseconds: 90_000_000)
                if Task.isCancelled { return }
                let t0 = Date()
                let r = await Task.detached { snap.search(q) }.value
                if !Task.isCancelled { hits = r; millis = Int(Date().timeIntervalSince(t0) * 1000); task = nil }
            }
        } else {
            guard let sem = ws.semanticIndex else { semanticHits = []; task = nil; return }
            task = Task {
                try? await Task.sleep(nanoseconds: 90_000_000)
                if Task.isCancelled { return }
                let t0 = Date()
                let r = await Task.detached { sem.search(q, snapshot: snap) }.value
                if !Task.isCancelled { semanticHits = r; millis = Int(Date().timeIntervalSince(t0) * 1000); task = nil }
            }
        }
    }
}

struct BookmarksPanel: View {
    @Bindable var ws: Workspace
    @State private var emptyArmed = false
    var body: some View {
        VStack(spacing: 0) {
            if ws.bookmarkStore.items.isEmpty {
                VStack(spacing: 0) {
                    QuietEmpty(title: "No bookmarks yet.", hint: "Drag a note here, or pin one from the context menu, the button below, or ⌥⌘D.").padding(.top, Space.xs)
                    BookmarksEmptyDrop(ws: ws, parent: nil)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control)
                        .fill(emptyArmed ? Color.cursorBlue.opacity(0.08) : Color.clear)
                        .padding(6)
                )
                .overlay {
                    BookmarksDropCatcher(ws: ws, parent: nil, before: nil) { emptyArmed = $0 }
                }
            } else {
                ScrollView {
                    BookmarksList(ws: ws, items: ws.bookmarkStore.items, parent: nil, depth: 0)
                    BookmarksAppendTarget(ws: ws, parent: nil)
                }.padding(.vertical, 6).thinScrollers()
            }
            if let p = ws.currentPath {
                Divider().overlay(Color.hairline)
                Button { ws.toggleBookmark() } label: {
                    Label(ws.isBookmarked(p) ? "Remove bookmark" : "Bookmark this note", systemImage: ws.isBookmarked(p) ? "bookmark.slash" : "bookmark")
                        .font(.system(size: 11.5)).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).foregroundStyle(Color.muted).padding(10)
            }
        }
    }
}

// MARK: - Inspector

struct InspectorView: View {
    @Bindable var ws: Workspace
    var body: some View {
        OutlinePane(ws: ws)
    }
}

/// Relationships, backlinks, and unlinked mentions for the open note.
struct LinksPane: View {
    @Bindable var ws: Workspace
    @State private var showUnlinked = false
    @State private var showRelated = true
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let note = ws.currentNote, let snap = ws.snapshot {
                    RelationshipsSection(ws: ws, note: note, snap: snap).id(note.path)
                    let links = snap.backlinks(to: note.path)
                    sectionTitle("Linked mentions · \(links.count)")
                    if links.isEmpty { QuietEmpty(title: "Nothing links here yet.", hint: "Write [[\(note.name)]] in another note.") }
                    ForEach(links, id: \.self) { b in
                        NoteRow(ws: ws, path: b.source, detail: b.context.isEmpty ? nil : NoteParser.stripInline(b.context), line: b.line)
                    }
                    let unlinked = snap.unlinkedMentions(of: note.path)
                    HStack(spacing: Space.s) {
                        Button { withAnimation(Motion.quick) { showUnlinked.toggle() } } label: {
                            HStack(spacing: Space.xs) {
                                Image(systemName: "chevron.right").rotationEffect(.degrees(showUnlinked ? 90 : 0)).font(.system(size: 8, weight: .semibold))
                                Text("UNLINKED MENTIONS · \(unlinked.count)").font(.system(size: TypeScale.label, weight: .semibold)).tracking(0.8)
                            }.foregroundStyle(Color.faint)
                        }.buttonStyle(.plain)
                        Spacer(minLength: 0)
                        if showUnlinked && !unlinked.isEmpty {
                            Button("Link all") { ws.linkAllUnlinkedMentions(of: note.path, mentions: unlinked) }
                                .font(.system(size: 10.5, weight: .medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.muted)
                        }
                    }.padding(.horizontal, 14).padding(.top, 14)
                    if showUnlinked {
                        if unlinked.isEmpty { QuietEmpty(title: "No unlinked mentions.", hint: "Plain-text uses of this note's title or aliases, outside code and links.") }
                        ForEach(unlinked, id: \.self) { m in
                            NoteRow(ws: ws, path: m.source, detail: m.context, line: m.line, linkTitle: "Link") {
                                ws.linkUnlinkedMention(m, title: note.name)
                            }
                        }
                    }

                    // On-device Related Notes (conceptually similar, not already directly linked)
                    let _ = ws.semanticGen
                    let related: [SemanticHit] = ws.semanticIndex?.relatedNotes(to: note.path, snapshot: snap, limit: 8) ?? []
                    let relatedLabel = ws.semanticIndex == nil && ws.isBuildingSemanticIndex
                        ? "RELATED NOTES"
                        : "RELATED NOTES · \(related.count)"
                    HStack(spacing: Space.s) {
                        Button { withAnimation(Motion.quick) { showRelated.toggle() } } label: {
                            HStack(spacing: Space.xs) {
                                Image(systemName: "chevron.right").rotationEffect(.degrees(showRelated ? 90 : 0)).font(.system(size: 8, weight: .semibold))
                                Text(relatedLabel).font(.system(size: TypeScale.label, weight: .semibold)).tracking(0.8)
                            }.foregroundStyle(Color.faint)
                        }.buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 14).padding(.top, 14).padding(.bottom, showRelated ? 4 : 0)
                    if showRelated {
                        if ws.semanticIndex == nil && ws.isBuildingSemanticIndex {
                            Text("Indexing…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.faint)
                                .padding(.horizontal, 14).padding(.vertical, 6)
                        } else if related.isEmpty {
                            QuietEmpty(title: "No related notes yet.", hint: "Conceptually similar notes that aren't already linked here.")
                        } else {
                            ForEach(related) { h in
                                NoteRow(ws: ws, path: h.path)
                            }
                        }
                    }
                } else {
                    QuietEmpty(title: "Open a note to see its links.", hint: "Backlinks, unlinked mentions, related notes, and partOf / related rows for the current note.").padding(.top, Space.xs)
                }
            }.padding(.vertical, 8).thinScrollers()
        }
    }
    func sectionTitle(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.8).foregroundStyle(Color.faint).padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 4)
    }
}

// MARK: - Git (obsidian-git, the essentials)

struct GitPanel: View {
    @Bindable var ws: Workspace
    @State private var branch = ""
    @State private var changes: [(String, String)] = []
    @State private var message = ""
    @State private var suggested = ""
    @State private var status = ""
    @State private var isRepo = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isRepo {
                QuietEmpty(title: "This vault isn’t a git repository.", hint: "Run git init in the vault folder to get history and auto-sync.").padding(.top, Space.xs)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.faint)
                    Text(branch).font(.custom("IBMPlexMono", size: 11.5)).lineLimit(1).layoutPriority(1)
                    sectionPicker
                    Spacer(minLength: 4)
                    Button { ws.git?.syncNow(); refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).foregroundStyle(Color.muted).help("Sync now")
                }.padding(.horizontal, 10).padding(.top, 8)
                if ws.gitPanelSection == .history {
                    NoteHistoryList(ws: ws, isRepo: isRepo)
                } else {
                    statusPane
                }
            }
        }
        .onAppear { refresh(); applyDefaultSection(opening: true) }
        .onChange(of: ws.currentPath) { applyDefaultSection(opening: false) }
    }

    var sectionPicker: some View {
        HStack(spacing: 1) {
            ForEach(GitPanelSection.allCases) { s in
                Button { withAnimation(Motion.quick) { ws.gitPanelSection = s } } label: {
                    Text(s.title)
                        .font(.system(size: 11, weight: ws.gitPanelSection == s ? .semibold : .regular))
                        .foregroundStyle(ws.gitPanelSection == s ? Color.ink : Color.control)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(ws.gitPanelSection == s ? Color.ink.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: Radius.control))
                }.buttonStyle(.plain)
            }
        }
    }

    /// History when a note is open in a git vault; Status otherwise. Opening the pane
    /// picks the default; changing notes only falls back to Status when History wouldn't apply.
    func applyDefaultSection(opening: Bool) {
        let historyOK = isRepo && ws.currentPath != nil && !(ws.currentPath?.opensInFileView ?? true)
        if !historyOK {
            if ws.gitPanelSection == .history { ws.gitPanelSection = .status }
        } else if opening {
            ws.gitPanelSection = .history
        }
    }

    @ViewBuilder var statusPane: some View {
        if let g = ws.git {
            Text(g.help).font(.system(size: 10.5)).foregroundStyle(Color.faint).lineLimit(4).padding(.horizontal, 12)
            ForEach(g.conflictCopies, id: \.self) { c in
                Button { ws.openNote(c) } label: {
                    Label((c as NSString).lastPathComponent, systemImage: "doc.on.doc").font(.system(size: 11.5)).lineLimit(1)
                }.buttonStyle(.plain).foregroundStyle(Color.ink).padding(.horizontal, 12)
                .vaultPathDraggable(ws: ws, path: c) { ws.openNote(c) }
                .help("Both versions were kept. Merge what you need into the original, then delete this copy.")
            }
        } else {
            Text("Auto-sync is off (git not found).").font(.system(size: 10.5)).foregroundStyle(Color.faint).padding(.horizontal, 12)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(changes, id: \.1) { c in
                    HStack(spacing: 8) {
                        Text(c.0).font(.custom("IBMPlexMono", size: 10.5)).foregroundStyle(Color.muted).frame(width: 20, alignment: .leading)
                        Text(c.1).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                    }.padding(.horizontal, 12).padding(.vertical, 3)
                }
            }.thinScrollers()
        }
        if changes.isEmpty { QuietEmpty(title: "Working tree clean.").padding(.horizontal, -2) }
        TextField("Commit message", text: $message).textFieldStyle(.roundedBorder).font(.system(size: 12)).padding(.horizontal, 10)
        HStack {
            Button("Commit all") { commit() }.disabled(changes.isEmpty)
            Spacer()
            Text(status).font(.system(size: 10.5)).foregroundStyle(Color.faint).lineLimit(2)
        }.padding(.horizontal, 10).padding(.bottom, 10)
    }

    func git(_ args: [String]) -> (Int32, String) {
        guard let root = ws.root else { return (1, "") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: NoteHistory.gitBinary() ?? "/usr/bin/git")
        p.arguments = ["-C", root.path] + args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    func refresh() {
        let (code, out) = git(["rev-parse", "--abbrev-ref", "HEAD"])
        isRepo = code == 0
        guard isRepo else { return }
        branch = out.trimmingCharacters(in: .whitespacesAndNewlines)
        changes = git(["status", "--porcelain"]).1.split(separator: "\n").map { l in
            (String(l.prefix(2)).trimmingCharacters(in: .whitespaces), String(l.dropFirst(3)))
        }
        let next = suggestedMessage()
        if message.isEmpty || message == suggested { message = next }
        suggested = next
    }
    /// Working-tree changes (including untracked) with note texts, for a prefilled message the user can edit.
    func suggestedMessage() -> String {
        var files: [GitText.FileEdit] = []
        let (headOK, _) = git(["rev-parse", "--verify", "--quiet", "HEAD"])
        if headOK == 0 {
            files = GitText.parseNameStatus(git(["diff", "HEAD", "--name-status", "-M"]).1).map { c in
                let oldPath = c.from ?? c.path
                let oldText = c.status == "A" ? nil : gitBlob("HEAD:" + oldPath)
                let newText = c.status == "D" ? nil : workingText(c.path)
                return GitText.FileEdit(change: c, oldText: oldText, newText: newText)
            }
            let untracked = git(["ls-files", "--others", "--exclude-standard"]).1.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            for path in untracked where !files.contains(where: { $0.change.path == path }) {
                files.append(GitText.FileEdit(change: GitText.Change(status: "A", path: path), oldText: nil, newText: workingText(path)))
            }
        } else {
            files = changes.compactMap { status, path -> GitText.FileEdit? in
                guard !path.isEmpty else { return nil }
                let added = status.contains("?") || status.contains("A")
                let deleted = status.contains("D")
                let st: Character = deleted ? "D" : (added ? "A" : "M")
                return GitText.FileEdit(change: GitText.Change(status: st, path: path), oldText: nil, newText: deleted ? nil : workingText(path))
            }
        }
        guard !files.isEmpty else { return "" }
        return GitText.commitMessage(files)
    }
    func gitBlob(_ spec: String) -> String? {
        let (code, out) = git(["show", spec])
        if code != 0 || out.utf8.count > 1_000_000 || out.contains("\0") { return nil }
        return out
    }
    func workingText(_ path: String) -> String? {
        guard let root = ws.root else { return nil }
        let url = root.appendingPathComponent(path)
        guard let data = try? Data(contentsOf: url), data.count <= 1_000_000, !data.contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    func commit() {
        ws.flushSave()
        let typed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = typed.isEmpty ? suggestedMessage() : message
        let final = msg.isEmpty ? "vault backup: \(Workspace.stamp())" : msg
        _ = git(["add", "-A"])
        let (code, out) = git(["commit", "-m", final])
        status = code == 0 ? "Committed." : out
        message = ""
        suggested = ""
        refresh()
    }
}
