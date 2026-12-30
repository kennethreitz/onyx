import SwiftUI
import AppKit
import OnyxCore
import simd

/// Cached link index + atlas layouts, rebuilt off the main thread when the vault changes.
@MainActor @Observable
final class GraphStore {
    var index: GraphIndex?
    var atlas: Atlas?
    private var builtGen = -1
    private var atlasKey = ""
    private var building = false
    /// Test hook: increment to zoom the visible graph out to the floor; `zoomReport` is the last camera.
    var zoomOutToken = 0
    var zoomReport = "no graph"
    /// Esc is offered here first when the atlas overlay is open. Return true if it was handled
    /// (fit all after a folder filled the view) so the overlay stays up.
    var atlasEscapesToFit: (() -> Bool)?

    func ensureIndex(_ snap: VaultSnapshot, gen: Int) async {
        guard builtGen != gen, !building else { return }
        building = true
        let g = await Task.detached(priority: .userInitiated) { GraphIndex.build(snap) }.value
        index = g; builtGen = gen; atlasKey = ""; building = false
    }

    func ensureAtlas(grouping: Atlas.Grouping, filterKey: String, include: @escaping @Sendable (Int) -> Bool) async {
        guard let g = index else { return }
        let key = "\(builtGen)|\(grouping.rawValue)|\(filterKey)"
        guard key != atlasKey else { return }
        atlasKey = key
        let a = await Task.detached(priority: .userInitiated) { Atlas.build(g, grouping: grouping, include: include, includeOrphans: false) }.value
        if atlasKey == key { atlas = a }
    }
}

struct Camera: Equatable { var zoom: Double; var pan: SIMD2<Double> }

/// The focus graph and atlas.
///
/// Presented as an overlay on the current pane (or the solo page), sitting on top of the
/// note underneath — never over the sidebar, inspector, or other split panes. `docked` is
/// the standing "graph in a pane" beside notes (⌥⌘G). Interaction: click a node to travel
/// and re-center (neighborhood browse); double-click or ↩ opens that note in this pane and
/// dismisses the overlay; ⌫ steps back along the trail; Esc closes the overlay and returns
/// focus to the note. Atlas uses the same overlay and the same open/dismiss rules. Orphans
/// stay hidden until Filter → Show orphans (satellites, no list). In the atlas, double-click
/// a folder circle to fill the view, or double-click empty space (or Esc) to fit all;
/// Esc still closes the overlay when the whole vault is already in view. Hover graph cards
/// use the same plate: one pool of slate behind the note, hairline rings, small caps.
struct GraphView: View {
    @Bindable var ws: Workspace
    /// In a pane beside notes rather than as an overlay: keys stay with the editor, scroll only
    /// zooms under the pointer, and the focus graph follows the note you're on.
    var docked = false
    @State private var frameInWindow: CGRect = .zero
    @State private var hostWindow = GraphWindowReference()
    var store: GraphStore { ws.graphStore }

    // focus state
    @State private var focus: Int? = nil
    @State private var trail: [Int] = []
    @State private var layout: [FocusNode] = []
    @State private var from: [Int: SIMD2<Double>] = [:]
    @State private var exiting: [(Int, SIMD2<Double>)] = []
    @State private var transitionStart = Date.distantPast
    // camera
    @State private var cam = Camera(zoom: 1, pan: .zero)
    @State private var camFrom = Camera(zoom: 1, pan: .zero)
    @State private var camStart = Date.distantPast
    @State private var fitZoom = 1.0
    @State private var gestureBase: Camera? = nil
    @State private var size: CGSize = .zero
    // interaction + filters
    @State private var hover: Int? = nil
    @State private var hoverCluster: Int? = nil
    @State private var query = ""
    @State private var folderFilter = ""
    @State private var tagFilter = ""
    @State private var showOrphans = false
    @AppStorage("onyx.graph.hierarchyOnly") private var hierarchyOnly = false
    @State private var recency = 0.0
    @State private var grouping: Atlas.Grouping = .folders
    @State private var monitors: [Any] = []
    @State private var tick = 0
    @State private var pendingClick: DispatchWorkItem? = nil
    @State private var camDuration = 0.55
    @FocusState private var searchFocused: Bool

