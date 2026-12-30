import XCTest
@testable import OnyxCore

final class CloseShortcutTests: XCTestCase {
    func testSplitVaultWindowClosesTheFocusedPane() {
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: true, isSplit: true), .closePane)
    }

    func testSinglePaneVaultWindowFallsThroughToCloseWindow() {
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: true, isSplit: false), .fallThrough)
    }

    func testOtherWindowsAlwaysCloseThemselves() {
        // Settings, update windows, sheets: even if the vault behind them is split.
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: false, isSplit: true), .fallThrough)
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: false, isSplit: false), .fallThrough)
    }

    func testMultipleTabsClosesActiveTabFirst() {
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: true, isSplit: false, hasMultipleTabs: true), .closeTab)
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: true, isSplit: true, hasMultipleTabs: true), .closeTab)
        XCTAssertEqual(CloseShortcut.action(isVaultWindow: false, isSplit: true, hasMultipleTabs: true), .fallThrough)
    }

    func testClosePaneIsBoundToCommandWByDefault() {
        XCTAssertEqual(CommandCatalog.all.first(where: { $0.id == "closepane" })?.defaultChords, [.command("w")])
    }
}
