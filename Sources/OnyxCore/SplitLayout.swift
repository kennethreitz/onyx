import Foundation

/// Saved split/tab layout for one vault: axis, ratios, and the tabs (or docked graph) in each pane.
/// Stored beside the other per-vault keys (`recent`, `treeSort`).
public struct SplitLayout: Codable, Equatable, Sendable {
    public enum Axis: String, Codable, Sendable { case vertical, horizontal }

    public struct Tab: Codable, Equatable, Sendable {
        public var path: String?
        public var isGraph: Bool

        public init(path: String?, isGraph: Bool = false) {
            self.path = path
            self.isGraph = isGraph
        }
    }

    public struct Pane: Codable, Equatable, Sendable {
        public var path: String?
        public var isGraph: Bool
        public var tabs: [Tab]
        public var activeTab: Int

        public init(path: String?, isGraph: Bool = false) {
            self.path = path
            self.isGraph = isGraph
            self.tabs = [Tab(path: path, isGraph: isGraph)]
            self.activeTab = 0
        }

        public init(tabs: [Tab], activeTab: Int = 0) {
            let safeTabs = tabs.isEmpty ? [Tab(path: nil, isGraph: false)] : tabs
            let safeActive = min(max(activeTab, 0), safeTabs.count - 1)
            self.tabs = safeTabs
            self.activeTab = safeActive
            self.path = safeTabs[safeActive].path
            self.isGraph = safeTabs[safeActive].isGraph
        }

        private enum CodingKeys: String, CodingKey {
            case path, isGraph, tabs, activeTab
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let legacyPath = try c.decodeIfPresent(String.self, forKey: .path)
            let legacyGraph = try c.decodeIfPresent(Bool.self, forKey: .isGraph) ?? false
            if let decodedTabs = try c.decodeIfPresent([Tab].self, forKey: .tabs), !decodedTabs.isEmpty {
                let decodedActive = try c.decodeIfPresent(Int.self, forKey: .activeTab) ?? 0
                let clamped = min(max(decodedActive, 0), decodedTabs.count - 1)
                self.tabs = decodedTabs
                self.activeTab = clamped
                self.path = decodedTabs[clamped].path
                self.isGraph = decodedTabs[clamped].isGraph
            } else {
                self.path = legacyPath
                self.isGraph = legacyGraph
                self.tabs = [Tab(path: legacyPath, isGraph: legacyGraph)]
                self.activeTab = 0
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            let safeTabs = tabs.isEmpty ? [Tab(path: path, isGraph: isGraph)] : tabs
            let clamped = min(max(activeTab, 0), safeTabs.count - 1)
            try c.encodeIfPresent(safeTabs[clamped].path, forKey: .path)
            try c.encode(safeTabs[clamped].isGraph, forKey: .isGraph)
            try c.encode(safeTabs, forKey: .tabs)
            try c.encode(clamped, forKey: .activeTab)
        }
    }

    public var axis: Axis
    public var ratios: [Double]
    public var panes: [Pane]
    public var focused: Int

    public init(axis: Axis, ratios: [Double], panes: [Pane], focused: Int) {
        self.axis = axis
        self.ratios = ratios
        self.panes = panes
        self.focused = focused
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    public static func decode(_ data: Data) -> SplitLayout? {
        try? JSONDecoder().decode(SplitLayout.self, from: data)
    }

    /// Keep graph panes and tabs whose notes still exist, remap focus and active tabs, and clamp
    /// ratios to a `minPane` floor in `total` points along the axis. Nil when nothing useful remains.
    public func sanitized(existing: (String) -> Bool, total: Double, minPane: Double = PaneRatios.minPane) -> SplitLayout? {
        var kept: [Pane] = []
        var keptRatios: [Double] = []
        let r = PaneRatios.normalized(ratios, count: panes.count)
        let oldFocused = panes.isEmpty ? 0 : min(max(focused, 0), panes.count - 1)
        var newFocused = 0
        for (i, p) in panes.enumerated() {
            let sourceTabs = p.tabs.isEmpty ? [Tab(path: p.path, isGraph: p.isGraph)] : p.tabs
            let oldActive = min(max(p.activeTab, 0), sourceTabs.count - 1)
            var keptTabs: [Tab] = []
            var fallbackActive = 0
            for (ti, t) in sourceTabs.enumerated() {
                let keepTab = t.isGraph || (t.path.map(existing) ?? false)
                guard keepTab else { continue }
                if ti <= oldActive { fallbackActive = keptTabs.count }
                keptTabs.append(t)
            }
            guard !keptTabs.isEmpty else { continue }
            let mappedActive: Int
            let activeTab = sourceTabs[oldActive]
            if activeTab.isGraph || (activeTab.path.map(existing) ?? false) {
                var idx = 0
                for ti in 0..<oldActive {
                    let t = sourceTabs[ti]
                    if t.isGraph || (t.path.map(existing) ?? false) { idx += 1 }
                }
                mappedActive = idx
            } else {
                mappedActive = min(fallbackActive, keptTabs.count - 1)
            }
            if i == oldFocused { newFocused = kept.count }
            kept.append(Pane(tabs: keptTabs, activeTab: mappedActive))
            keptRatios.append(i < r.count ? r[i] : 0)
        }
        guard kept.contains(where: { !$0.isGraph && $0.path != nil }) else { return nil }
        if !kept.indices.contains(newFocused) || kept[newFocused].isGraph {
            newFocused = kept.indices.first(where: { !kept[$0].isGraph }) ?? 0
        }
        if kept.count == 1 {
            return SplitLayout(axis: axis, ratios: [1], panes: kept, focused: 0)
        }
        let clamped = PaneRatios.clamped(keptRatios, count: kept.count, total: total, minPane: minPane)
        return SplitLayout(axis: axis, ratios: clamped, panes: kept, focused: newFocused)
    }
}

/// Whether this process may write per-vault session state (split layout, etc.).
/// Screenshot and test hooks share the installed app's defaults, so they must not.
public enum SessionPersistence {
    public static func isEnabled(environment env: [String: String] = ProcessInfo.processInfo.environment,
                                 arguments: [String] = CommandLine.arguments,
                                 vaultPath: String?) -> Bool {
        if env["ONYX_SHOT_QUIET"] == "1" { return false }
        if env["ONYX_NO_DEFAULT_VAULT"] != nil { return false }
        if env["ONYX_TYPE_TEST"] != nil { return false }
        if env["ONYX_KEY_SELFTEST"] != nil { return false }
        if env["ONYX_SCROLL_TEST"] != nil { return false }
        if env["ONYX_OPEN_SETTINGS"] != nil { return false }
        if arguments.contains("--split") || arguments.contains("--pane-ratios") { return false }
        if let p = vaultPath, p.hasPrefix("/tmp/") || p.hasPrefix("/private/tmp/") { return false }
        return true
    }
}
