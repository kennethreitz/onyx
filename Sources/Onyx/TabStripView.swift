import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OnyxCore

/// Per-pane horizontal tab strip. Auto-hidden completely when the pane has only 1 tab.
struct TabStripView: View {
    @Bindable var ws: Workspace
    let paneIndex: Int
    let pane: Pane
    let isFocusedPane: Bool
    var topInset: CGFloat = 0

    @State private var draggingTabID: UUID? = nil
    @State private var addHover = false

    var body: some View {
        if TabStrip.shouldShowTabBar(tabCount: pane.tabs.count) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 3) {
                                ForEach(Array(pane.tabs.enumerated()), id: \.element.id) { idx, tab in
                                    TabPillView(
                                        ws: ws,
                                        paneIndex: paneIndex,
                                        tabIndex: idx,
                                        tabCount: pane.tabs.count,
                                        tab: tab,
                                        isActive: idx == pane.activeTabIndex,
                                        isFocusedPane: isFocusedPane,
                                        isDragging: draggingTabID == tab.id
                                    )
                                    .id(tab.id)
                                    .onDrag {
                                        draggingTabID = tab.id
                                        return NSItemProvider(object: ("onyx-tab:" + pane.id.uuidString + ":" + tab.id.uuidString) as NSString)
                                    }
                                    .onDrop(of: [.plainText], delegate: TabReorderDropDelegate(
                                        targetTabID: tab.id,
                                        paneIndex: paneIndex,
                                        ws: ws,
                                        draggingTabID: $draggingTabID
                                    ))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                        }
                        .scrollContentBackground(.hidden)
                        .hideTabScrollEdgeEffect()
                        .onChange(of: pane.activeTabID) { _, newID in
                            if let newID {
                                withAnimation(Motion.quick) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                    }
                    Button { ws.newTab(inPane: paneIndex) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(addHover ? Color.ink : Color.faint)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: Radius.small).fill(Color.ink.opacity(addHover ? 0.06 : 0)))
                    }
                    .buttonStyle(.plain)
                    .onHover { addHover = $0 }
                    .help("New tab (⌥⌘T)")
                    .padding(.trailing, 6)
                }
                .frame(height: 28)
                Rectangle().fill(Color.hairline).frame(height: 1)
            }
            .padding(.top, topInset)
            .background(Color.paper)
        }
    }
}

private struct TabPillView: View {
    @Bindable var ws: Workspace
    let paneIndex: Int
    let tabIndex: Int
    let tabCount: Int
    let tab: NoteTab
    let isActive: Bool
    let isFocusedPane: Bool
    let isDragging: Bool

    @State private var hover = false
    @State private var closeHover = false

    private var iconName: String? {
        if tab.isGraph { return "circle.hexagongrid" }
        guard let p = tab.path else { return nil }
        if p.isCanvasPath { return "rectangle.3.group" }
        if p.isBasePath { return "tablecells" }
        if p.opensInFileView { return "doc" }
        return nil
    }

    private var showDirty: Bool {
        isActive && isFocusedPane && ws.isDirty
    }

    var body: some View {
        HStack(spacing: 5) {
            if let icon = iconName {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(isActive ? Color.muted : Color.faint)
            }
            Text(ws.tabTitle(for: tab.path))
                .font(.system(size: TypeScale.small, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? (isFocusedPane ? Color.ink : Color.muted) : (hover ? Color.ink.opacity(0.85) : Color.muted))
                .lineLimit(1)
                .truncationMode(.tail)
            if showDirty {
                Circle().fill(Color.faint).frame(width: 4, height: 4)
            }
            Button {
                ws.closeTab(at: tabIndex, inPane: paneIndex)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(closeHover ? Color.ink : Color.faint)
                    .frame(width: 15, height: 15)
                    .background(RoundedRectangle(cornerRadius: Radius.small).fill(Color.ink.opacity(closeHover ? 0.08 : 0)))
            }
            .buttonStyle(.plain)
            .onHover { closeHover = $0 }
            .opacity(hover || isActive ? 1 : 0)
            .allowsHitTesting(hover || isActive)
            .help("Close tab (⌘W)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 22)
        .frame(minWidth: 64, maxWidth: 185, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.control)
                .fill(isActive ? Color.ink.opacity(isFocusedPane ? 0.075 : 0.045) : Color.ink.opacity(hover ? 0.04 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.control)
                .strokeBorder(isActive ? Color.hairline : Color.clear, lineWidth: 0.8)
        )
        .opacity(isDragging ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            ws.selectTab(at: tabIndex, inPane: paneIndex)
        }
        .overlay {
            MiddleClickCatcher { ws.closeTab(at: tabIndex, inPane: paneIndex) }
        }
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
        .help(tab.path ?? "Untitled")
        .contextMenu {
            Button("Close Tab") { ws.closeTab(at: tabIndex, inPane: paneIndex) }
            Button("Close Other Tabs") { ws.closeOtherTabs(keeping: tabIndex, inPane: paneIndex) }
                .disabled(tabCount <= 1)
            Button("Close Tabs to the Right") { ws.closeTabsToRight(of: tabIndex, inPane: paneIndex) }
                .disabled(tabIndex >= tabCount - 1)
            Divider()
            Button("Duplicate Tab") { ws.duplicateTab(at: tabIndex, inPane: paneIndex) }
            Button("Open in Split") { ws.openTabInSplit(at: tabIndex, inPane: paneIndex) }
                .disabled(tab.path == nil)
        }
    }
}

/// Reorder tabs within the same pane via drag-and-drop without interfering with sidebar note drags.
private struct TabReorderDropDelegate: DropDelegate {
    let targetTabID: UUID
    let paneIndex: Int
    let ws: Workspace
    @Binding var draggingTabID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggingID = draggingTabID, draggingID != targetTabID else { return }
        guard ws.panes.indices.contains(paneIndex) else { return }
        let tabs = ws.panes[paneIndex].tabs
        guard let from = tabs.firstIndex(where: { $0.id == draggingID }),
              let to = tabs.firstIndex(where: { $0.id == targetTabID }) else { return }
        withAnimation(Motion.quick) {
            ws.reorderTab(from: from, to: to, inPane: paneIndex)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingTabID != nil else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingTabID = nil
        return true
    }

    func dropExited(info: DropInfo) {}
}

/// Passes normal left/right clicks through while intercepting middle-click (button 2) to close a tab.
private struct MiddleClickCatcher: NSViewRepresentable {
    let onMiddleClick: () -> Void

    func makeNSView(context: Context) -> MiddleClickNSView {
        let v = MiddleClickNSView()
        v.onMiddleClick = onMiddleClick
        return v
    }

    func updateNSView(_ nsView: MiddleClickNSView, context: Context) {
        nsView.onMiddleClick = onMiddleClick
    }

    final class MiddleClickNSView: NSView {
        var onMiddleClick: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp]) { [weak self] event in
                guard let self, event.buttonNumber == 2, event.window === self.window else { return event }
                let pt = self.convert(event.locationInWindow, from: nil)
                if self.bounds.contains(pt) {
                    DispatchQueue.main.async { self.onMiddleClick?() }
                    return nil
                }
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

private extension View {
    /// Disable macOS 26+ automatic ScrollView edge-effect backdrop so no dark band
    /// appears above the tab strip under the hidden titlebar.
    @ViewBuilder func hideTabScrollEdgeEffect() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}
