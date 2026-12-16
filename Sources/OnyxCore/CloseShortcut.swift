import Foundation

/// What ⌘W (the Close Pane binding) does when it reaches the key monitor.
public enum CloseShortcut {
    public enum Action: Equatable {
        /// Close the focused pane (reusing the Close Pane command) and swallow the event.
        case closePane
        /// Leave the event alone so File ▸ Close closes the window (or an auxiliary window such as Settings).
        case fallThrough
    }

    /// In the vault window, ⌘W closes the focused pane whenever the editor is split, whether or not a
    /// palette, the quick switcher, or the in-pane graph is up. With one pane, and in any other window
    /// (Settings, update windows, sheets), it falls through to closing that window.
    public static func action(isVaultWindow: Bool, isSplit: Bool) -> Action {
        isVaultWindow && isSplit ? .closePane : .fallThrough
    }
}
