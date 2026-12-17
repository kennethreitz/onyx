import SwiftUI

/// The focus graph and atlas, lit like a page under a lamp.
///
/// Washes are radial and static. Nothing here starts an animation: the canvas stays
/// still unless a transition is already running.
enum GraphLamp {
    /// The page is brightest near the upper middle and falls off toward the edges.
    static func page(_ ctx: inout GraphicsContext, _ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height * 0.44)
        let radius = max(size.width, size.height) * 0.78
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color.black.opacity(0), location: 0.38),
                    .init(color: Color.black.opacity(0.07), location: 1),
                ]),
                center: center,
                startRadius: 0,
                endRadius: radius
            )
        )
    }

    /// A colored bloom that dies into the paper. `strength` is the opacity at the core.
    static func wash(_ ctx: inout GraphicsContext, at center: CGPoint, radius: CGFloat, color: Color, strength: Double) {
        guard radius > 0.4, strength > 0.012 else { return }
        let reach = radius * 2.75
        let rect = CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: color.opacity(strength), location: 0),
                    .init(color: color.opacity(strength * 0.45), location: 0.36),
                    .init(color: color.opacity(0), location: 1),
                ]),
                center: center,
                startRadius: max(0.5, radius * 0.12),
                endRadius: reach
            )
        )
    }

    /// A catch of light on the upper part of a filled disc.
    static func catchlight(_ ctx: inout GraphicsContext, rect: CGRect, alpha: Double) {
        guard alpha > 0.02, rect.width > 3.5 else { return }
        let r = rect.width / 2
        let hi = CGRect(x: rect.midX - r * 0.42, y: rect.minY + r * 0.22, width: r * 0.72, height: r * 0.42)
        ctx.fill(Path(ellipseIn: hi), with: .color(Color.white.opacity(min(0.32, alpha))))
    }

    /// A wider, quieter stroke under a line so it blooms instead of sitting as a hairline.
    static func understroke(_ ctx: inout GraphicsContext, _ path: Path, color: Color, width: CGFloat, alpha: Double) {
        guard alpha > 0.012, width > 0 else { return }
        ctx.stroke(path, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    /// A region disc, stronger in the middle, like a wash of watercolor.
    static func region(_ ctx: inout GraphicsContext, rect: CGRect, color: Color, core: Double, rim: Double) {
        guard rect.width > 1, core > 0.004 || rim > 0.004 else { return }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: color.opacity(core), location: 0),
                    .init(color: color.opacity((core + rim) * 0.55), location: 0.58),
                    .init(color: color.opacity(rim), location: 1),
                ]),
                center: center,
                startRadius: 0,
                endRadius: rect.width / 2
            )
        )
    }
}
