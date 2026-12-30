import Foundation

/// What ⌘W (the Close Pane / Close Tab binding) does when it reaches the key monitor.
public enum CloseShortcut {
    public enum Action: Equatable {
        /// Close the active tab in the focused pane and swallow the event.
        case closeTab
        /// Close the focused pane (reusing the Close Pane command) and swallow the event.
        case closePane
        /// Leave the event alone so File ▸ Close closes the window (or an auxiliary window such as Settings).
        case fallThrough
    }

    /// In the vault window, ⌘W closes the active tab when the focused pane has multiple tabs,
    /// otherwise closes the focused pane whenever the editor is split. With one pane and one tab,
    /// and in any other window (Settings, update windows, sheets), it falls through to closing that window.
    public static func action(isVaultWindow: Bool, isSplit: Bool, hasMultipleTabs: Bool = false) -> Action {
        guard isVaultWindow else { return .fallThrough }
        if hasMultipleTabs { return .closeTab }
        return isSplit ? .closePane : .fallThrough
    }
}