    let duration = 0.55
    /// Zoom/pan when a folder fills the view, or when fitting all again.
    let atlasAnimDuration = 0.3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.paper
                let _ = tick
                if animating {
                    TimelineView(.animation) { tl in canvas(now: tl.date) }
                } else {
                    canvas(now: Date())
                }
                VStack(spacing: 0) {
                    header
                    if !ws.graphAtlas && !trail.isEmpty { breadcrumbs }
                    Spacer()
                    if !docked { legend }
                }
            }
            .onAppear { size = geo.size; frameInWindow = geo.frame(in: .global); start() }
            .onChange(of: geo.size) { size = geo.size; refit(animated: false) }
            .onChange(of: geo.frame(in: .global)) { frameInWindow = geo.frame(in: .global) }
            .onChange(of: ws.currentPath) {
                guard docked, !ws.graphAtlas, let p = ws.currentPath, let g = store.index, let i = g.index[p], i != focus else { return }
                setFocus(i)
            }
        }
        .background(GraphWindowReader(reference: hostWindow).frame(width: 0, height: 0))
        .onDisappear {
            pendingClick?.cancel(); pendingClick = nil
            store.atlasEscapesToFit = nil
            monitors.forEach { NSEvent.removeMonitor($0) }; monitors = []; store.zoomReport = "no graph"
        }
        .onChange(of: store.zoomOutToken) { zoomOutToFloor() }
        .onChange(of: ws.graphAtlas) { refit(animated: true); Task { await loadAtlas() } }
        .onChange(of: hierarchyOnly) { if let f = focus { setFocus(f, record: false) } }
        .onChange(of: filterKey) { Task { await loadAtlas() }; if let f = focus { setFocus(f, record: false) } }
        .onChange(of: grouping) { Task { await loadAtlas() } }
    }

    var animating: Bool {
        Date().timeIntervalSince(transitionStart) < duration + 0.05 || Date().timeIntervalSince(camStart) < camDuration + 0.05
    }

    // MARK: Data

    var filterKey: String { "\(folderFilter)|\(tagFilter)|\(Int(recency * 100))" }

    func includeFn() -> @Sendable (Int) -> Bool {
        guard let g = store.index else { return { _ in true } }
        let folder = folderFilter, tag = tagFilter.lowercased()
        let cutoff: Date? = recency > 0.001 ? cutoffDate(g) : nil
        let folders = g.folders, tags = g.tags, mtimes = g.mtimes
        return { i in
            if !folder.isEmpty && !(folders[i] == folder || folders[i].hasPrefix(folder + "/")) { return false }
            if !tag.isEmpty && !tags[i].contains(where: { $0.lowercased() == tag || $0.lowercased().hasPrefix(tag + "/") }) { return false }
            if let c = cutoff, mtimes[i] < c { return false }
            return true
        }
    }

    func cutoffDate(_ g: GraphIndex) -> Date {
        let minD = g.mtimes.min() ?? Date()
        return minD.addingTimeInterval(Date().timeIntervalSince(minD) * recency)
    }

    func start() {
        installMonitors()
        store.atlasEscapesToFit = { [self] in
            guard ws.graphAtlas, !isAtlasFitted() else { return false }
            refit(animated: true, duration: atlasAnimDuration)
            return true
        }
        Task {
            guard let snap = ws.snapshot else { return }
            await store.ensureIndex(snap, gen: ws.snapshotGen)
            guard let g = store.index else { return }
            if let p = ws.currentPath, let i = g.index[p] { setFocus(i, record: false, animated: false) }
            else if let hub = g.ids.indices.max(by: { g.degree[$0] < g.degree[$1] }) { setFocus(hub, record: false, animated: false) }
            await loadAtlas()
            refit(animated: false)
        }
    }

    func loadAtlas() async {
        await store.ensureAtlas(grouping: grouping, filterKey: filterKey, include: includeFn())
        if let a = store.atlas { _ = atlasColors(a) }   // settle region hues before the focus graph borrows them
        if ws.graphAtlas { refit(animated: false) }
    }

    // MARK: Focus navigation

    func setFocus(_ i: Int, record: Bool = true, animated: Bool = true) {
        guard let g = store.index else { return }
        let now = Date()
        let current = currentPositions(now)
        if record, let f = focus, f != i { trail.append(f); if trail.count > 30 { trail.removeFirst() } }
        let inc = includeFn()
        let newLayout = FocusLayout.layout(g, center: i, include: { inc($0) || $0 == i }, hierarchy: hierarchyOnly)
        let newIDs = Set(newLayout.map(\.node))
        exiting = animated ? current.filter { !newIDs.contains($0.key) }.map { ($0.key, $0.value) } : []
        from = animated ? current : [:]
        // a note that was already on screen glides to the center; everything else rises out of it
        layout = newLayout
        focus = i
        transitionStart = animated ? now : .distantPast
        settleLater(animated)
        if !ws.graphAtlas { refit(animated: animated) }
    }

    func back() {
        guard let last = trail.popLast() else { return }
        setFocus(last, record: false)
    }

    func open(_ i: Int) {
        guard let g = store.index else { return }
        ws.openNote(g.ids[i])
    }

    // MARK: Geometry

    func ease(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    func progress(_ now: Date, _ start: Date) -> Double { ease(min(1, max(0, now.timeIntervalSince(start) / duration))) }

    func currentPositions(_ now: Date) -> [Int: SIMD2<Double>] {
        let t = progress(now, transitionStart)
        let centerFrom = focus.flatMap { from[$0] } ?? .zero
        var out: [Int: SIMD2<Double>] = [:]
        for n in layout {
            let a = from[n.node] ?? (centerFrom + (n.pos - centerFrom) * 0.25)
            out[n.node] = a + (n.pos - a) * t
        }
        return out
    }

    func camera(_ now: Date) -> Camera {
        let t = ease(min(1, max(0, now.timeIntervalSince(camStart) / max(camDuration, 0.001))))
        if t >= 1 { return cam }
        return Camera(zoom: camFrom.zoom + (cam.zoom - camFrom.zoom) * t, pan: camFrom.pan + (cam.pan - camFrom.pan) * t)
    }

    func setCamera(_ c: Camera, animated: Bool, duration d: Double? = nil) {
        var c = c
        c.zoom = GraphZoom.clamp(c.zoom, fit: fitZoom)
        camFrom = animated ? camera(Date()) : c
        cam = c
        camDuration = animated ? (d ?? duration) : duration
        camStart = animated ? Date() : .distantPast
        store.zoomReport = "zoom=\(String(format: "%.4f", c.zoom)) fit=\(String(format: "%.4f", fitZoom)) min=\(String(format: "%.4f", GraphZoom.minimum(fit: fitZoom))) max=\(GraphZoom.max)"
        settleLater(animated, last: camDuration)
    }

    /// Re-render once an animation finishes so the static canvas shows the final frame.
    func settleLater(_ animated: Bool, last: Double? = nil) {
        tick += 1
        if animated { DispatchQueue.main.asyncAfter(deadline: .now() + (last ?? duration) + 0.08) { tick += 1 } }
    }

    func atlasChromePadding() -> SIMD2<Double> {
        SIMD2(Double(size.width) - 80, Double(size.height) - 220)
    }

    /// Camera that frames every top-level cluster, the same framing `refit` uses.
    func fitAllCamera() -> Camera? {
        guard size.width > 0 else { return nil }
        let avail = atlasChromePadding()
        if ws.graphAtlas, let a = store.atlas, !a.clusters.isEmpty {
            var lo = SIMD2(Double.infinity, .infinity), hi = -lo
            for c in a.clusters where c.level == 0 {
                lo = simd_min(lo, c.center - c.radius)
                hi = simd_max(hi, c.center + c.radius)
            }
            let ext = hi - lo
            let z = min(avail.x / max(ext.x, 1), avail.y / max(ext.y, 1))
            return Camera(zoom: z, pan: -(lo + hi) / 2 * z + SIMD2(0, 10))
        } else {
            let ext = (layout.map { simd_length($0.pos) }.max() ?? 100) + 90
            let z = min(1.5, max(0.3, min(avail.x, avail.y) / 2 / ext))
            return Camera(zoom: z, pan: SIMD2(0, 18))
        }
    }

    /// Camera that fills the view with one cluster, leaving a little margin inside the chrome.
    func fitClusterCamera(_ cl: AtlasCluster) -> Camera? {
        guard size.width > 0 else { return nil }
        let avail = atlasChromePadding() - SIMD2(48, 48)
        let span = max(cl.radius * 2, 1)
        let z = min(avail.x / span, avail.y / span)
        return Camera(zoom: z, pan: -cl.center * z + SIMD2(0, 10))
    }

    func isAtlasFitted(tolerance: Double = 0.05) -> Bool {
        guard let fitted = fitAllCamera() else { return true }
        let c = camera(Date())
        let zoomClose = abs(c.zoom - fitted.zoom) / max(abs(fitted.zoom), 1e-6) < tolerance
        let panClose = simd_length(c.pan - fitted.pan) < 16
        return zoomClose && panClose
    }

    func refit(animated: Bool, duration d: Double? = nil) {
        guard let dest = fitAllCamera() else { return }
        if ws.graphAtlas {
            fitZoom = GraphZoom.clamp(dest.zoom, fit: dest.zoom)
            setCamera(dest, animated: animated, duration: d)
        } else {
            fitZoom = GraphZoom.clamp(dest.zoom, fit: dest.zoom)
            setCamera(dest, animated: animated, duration: d)
        }
    }

    func maximizeCluster(_ cl: AtlasCluster) {
        guard let dest = fitClusterCamera(cl) else { return }
        setCamera(dest, animated: true, duration: atlasAnimDuration)
    }

    func screen(_ p: SIMD2<Double>, _ c: Camera) -> CGPoint {
        CGPoint(x: Double(size.width) / 2 + p.x * c.zoom + c.pan.x, y: Double(size.height) / 2 + p.y * c.zoom + c.pan.y)
    }
    func world(_ s: CGPoint, _ c: Camera) -> SIMD2<Double> {
        SIMD2((Double(s.x) - Double(size.width) / 2 - c.pan.x) / c.zoom, (Double(s.y) - Double(size.height) / 2 - c.pan.y) / c.zoom)
    }

    func nodeRadius(_ deg: Int, ring: Int = 1) -> Double { ring == 0 ? 9 : min(11, 2.6 + sqrt(Double(deg)) * 1.05) * (ring == 2 ? 0.8 : 1) }

    var matches: Set<Int> {
        guard let g = store.index, query.count >= 2 else { return [] }
        let q = query.lowercased()
        return Set(g.ids.indices.filter { g.names[$0].lowercased().contains(q) })
    }

    // MARK: Drawing

    func canvas(now: Date) -> some View {
        let c = camera(now)
        let m = matches
        return Canvas { ctx, sz in
            guard let g = store.index else { return }
            if ws.graphAtlas { drawAtlas(&ctx, g, c, m) } else { drawFocus(&ctx, g, c, now, m) }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { v in
                if gestureBase == nil { gestureBase = camera(Date()) }
                let b = gestureBase!
                setCamera(Camera(zoom: b.zoom, pan: b.pan + SIMD2(Double(v.translation.width), Double(v.translation.height))), animated: false)
            }
            .onEnded { _ in gestureBase = nil })
        .simultaneousGesture(MagnifyGesture()
            .onChanged { v in
                if gestureBase == nil { gestureBase = camera(Date()) }
                zoom(by: v.magnification, around: v.startLocation, base: gestureBase!)
            }
            .onEnded { _ in gestureBase = nil })
        .onContinuousHover { phase in
            switch phase {
            case .active(let loc): (hover, hoverCluster) = hitTest(loc)
            case .ended: hover = nil; hoverCluster = nil
            }
        }
        .onTapGesture(count: 2, coordinateSpace: .local) { loc in
            handleDoubleClick(loc)
        }
        .onTapGesture(count: 1, coordinateSpace: .local) { loc in
            scheduleClick(loc)
        }
    }

    func zoomOutToFloor() {
        let c = camera(Date())
        zoom(by: 0.001, around: CGPoint(x: size.width / 2, y: size.height / 2), base: c)
    }

    func zoom(by f: Double, around loc: CGPoint, base: Camera) {
        let nz = GraphZoom.clamp(base.zoom * f, fit: fitZoom)
        let w = world(loc, base)
        // keep the point under the cursor fixed
        let pan = SIMD2(Double(loc.x) - Double(size.width) / 2 - w.x * nz, Double(loc.y) - Double(size.height) / 2 - w.y * nz)
        setCamera(Camera(zoom: nz, pan: pan), animated: false)
    }

    func click(_ loc: CGPoint) {
        let (node, cluster) = hitTest(loc)
        if let i = node {
            if ws.graphAtlas { ws.graphAtlas = false; trail.removeAll() }
            if i == focus { open(i) } else { setFocus(i) }
        } else if ws.graphAtlas, let ci = cluster, let a = store.atlas {
            let cl = a.clusters[ci]
            let avail = min(Double(size.width) - 120, Double(size.height) - 240)
            let z = max(camera(Date()).zoom * 1.4, avail / (cl.radius * 2))
            setCamera(Camera(zoom: z, pan: -cl.center * z + SIMD2(0, 10)), animated: true)
        }
    }

    func scheduleClick(_ loc: CGPoint) {
        pendingClick?.cancel()
        let work = DispatchWorkItem { [self] in
            pendingClick = nil
            click(loc)
        }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    func handleDoubleClick(_ loc: CGPoint) {
        pendingClick?.cancel()
        pendingClick = nil
        let (node, cluster) = hitTest(loc)
        if let i = node {
            open(i)
            return
        }
        guard ws.graphAtlas else { return }
        if let ci = cluster, let a = store.atlas {
            maximizeCluster(a.clusters[ci])
        } else {
            refit(animated: true, duration: atlasAnimDuration)
        }
    }

    func hitTest(_ loc: CGPoint) -> (Int?, Int?) {
        guard let g = store.index else { return (nil, nil) }
        let c = camera(Date())
        if ws.graphAtlas {
            guard let a = store.atlas else { return (nil, nil) }
            let rel = c.zoom / fitZoom
            if showOrphans {
                var best: (Int, Double)? = nil
                for (i, p) in orphanPositions(a, g) {
                    let s = screen(p, c); let d = hypot(s.x - loc.x, s.y - loc.y)
                    if d < 6 && d < (best?.1 ?? .infinity) { best = (i, d) }
                }
                if let b = best { return (b.0, nil) }
            }
            if smooth(2.4, 3.4, rel) > 0.3 {
                var best: (Int, Double)? = nil
                for (i, p) in a.notePos {
                    let s = screen(p, c)
                    let d = hypot(s.x - loc.x, s.y - loc.y)
                    let r = max(7, nodeRadius(g.degree[i]) * min(1.6, c.zoom / fitZoom / 3) + 4)
                    if d < r && d < (best?.1 ?? .infinity) { best = (i, d) }
                }
                if let b = best { return (b.0, a.noteCluster[b.0]) }
            }
            let w = world(loc, c)
            let showSubs = smooth(1.3, 2.0, rel) > 0.4
            let hit = a.clusters.indices.filter { (a.clusters[$0].level == 1) == showSubs && simd_length(a.clusters[$0].center - w) < a.clusters[$0].radius }
            return (nil, hit.min { a.clusters[$0].radius < a.clusters[$1].radius })
        }
        let pos = currentPositions(Date())
        var best: (Int, Double)? = nil
        for n in layout {
            guard let p = pos[n.node] else { continue }
            let s = screen(p, c)
            let d = hypot(s.x - loc.x, s.y - loc.y)
            if d < max(10, nodeRadius(g.degree[n.node], ring: n.ring) * c.zoom + 5) && d < (best?.1 ?? .infinity) { best = (n.node, d) }
        }
        return (best?.0, nil)
    }

    func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

    /// Greedy, priority-ordered label placement: a label is drawn only where it fits.
    struct LabelPlacer {
        var taken: [CGRect] = []
        /// Draws only where it fits. `halo` paints a paper-colored stroke behind the glyphs
        /// (eight offset copies) and `outline` a thin tinted ring outside that, so labels read over edges.
        @discardableResult
        mutating func place(_ ctx: inout GraphicsContext, _ text: Text, at p: CGPoint, anchor: UnitPoint, force: Bool = false,
                            halo: (text: Text, width: CGFloat)? = nil, outline: Text? = nil, opacity: Double = 1) -> Bool {
            let r = ctx.resolve(text)
            let s = r.measure(in: CGSize(width: 520, height: 120))
            let rect = CGRect(x: p.x - s.width * anchor.x, y: p.y - s.height * anchor.y, width: s.width, height: s.height).insetBy(dx: -4, dy: -2)
            if !force && taken.contains(where: { $0.intersects(rect) }) { return false }
            taken.append(rect)
            var c = ctx
            c.opacity = opacity
            if let o = outline {
                let ro = c.resolve(o)
                let w = (halo?.width ?? 1.5) + 1.1
                for k in 0..<12 { let a = Double(k) / 12 * 2 * .pi; c.draw(ro, at: CGPoint(x: p.x + cos(a) * w, y: p.y + sin(a) * w), anchor: anchor) }
            }
            if let h = halo {
                let rh = c.resolve(h.text)
                for k in 0..<12 { let a = Double(k) / 12 * 2 * .pi; c.draw(rh, at: CGPoint(x: p.x + cos(a) * h.width, y: p.y + sin(a) * h.width), anchor: anchor) }
            }
            c.draw(r, at: p, anchor: anchor)
            return true
        }
    }

    func drawFocus(_ ctx: inout GraphicsContext, _ g: GraphIndex, _ c: Camera, _ now: Date, _ m: Set<Int>) {
        let t = progress(now, transitionStart)
        let pos = currentPositions(now)
        guard let f = focus, let cp = pos[f] else { return }
        let ink = Color.ink, accent = Color.cursorBlue
        let hoverN: Set<Int> = hover.map { g.neighbors($0).union([$0]) } ?? []
        func dimmed(_ i: Int) -> Bool { hover != nil && !hoverN.contains(i) && i != f }
        let center = screen(cp, c)

        // ruled circles, like a plate
        let r1 = layout.filter { $0.ring == 1 }.map { simd_length($0.pos) }.max() ?? 0
        let r2 = layout.filter { $0.ring == 2 }.map { simd_length($0.pos) }.min() ?? 0
        for (r, o) in [(r1, 0.09), (r2, 0.05)] where r > 0 {
            let rr = r * c.zoom
            ctx.stroke(Path(ellipseIn: CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2)), with: .color(ink.opacity(o * t)), lineWidth: 0.5)
        }
        let cr = nodeRadius(g.degree[f], ring: 0) * max(0.7, min(c.zoom, 1.4))
        GraphPlate.pool(&ctx, at: center, radius: max(40, cr * 5.4))
        // exiting nodes fade toward the old center
        for (i, p0) in exiting {
            let p = p0 + (cp - p0) * t * 0.4
            let s = screen(p, c); let r = nodeRadius(g.degree[i]) * c.zoom * (1 - t)
            if r > 0.3 { ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(ink.opacity(0.4 * (1 - t)))) }
        }
        // edges: second ring to its parents (hairlines), first ring among itself, center spokes
        let ring1 = layout.filter { $0.ring == 1 }
        let ring1Set = Set(ring1.map(\.node))
        for n in layout where n.ring == 2 {
            guard let p = pos[n.node] else { continue }
            let a = from[n.node] == nil ? t : 1
            for par in n.parents {
                guard let q = pos[par] else { continue }
                let hot = hover == n.node || hover == par
                var path = Path(); path.move(to: screen(p, c)); path.addLine(to: screen(q, c))
                ctx.stroke(path, with: .color(ink.opacity((hot ? 0.55 : (hover == nil ? 0.10 : 0.04)) * a)), lineWidth: hot ? 0.9 : 0.5)
            }
        }
        for n in ring1 {
            for j in g.out[n.node] where ring1Set.contains(j) {
                guard let p = pos[n.node], let q = pos[j] else { continue }
                let hot = hover == n.node || hover == j
                var path = Path(); path.move(to: screen(p, c))
                path.addQuadCurve(to: screen(q, c), control: screen((p + q) * 0.35 + cp * 0.3, c))
                let kind = g.edgeKind(n.node, j)
                let tone = kind == .related ? accent : ink
                ctx.stroke(path, with: .color(tone.opacity(hot ? 0.5 : (hover == nil ? (kind == .link ? 0.07 : 0.14) : 0.03))),
                           style: StrokeStyle(lineWidth: kind == .partOf ? 0.95 : 0.6, dash: kind == .related ? [1.5, 3] : []))
            }
        }
        for n in ring1 {
            guard let p = pos[n.node] else { continue }
            let a = from[n.node] == nil ? t : 1
            let hot = hover == n.node || hover == f
            var path = Path(); path.move(to: center); path.addLine(to: screen(p, c))
            let w = n.outgoing && n.incoming ? 1.3 : 0.8
            let kind = g.edgeKind(f, n.node)
            let style: StrokeStyle
            switch kind {
            case .partOf: style = StrokeStyle(lineWidth: w + 0.55, lineCap: .round)   // hierarchy reads as a firmer stem
            case .related: style = StrokeStyle(lineWidth: w, dash: [1.5, 3])
            case .link: style = n.outgoing ? StrokeStyle(lineWidth: w) : StrokeStyle(lineWidth: w, dash: [3, 3])
            }
            let tone = kind == .related ? accent : (kind == .partOf ? Color.muted : ink)
            ctx.stroke(path, with: .color(tone.opacity((hot ? 0.75 : (hover == nil ? (kind == .link ? 0.32 : 0.42) : 0.1)) * a)), style: style)
            if kind == .partOf {
                // a small open chevron halfway along, pointing child → parent
                let toParent = g.partOf[f].contains(n.node)
                let (c0, p0) = toParent ? (center, screen(p, c)) : (screen(p, c), center)
                let dx = p0.x - c0.x, dy = p0.y - c0.y, len = max(1, (dx * dx + dy * dy).squareRoot())
                let ux = dx / len, uy = dy / len, m = CGPoint(x: c0.x + dx * 0.55, y: c0.y + dy * 0.55), k = 3.4
                var head = Path()
                head.move(to: CGPoint(x: m.x - ux * k - uy * k, y: m.y - uy * k + ux * k))
                head.addLine(to: m)
                head.addLine(to: CGPoint(x: m.x - ux * k + uy * k, y: m.y - uy * k - ux * k))
                ctx.stroke(head, with: .color(tone.opacity((hot ? 0.8 : (hover == nil ? 0.5 : 0.1)) * a)), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
            }
        }
        // nodes
        var placer = LabelPlacer()
        let order = layout.sorted { ($0.ring, -g.degree[$0.node]) < ($1.ring, -g.degree[$1.node]) }
        for n in order.reversed() {
            guard let p = pos[n.node] else { continue }
            let s = screen(p, c)
            let a = (from[n.node] == nil ? t : 1) * (dimmed(n.node) ? 0.25 : 1)
            let r = nodeRadius(g.degree[n.node], ring: n.ring) * max(0.7, min(c.zoom, 1.4))
            let rect = CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)
            let tint = n.ring == 0 ? accent : ClusterPalette.color(g.folders[n.node].split(separator: "/").first.map(String.init) ?? "vault")
            if n.ring == 0 {
                ctx.fill(Path(ellipseIn: rect), with: .color(accent))
            } else if n.ring == 1 && !n.outgoing {
                // linked *from* this note only: a hollow ring, like a citation
                ctx.fill(Path(ellipseIn: rect), with: .color(Color.paper))
                ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(0.95 * a)), lineWidth: 1.3)
            } else {
                ctx.fill(Path(ellipseIn: rect), with: .color(tint.opacity((n.ring == 2 ? 0.5 : 0.92) * a)))
            }
            if m.contains(n.node) { ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -3.5, dy: -3.5)), with: .color(accent), lineWidth: 1.2) }
        }
        // labels, by priority: center, hover, search hits, ring 1, ring 2
        let prio = layout.sorted { a, b in
            func pr(_ n: FocusNode) -> Int { n.ring == 0 ? 0 : (n.node == hover ? 1 : (m.contains(n.node) ? 2 : (hoverN.contains(n.node) ? 3 : n.ring + 3))) }
            return (pr(a), -g.degree[a.node]) < (pr(b), -g.degree[b.node])
        }
        for n in prio {
            guard let p = pos[n.node] else { continue }
            if from[n.node] == nil && t < 0.6 { continue }
            let s = screen(p, c)
            let r = nodeRadius(g.degree[n.node], ring: n.ring) * max(0.7, min(c.zoom, 1.4))
            let isHot = n.node == hover || n.ring == 0
            let size: CGFloat = n.ring == 0 ? 17 : (n.ring == 1 ? 12.5 : 10.5)
            let color: Color = n.ring == 0 ? Color.ink : (dimmed(n.node) ? Color.faint.opacity(0.6) : (n.ring == 2 ? Color.muted : Color.ink))
            let base = Text(g.names[n.node]).font(n.ring == 0 ? Theme.titleSerif(size) : Theme.serif(size, bold: isHot))
            let text = base.foregroundColor(color)
            let dir = n.ring == 0 ? SIMD2(0.0, 1.0) : simd_normalize(p - cp)
            let anchor: UnitPoint
            var at: CGPoint
            if n.ring == 0 {
                anchor = .top; at = CGPoint(x: s.x, y: s.y + r + 8)
                let folder = g.folders[n.node].split(separator: "/").last.map(String.init) ?? ""
                if !folder.isEmpty {
                    let cap = GraphPlate.smallCaps(folder, size: 10, tracking: 1.4).foregroundColor(Color.faint)
                    placer.place(&ctx, cap, at: CGPoint(x: s.x, y: s.y - r - 9), anchor: .bottom, force: true, halo: (GraphPlate.smallCaps(folder, size: 10, tracking: 1.4).foregroundColor(Color.paper), 1.6))
                }
            }
            else if dir.x > 0.35 { anchor = .leading; at = CGPoint(x: s.x + r + 5, y: s.y) }
            else if dir.x < -0.35 { anchor = .trailing; at = CGPoint(x: s.x - r - 5, y: s.y) }
            else if dir.y > 0 { anchor = .top; at = CGPoint(x: s.x, y: s.y + r + 3) }
            else { anchor = .bottom; at = CGPoint(x: s.x, y: s.y - r - 3) }
            placer.place(&ctx, text, at: at, anchor: anchor, force: isHot, halo: (base.foregroundColor(Color.paper), 2))
        }
        if layout.count == 1 {
            let tx = Text("No links yet. Write a [[wikilink]] and this note joins the map.").font(Theme.serif(14, italic: true)).foregroundColor(Color.faint)
            ctx.draw(tx, at: CGPoint(x: center.x, y: center.y + 60), anchor: .top)
        }
    }

    func atlasColors(_ a: Atlas) -> [Color] {
        let tops = a.clusters.filter { $0.level == 0 }.sorted { $0.members.count > $1.members.count }.map { $0.key.isEmpty ? "vault" : $0.key }
        ClusterPalette.assign(tops)
        return a.clusters.indices.map { clusterColor(a, $0) }
    }

    func clusterColor(_ a: Atlas, _ ci: Int) -> Color {
        let top = a.clusters[ci].parent ?? ci
        return ClusterPalette.color(a.clusters[top].key.isEmpty ? "vault" : a.clusters[top].key)
    }

    /// Draw links in the space between regions.
    func atlasConnections(_ ctx: inout GraphicsContext, _ a: Atlas, edges: [(Int, Int, Int)],
                          level: Int, hovered: Int?, fade: Double, camera c: Camera, view: CGRect) {
        guard fade > 0.01, let maxWeight = edges.first?.2, maxWeight > 0 else { return }

        // The even-odd clip keeps links out of every disc, including regions between the endpoints.
        var mask = Path()
        mask.addRect(view)
        for cl in a.clusters where cl.level == level {
            let p = screen(cl.center, c), r = cl.radius * c.zoom
            let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            if rect.intersects(view) { mask.addEllipse(in: rect) }
        }
        var links = ctx
        links.clip(to: mask, style: FillStyle(eoFill: true))

        for (x, y, weight) in edges {
            let p = screen(a.clusters[x].center, c), q = screen(a.clusters[y].center, c)
            let bounds = CGRect(x: min(p.x, q.x), y: min(p.y, q.y),
                                width: abs(p.x - q.x), height: abs(p.y - q.y)).insetBy(dx: -2, dy: -2)
            guard bounds.intersects(view) else { continue }
            var path = Path()
            path.move(to: p); path.addLine(to: q)
            let strength = sqrt(Double(weight) / Double(maxWeight))
            let hot = hovered != nil
            let opacity = hot ? 0.72 : 0.11 + 0.19 * strength
            let width = hot ? 1.4 : 0.5 + 0.7 * strength
            links.stroke(path, with: .color((hot ? Color.cursorBlue : Color.ink).opacity(opacity * fade)),
                         style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    func drawAtlas(_ ctx: inout GraphicsContext, _ g: GraphIndex, _ c: Camera, _ m: Set<Int>) {
        guard let a = store.atlas else { return }
        let ink = Color.ink, accent = Color.cursorBlue, paper = Color.paper
        let rel = c.zoom / fitZoom
        let subA = smooth(1.3, 2.0, rel)
        let noteA = smooth(2.4, 3.4, rel)
        let labelSpacing = Atlas.spacing * c.zoom
        let view = CGRect(origin: .zero, size: size).insetBy(dx: -60, dy: -60)
        let currentIdx = ws.currentPath.flatMap { g.index[$0] }
        var placer = LabelPlacer()
        let colors = atlasColors(a)

        // At rest, show the strongest routes. Hover reveals every link for that region.
        // Cross-fade levels so their links never stack up as the atlas zooms in.
        let topHover = hoverCluster.map { a.clusters[$0].parent ?? $0 }
        let subHover = hoverCluster.flatMap { a.clusters[$0].level == 1 ? $0 : nil }
        let topEdges = topHover.map { h in a.topEdges.filter { $0.0 == h || $0.1 == h } } ?? a.topOverviewEdges
        atlasConnections(&ctx, a, edges: topEdges, level: 0, hovered: topHover,
                         fade: 1 - subA, camera: c, view: view)
        if subA > 0.01 && noteA < 0.99 {
            let subEdges = subHover.map { h in a.subEdges.filter { $0.0 == h || $0.1 == h } } ?? a.subOverviewEdges
            atlasConnections(&ctx, a, edges: subEdges, level: 1, hovered: subHover,
                             fade: subA * (1 - noteA), camera: c, view: view)
        }
        // cluster discs, tinted by their region's color
        for (ci, cl) in a.clusters.enumerated() {
            let s = screen(cl.center, c), r = cl.radius * c.zoom
            let rect = CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)
            guard rect.intersects(view) else { continue }
            let tint = colors[ci]
            let isHover = hoverCluster == ci
            let hasCurrent = currentIdx.map { cl.members.contains($0) } ?? false
            if cl.level == 0 {
                let fill = 0.055 + (isHover && subA < 0.5 ? 0.04 : 0) + (hasCurrent ? 0.025 : 0)
                GraphPlate.region(&ctx, rect: rect, color: tint, fill: fill, rule: hasCurrent || isHover ? 0.45 : 0.28)
                ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(hasCurrent || isHover ? 0.75 : 0.5)), lineWidth: hasCurrent || isHover ? 1.15 : 0.7)
            } else if subA > 0.01 {
                let fade = subA * (1 - noteA * 0.4)
                GraphPlate.region(&ctx, rect: rect, color: tint, fill: (0.05 + (isHover ? 0.04 : 0)) * fade, rule: 0.3 * fade)
                ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(0.4 * subA)), style: StrokeStyle(lineWidth: 0.6, dash: noteA > 0.5 ? [2, 3] : []))
            }
        }
        // orphans, if asked for: the faintest ink on the page
        let orphans = orphanPositions(a, g)
        for (i, p) in orphans {
            let s = screen(p, c)
            guard view.contains(s) else { continue }
            let r = max(1.4, min(3, 1.2 * sqrt(c.zoom / fitZoom)))
            let hot = hover == i || m.contains(i)
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: 2 * r, height: 2 * r)), with: .color(hot ? accent : ink.opacity(0.2)))
        }
        // notes
        if noteA > 0.01 {
            let hoverN: Set<Int> = hover.map { g.neighbors($0).union([$0]) } ?? []
            if let h = hover, let hp = a.notePos[h] {
                for j in g.neighbors(h) { if let q = a.notePos[j] {
                    var path = Path(); path.move(to: screen(hp, c)); path.addLine(to: screen(q, c))
                    ctx.stroke(path, with: .color(ink.opacity(0.5)), lineWidth: 0.7)
                } }
            }
            for (i, p) in a.notePos where i == currentIdx || i == hover {
                let s = screen(p, c)
                guard view.contains(s) else { continue }
                let r = nodeRadius(g.degree[i]) * min(1.5, max(0.5, rel / 3.5))
                GraphPlate.pool(&ctx, at: s, radius: max(16, r * 3.6), alpha: (i == currentIdx ? 0.16 : 0.09) * noteA)
            }
            for (i, p) in a.notePos {
                let s = screen(p, c)
                guard view.contains(s) else { continue }
                let r = nodeRadius(g.degree[i]) * min(1.5, max(0.5, rel / 3.5))
                let dim = hover != nil && !hoverN.contains(i)
                let rect = CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)
                let tint = a.noteCluster[i].map { colors[$0] } ?? ink
                if i == currentIdx {
                    ctx.fill(Path(ellipseIn: rect), with: .color(accent.opacity(noteA)))
                } else {
                    ctx.fill(Path(ellipseIn: rect), with: .color(tint.opacity(noteA * (dim ? 0.2 : 0.9))))
                }
                if m.contains(i) { ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -3, dy: -3)), with: .color(accent), lineWidth: 1.2) }
            }
        } else if !m.isEmpty || currentIdx != nil {
            for i in m.union(currentIdx.map { [$0] } ?? []) { if let p = a.notePos[i] {
                let s = screen(p, c); let r = i == currentIdx ? 3.6 : 2.6
                if i == currentIdx { GraphPlate.pool(&ctx, at: s, radius: 18, alpha: 0.14) }
                ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(i == currentIdx ? accent : ink.opacity(0.7)))
            } }
        }

        // Labels. Priority: hovered note, current note, search hits, big region titles,
        // sub-region titles, then notes by link count. Each gets a paper halo.
        let haloW: CGFloat = 2.2
        if let h = hover, let p = a.notePos[h] ?? orphans[h] {
            let sp = screen(p, c)
            let t = Text(g.names[h]).font(Theme.serif(13.5, bold: true))
            placer.place(&ctx, t.foregroundColor(ink), at: CGPoint(x: sp.x, y: sp.y - 9), anchor: .bottom, force: true, halo: (t.foregroundColor(paper), haloW))
        }
        if let ci = currentIdx, let p = a.notePos[ci] {
            let sp = screen(p, c)
            let t = Text(g.names[ci]).font(Theme.serif(12.5, bold: true))
            placer.place(&ctx, t.foregroundColor(accent), at: CGPoint(x: sp.x, y: sp.y + 7), anchor: .top, halo: (t.foregroundColor(paper), haloW))
        }
        for i in m.prefix(40) { if let p = a.notePos[i] {
            let sp = screen(p, c)
            let t = Text(g.names[i]).font(Theme.serif(11.5))
            placer.place(&ctx, t.foregroundColor(ink), at: CGPoint(x: sp.x, y: sp.y + 6), anchor: .top, halo: (t.foregroundColor(paper), haloW))
        } }
        // Region titles: letterspaced small caps in ink, a short rule in the region's color, the count in italic.
        let tops = a.clusters.indices.filter { a.clusters[$0].level == 0 }.sorted { a.clusters[$0].members.count > a.clusters[$1].members.count }
        let topFade = 1 - 0.82 * smooth(1.5, 3.0, rel)
        for ci in tops {
            let cl = a.clusters[ci]
            let s = screen(cl.center, c), r = cl.radius * c.zoom
            guard CGRect(x: s.x - r, y: s.y - r, width: 2 * r, height: 2 * r).intersects(view) else { continue }
            let size = CGFloat(min(16, max(11.5, r / 9)))
            let tint = colors[ci]
            let title = GraphPlate.smallCaps(cl.label, size: size, tracking: max(1.05, size * 0.09))
            let count = Text("\(cl.members.count) notes").font(Theme.serif(11, italic: true))
            let at = subA > 0.5 ? CGPoint(x: s.x, y: s.y - r * 0.55) : s
            let placed = placer.place(&ctx, title.foregroundColor(ink), at: at, anchor: .center, force: ci == tops.first,
                                      halo: (title.foregroundColor(paper), 2.2), opacity: topFade)
            if placed && subA < 0.5 {
                let ruleW = min(72, max(28, size * CGFloat(min(cl.label.count, 14)) * 0.38))
                let y = at.y + size * 0.7
                var rule = Path()
                rule.move(to: CGPoint(x: at.x - ruleW / 2, y: y))
                rule.addLine(to: CGPoint(x: at.x + ruleW / 2, y: y))
                ctx.stroke(rule, with: .color(tint.opacity(0.7 * topFade)), lineWidth: 0.6)
                placer.place(&ctx, count.foregroundColor(Color.muted), at: CGPoint(x: at.x, y: y + 5), anchor: .top, force: true,
                             halo: (count.foregroundColor(paper), 1.6), opacity: topFade * (1 - subA * 2))
            }
        }
        if subA > 0.3 {
            let subs = a.clusters.indices.filter { a.clusters[$0].level == 1 }.sorted { a.clusters[$0].members.count > a.clusters[$1].members.count }
            for ci in subs {
                let cl = a.clusters[ci]
                let s = screen(cl.center, c), r = cl.radius * c.zoom
                guard view.contains(s), r > 14 else { continue }
                let size = CGFloat(min(13, max(10.5, r / 6))) * (noteA > 0.5 ? 0.85 : 1)
                let t = GraphPlate.smallCaps(cl.label, size: size, tracking: 0.95)
                let at = noteA > 0.5 ? CGPoint(x: s.x, y: s.y - r - 3) : s
                placer.place(&ctx, t.foregroundColor(ink.opacity(0.8)), at: at, anchor: noteA > 0.5 ? .bottom : .center,
                             halo: (t.foregroundColor(paper), 1.8), opacity: subA * (1 - noteA * 0.25))
            }
        }
        if noteA > 0.5 && labelSpacing > 11 {
            let visible = a.notePos.filter { view.contains(screen($0.value, c)) }.sorted { g.degree[$0.key] > g.degree[$1.key] }.prefix(500)
            for (i, p) in visible {
                let s = screen(p, c)
                let t = Text(g.names[i]).font(Theme.serif(labelSpacing > 22 ? 12 : 10.5))
                placer.place(&ctx, t.foregroundColor(hover != nil && hover != i ? Color.faint : ink.opacity(0.88)), at: CGPoint(x: s.x, y: s.y + 5), anchor: .top, halo: (t.foregroundColor(paper), 1.6))
            }
        }
    }

    // MARK: Chrome

    var header: some View {
        HStack(spacing: 12) {
            if !docked { NavChevrons(ws: ws) }
            PlateChoice(options: [("Focus", false), ("Atlas", true)], value: $ws.graphAtlas)
            if ws.graphAtlas {
                PlateChoice(options: [("Folders", Atlas.Grouping.folders), ("Tags", .tags)], value: $grouping)
            }
            filterMenu
            HStack(spacing: 8) {
                Text("find").font(.custom("LMRomanCaps10-Regular", size: 10)).tracking(1.2).foregroundStyle(Color.faint)
                TextField("a note", text: $query).textFieldStyle(.plain).font(Theme.serif(13)).focused($searchFocused)
                    .onSubmit { jumpToMatch() }
            }
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 0.5) }
            .frame(width: 148)
            Spacer(minLength: 0)
            if docked {
                Button { ws.closeGraphPane() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted).frame(width: 22, height: 22) }
                    .buttonStyle(.plain).help("Close graph pane (⌘W)")
            } else {
                Button { ws.openGraphPane(atlas: ws.graphAtlas) } label: { Image(systemName: "rectangle.righthalf.inset.filled").font(.system(size: 11.5)).foregroundStyle(Color.muted).frame(width: 22, height: 22) }
                    .buttonStyle(.plain).help("Keep open as a pane beside your notes")
                Button { ws.show(.graph) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted).frame(width: 22, height: 22) }
                    .buttonStyle(.plain).help("Close (Esc)")
            }
        }
        .controlSize(.small)
        .padding(.leading, docked ? 12 : 16).padding(.trailing, docked ? 10 : 12).padding(.top, 6).frame(height: 40)
    }

    var filterMenu: some View {
        Menu {
            Section("Folder") {
                Button(folderFilter.isEmpty ? "✓ Whole vault" : "Whole vault") { folderFilter = "" }
                ForEach(topFolders, id: \.self) { f in Button(folderFilter == f ? "✓ \(f)" : f) { folderFilter = f } }
            }
            Section("Tag") {
                Button(tagFilter.isEmpty ? "✓ Any tag" : "Any tag") { tagFilter = "" }
                ForEach(topTags, id: \.self) { t in Button(tagFilter == t ? "✓ #\(t)" : "#\(t)") { tagFilter = t } }
            }
            Divider()
            Toggle("Show orphans", isOn: $showOrphans)
            Toggle("Hierarchy only (partOf)", isOn: $hierarchyOnly)
            Section("Recency") {
                Slider(value: $recency, in: 0...0.995).controlSize(.mini)
                Text(recencyLabel).foregroundStyle(Color.faint)
            }
            if !folderFilter.isEmpty || !tagFilter.isEmpty || recency > 0 { Button("Clear filters") { folderFilter = ""; tagFilter = ""; recency = 0 } }
        } label: {
            HStack(spacing: 4) {
                Text(filterLabel == "Filter" ? "filter" : filterLabel)
                    .font(filterLabel == "Filter" ? .custom("LMRomanCaps10-Regular", size: 11) : Theme.serif(12.5))
                    .tracking(filterLabel == "Filter" ? 1.15 : 0)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(filterLabel == "Filter" ? Color.control : Color.ink)
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    var filterLabel: String {
        var parts: [String] = []
        if !folderFilter.isEmpty { parts.append(folderFilter) }
        if !tagFilter.isEmpty { parts.append("#" + tagFilter) }
        if hierarchyOnly && !ws.graphAtlas { parts.append("Hierarchy") }
        return parts.isEmpty ? "Filter" : parts.joined(separator: " · ")
    }
    var topFolders: [String] {
        guard let snap = ws.snapshot else { return [] }
        let tops = Set(snap.folders.compactMap { $0.split(separator: "/").first.map(String.init) })
        var out = tops.sorted()
        if !folderFilter.isEmpty && !out.contains(folderFilter) { out.append(folderFilter) }
        if let cur = ws.currentNote?.folder, !cur.isEmpty, cur.contains("/") { out.append(cur) }
        return out
    }
    var topTags: [String] {
        (ws.snapshot?.tags ?? [:]).sorted { $0.value.count > $1.value.count }.prefix(20).map(\.key)
    }
    var recencyLabel: String {
        guard recency > 0.001, let g = store.index else { return "Any time" }
        return "Since " + cutoffDate(g).formatted(.dateTime.month(.abbreviated).year())
    }
    var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button { back() } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(Color.muted).help("Back (⌫)")
            if let g = store.index {
                ForEach(Array(trail.suffix(6).enumerated()), id: \.offset) { k, i in
                    Text(g.names[i]).font(Theme.serif(12.5)).foregroundStyle(Color.muted).lineLimit(1)
                        .onTapGesture { jumpBack(to: trail.count - min(6, trail.count) + k) }
                    Image(systemName: "chevron.right").font(.system(size: 7.5)).foregroundStyle(Color.faint)
                }
                if let f = focus { Text(g.names[f]).font(Theme.serif(12.5, bold: true)).foregroundStyle(Color.ink).lineLimit(1) }
            }
            Spacer()
        }
        .padding(.horizontal, 26).frame(height: 24)
        .transition(.opacity)
    }

    func jumpBack(to k: Int) {
        guard trail.indices.contains(k) else { return }
        let target = trail[k]
        trail = Array(trail.prefix(k))
        setFocus(target, record: false)
    }

    /// Orphans (no links) as faint satellites just outside their region's rim; regionless ones
    /// orbit the whole map. Only drawn when "Show orphans" is on.
    func orphanPositions(_ a: Atlas, _ g: GraphIndex) -> [Int: SIMD2<Double>] {
        guard showOrphans, !a.orphans.isEmpty else { return [:] }
        let tops = a.clusters.filter { $0.level == 0 }
        var byKey: [String: AtlasCluster] = [:]
        for c in tops { byKey[c.key.lowercased()] = c }
        var lo = SIMD2(Double.infinity, .infinity), hi = -lo
        for c in tops { lo = simd_min(lo, c.center - c.radius); hi = simd_max(hi, c.center + c.radius) }
        let mid = tops.isEmpty ? .zero : (lo + hi) / 2
        let outer = tops.isEmpty ? 200 : simd_length(hi - lo) / 2
        var out: [Int: SIMD2<Double>] = [:]
        for i in a.orphans {
            var h: UInt64 = 0xcbf29ce484222325
            for b in g.ids[i].utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
            let ang = Double(h % 10_000) / 10_000 * 2 * .pi, jit = Double((h >> 20) % 1000) / 1000
            let top = g.folders[i].split(separator: "/").first.map { String($0).lowercased() } ?? ""
            if let c = byKey[top] {
                out[i] = c.center + SIMD2(cos(ang), sin(ang)) * (c.radius + Atlas.spacing * (0.7 + jit * 1.4))
            } else {
                out[i] = mid + SIMD2(cos(ang), sin(ang)) * (outer + Atlas.spacing * (1.5 + jit * 2))
            }
        }
        return out
    }

    @ViewBuilder var legendKeys: some View {
        HStack(spacing: 5) { Circle().fill(Color.ink).frame(width: 7, height: 7); Text("links to") }
        HStack(spacing: 5) { Circle().strokeBorder(Color.ink, lineWidth: 1).frame(width: 8, height: 8); Text("links here") }
        HStack(spacing: 5) { Circle().fill(Color.muted.opacity(0.6)).frame(width: 6, height: 6); Text("two steps away") }
        HStack(spacing: 5) { Capsule().fill(Color.muted).frame(width: 16, height: 2); Text("part of ›") }
        HStack(spacing: 5) { Text("┄").foregroundStyle(Color.cursorBlue); Text("related") }
    }

    var legend: some View {
        HStack(spacing: 12) {
            if ws.graphAtlas {
                ViewThatFits(in: .horizontal) {
                    Text("Hover a region to trace links · double-click to zoom · Esc fits all, again closes").foregroundStyle(Color.faint).lineLimit(1)
                    Text("Hover to trace links · double-click to zoom · Esc fits all").foregroundStyle(Color.faint).lineLimit(1)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        legendKeys
                        Text("click to travel · double-click or ↩ opens · Esc closes").foregroundStyle(Color.faint).lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        legendKeys
                        Text("click travels · ↩ opens · Esc closes").foregroundStyle(Color.faint).lineLimit(1)
                    }
                    HStack(spacing: 8) { legendKeys }
                }
            }
            Spacer(minLength: 0)
        }
        .font(Theme.serif(11, italic: true)).foregroundStyle(Color.muted)
        .padding(.horizontal, 16).padding(.bottom, 12).frame(height: 30)
    }

    func jumpToMatch() {
        guard let g = store.index else { return }
        let q = query.lowercased()
        guard let best = matches.min(by: { ((g.names[$0].lowercased() != q) ? 1 : 0, g.names[$0].count) < ((g.names[$1].lowercased() != q) ? 1 : 0, g.names[$1].count) }) else { return }
        if ws.graphAtlas { ws.graphAtlas = false }
        setFocus(best)
        searchFocused = false
    }

    func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { e in
            // Local monitors receive events for every window. Leave Settings and other
            // windows alone, even when their pointer coordinates overlap the graph.
            guard let w = e.window, w === hostWindow.view?.window, let content = w.contentView else { return e }
            let p = e.locationInWindow
            var loc = CGPoint(x: p.x, y: content.bounds.height - p.y)
            guard frameInWindow.contains(loc) else { return e }
            if docked {
                guard ws.overlay == .none else { return e }
            } else {
                guard ws.overlay == .graph else { return e }
            }
            loc = CGPoint(x: loc.x - frameInWindow.minX, y: loc.y - frameInWindow.minY)
            let base = camera(Date())
            if e.modifierFlags.contains(.command) || !e.hasPreciseScrollingDeltas {
                zoom(by: exp(Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), around: loc, base: base)
            } else {
                setCamera(Camera(zoom: base.zoom, pan: base.pan + SIMD2(Double(e.scrollingDeltaX), Double(e.scrollingDeltaY))), animated: false)
            }
            return nil
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in
            guard !docked, ws.overlay == .graph, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return e }
            // Exact modifiers only, so ⌘↩ (read/edit), ⇧⌘F (vault search) and ⌃⌘F (focus mode)
            // still reach the menu while the graph is open.
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            switch e.keyCode {
            case 36 where mods.isEmpty, 76 where mods.isEmpty: if let f = hover ?? focus { open(f) }; return nil   // return / enter
            case 51 where mods.isEmpty: back(); return nil                                                        // delete
            case 3 where mods == [.command]: searchFocused = true; return nil                                     // ⌘F
            case 53 where mods.isEmpty || mods == [.shift]:
                // Esc fits all when a folder fills the atlas; a second Esc still closes the overlay.
                if ws.graphAtlas, !isAtlasFitted() {
                    refit(animated: true, duration: atlasAnimDuration)
                    return nil
                }
                return e
            default: return e
            }
        }) { monitors.append(m) }
    }
}

@MainActor
private final class GraphWindowReference {
    weak var view: NSView?
}

private struct GraphWindowReader: NSViewRepresentable {
    let reference: GraphWindowReference

    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        reference.view = view
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        reference.view = view
    }
}
