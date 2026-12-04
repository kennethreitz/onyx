import AppKit
import SwiftUI

/// Liquid Glass, only for floating layers: the summoned palettes (quick switcher, command
/// palette, move/merge/extract, jump to heading), find & replace and the sync log, the find bar,
/// the focus-mode toast, first-run hints, the conflict banner, the `[[` completion list, and
/// link hover cards. Docked surfaces (sidebar, inspector, footer), the page, and the large
/// version-history overlay never use it.
///
/// Experiment (branch experiment/glass-overlays). Before macOS 26, and when the system asks for
/// reduced transparency, every surface here draws exactly what it drew before: its paper fill,
/// hairline, and shadow.
enum FloatingGlass {
    /// Paper under the glass so text stays crisp over busy pages, in both appearances.
    /// Separate windows (the hover-card popover, the `[[` panel) show the page sharper through
    /// glass than in-window overlays do, so they get a touch more paper.
    static let wash = Color(nsColor: Theme.dyn(0xfdfdfb, 0x1b1b19, 0.72, 0.66))
    static let washSeparateWindow = Color(nsColor: Theme.dyn(0xfdfdfb, 0x1b1b19, 0.84, 0.78))

    @MainActor static var enabled: Bool {
        guard #available(macOS 26.0, *) else { return false }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency { return false }
        // Screenshot/testing escape hatch: ONYX_NO_GLASS=1 shows the pre-glass look on this branch.
        if ProcessInfo.processInfo.environment["ONYX_NO_GLASS"] != nil { return false }
        return true
    }
}

/// The glass for one floating surface, with the fallback it replaces.
struct FloatingGlassBackground: ViewModifier {
    var radius: CGFloat
    var fallback: Color
    /// nil = no hairline (hover cards sit in an NSPopover that draws its own frame).
    var stroke: (color: Color, width: CGFloat)?
    var shadow: (opacity: Double, radius: CGFloat, y: CGFloat)?
    /// Drawn in its own window (NSPopover / NSPanel) rather than inside the main window.
    var separateWindow = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *), FloatingGlass.enabled {
            content
                .background(shape.fill(separateWindow ? FloatingGlass.washSeparateWindow : FloatingGlass.wash))
                .glassEffect(.regular, in: shape)
                .overlay { if let s = stroke { shape.strokeBorder(s.color.opacity(0.7), lineWidth: s.width) } }
                .shadow(color: .black.opacity((shadow?.opacity ?? 0) * 0.8), radius: shadow?.radius ?? 0, x: 0, y: shadow?.y ?? 0)
        } else {
            content
                .background(shape.fill(fallback))
                .overlay { if let s = stroke { shape.strokeBorder(s.color, lineWidth: s.width) } }
                .clipShape(shape)
                .shadow(color: .black.opacity(shadow?.opacity ?? 0), radius: shadow?.radius ?? 0, x: 0, y: shadow?.y ?? 0)
        }
    }
}

extension View {
    /// Floating-layer background: Liquid Glass on macOS 26+, the given paper fill otherwise.
    func floatingGlass(radius: CGFloat, fallback: Color = .paper,
                       stroke: (color: Color, width: CGFloat)? = (.hairline, 0.8),
                       shadow: (opacity: Double, radius: CGFloat, y: CGFloat)? = nil,
                       separateWindow: Bool = false) -> some View {
        modifier(FloatingGlassBackground(radius: radius, fallback: fallback, stroke: stroke, shadow: shadow, separateWindow: separateWindow))
    }
}
