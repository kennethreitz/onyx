import AppKit
import SwiftUI
import OnyxCore

/// Per-pane horizontal tab strip. Auto-hidden completely when the pane has only 1 tab.
struct TabStripView: View {
    @Bindable var ws: Workspace
    let paneIndex: Int
    let pane: Pane
    let isFocusedPane: Bool
    var topInset: CGFloat = 0

    @State private var addHover = false
    /// Tab currently being dragged to a new position, if the drag passed the threshold.
    @State private var draggingTabID: UUID? = nil
    /// Gap (0...count) where the dragged tab would land.
    @State private var insertionSlot: Int? = nil
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var tabGlobalFrames: [UUID: CGRect] = [:]
    @State private var dragTranslation: CGFloat = 0

    /// Each strip names its own coordinate space; frames are recorded in window coordinates (.global).
    private var stripSpace: String { "onyxTabStrip-\(pane.id.uuidString)" }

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
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: TabFramePreferenceKey.self,
                                                value: [tab.id: TabFrames(local: geo.frame(in: .named(stripSpace)), global: geo.frame(in: .global))]
                                            )
                                        }
                                    )
                                    .offset(x: draggingTabID == tab.id ? dragTranslation : 0)
                                    .zIndex(draggingTabID == tab.id ? 1 : 0)
                                    .simultaneousGesture(reorderGesture(for: tab.id))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .coordinateSpace(name: stripSpace)
                            .overlay(alignment: .topLeading) { insertionIndicator }
                            .onPreferenceChange(TabFramePreferenceKey.self) { frames in
                                tabFrames = frames.mapValues(\.local)
                                tabGlobalFrames = frames.mapValues(\.global)
                                ws.tabPillFrames[pane.id] = frames.mapValues(\.global)
                            }
                            .animation(Motion.layout, value: pane.tabs.map(\.id))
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
                            .foregroundStyle(addHover ? Color.ink : Color.control)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: Radius.small).fill(Color.ink.opacity(addHover ? 0.06 : 0)))
                    }
                    .buttonStyle(.plain)
                    .onHover { addHover = $0 }
                    .help("New tab (⌘T)")
                    .padding(.trailing, 6)
                }
                .frame(height: 28)
                Rectangle().fill(Color.hairline).frame(height: 1)
            }
            .padding(.top, topInset)
            .background(Color.paper)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { ws.tabStripFrames[pane.id] = geo.frame(in: .global) }
                        .onChange(of: geo.frame(in: .global)) { _, f in ws.tabStripFrames[pane.id] = f }
                        .onDisappear {
                            ws.tabStripFrames[pane.id] = nil
                            ws.tabPillFrames[pane.id] = nil
                        }
                }
            )
        }
    }

    /// Pointer drag on a tab. Within its own pane it reorders; over another pane it moves the tab
    /// there. Uses a local gesture rather than a pasteboard drag, so sidebar note drags (which need
    /// Command held to drop) are unaffected. Locations are in window coordinates so other panes'
    /// strips and content can be hit-tested.
    private func reorderGesture(for tabID: UUID) -> some Gesture {
        DragGesture(minimumDistance: CGFloat(TabStrip.reorderDragThreshold), coordinateSpace: .global)
            .onChanged { value in
                guard pane.tabs.count > 1,
                      TabStrip.dragExceedsThreshold(dx: Double(value.translation.width), dy: Double(value.translation.height)) else { return }
                if draggingTabID == nil { draggingTabID = tabID }
                guard draggingTabID == tabID else { return }
                dragTranslation = value.translation.width
                ws.updateTabDrag(tabID: tabID, sourcePane: paneIndex, pointer: value.location)
                var shown: Int? = nil
                if ws.isSplit, let target = ws.tabDrag?.target {
                    if case .reorder(let slot) = target {
                        let source = pane.tabs.firstIndex(where: { $0.id == tabID })
                        let moves = source.flatMap { TabStrip.destinationIndex(from: $0, insertionSlot: slot, count: pane.tabs.count) } != nil
                        shown = moves ? slot : nil
                    }
                } else if !ws.isSplit {
                    let slot = TabStrip.insertionSlot(pointerX: Double(value.location.x), midpoints: orderedGlobalMidpoints())
                    let source = pane.tabs.firstIndex(where: { $0.id == tabID })
                    let moves = source.flatMap { TabStrip.destinationIndex(from: $0, insertionSlot: slot, count: pane.tabs.count) } != nil
                    shown = moves ? slot : nil
                }
                if shown != insertionSlot {
                    withAnimation(Motion.quick) { insertionSlot = shown }
                }
            }
            .onEnded { value in
                defer {
                    ws.endTabDrag()
                    withAnimation(Motion.quick) {
                        draggingTabID = nil
                        insertionSlot = nil
                        dragTranslation = 0
                    }
                }
                guard draggingTabID == tabID,
                      TabStrip.dragExceedsThreshold(dx: Double(value.translation.width), dy: Double(value.translation.height)),
                      ws.panes.indices.contains(paneIndex) else { return }
                if ws.isSplit {
                    ws.finishTabDrag(tabID: tabID, sourcePane: paneIndex, pointer: value.location)
                    return
                }
                let tabs = ws.panes[paneIndex].tabs
                guard let source = tabs.firstIndex(where: { $0.id == tabID }) else { return }
                let slot = TabStrip.insertionSlot(pointerX: Double(value.location.x), midpoints: orderedGlobalMidpoints())
                guard let destination = TabStrip.destinationIndex(from: source, insertionSlot: slot, count: tabs.count) else { return }
                withAnimation(Motion.layout) {
                    ws.reorderTab(from: source, to: destination, inPane: paneIndex)
                }
            }
    }

    /// Tab midpoints in window coordinates, matching the drag location.
    private func orderedGlobalMidpoints() -> [Double] {
        pane.tabs.map { tab in
            guard let f = tabGlobalFrames[tab.id] else { return Double.infinity }
            return Double(f.midX)
        }
    }

    @ViewBuilder private var insertionIndicator: some View {
        if let slot = insertionSlot ?? ws.crossPaneInsertionSlot(forPane: paneIndex), let x = indicatorX(for: slot) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.cursorBlue)
                .frame(width: 2, height: 20)
                .offset(x: x - 1, y: 4)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    private func indicatorX(for slot: Int) -> CGFloat? {
        let frames = pane.tabs.compactMap { tabFrames[$0.id] }
        guard frames.count == pane.tabs.count, !frames.isEmpty else { return nil }
        if slot <= 0 { return frames[0].minX - 1.5 }
        if slot >= frames.count { return frames[frames.count - 1].maxX + 1.5 }
        return (frames[slot - 1].maxX + frames[slot].minX) / 2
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
                    .foregroundStyle(closeHover ? Color.ink : Color.control)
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

private struct TabFrames: Equatable {
    var local: CGRect
    var global: CGRect
}

private struct TabFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: TabFrames] = [:]
    static func reduce(value: inout [UUID: TabFrames], nextValue: () -> [UUID: TabFrames]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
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
