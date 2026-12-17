import SwiftUI

/// The graph as a printed plate.
///
/// One note sits in a quiet pool of slate. Regions are flat tint with an inner
/// hairline, so they read as ruled circles. Type is Latin Modern caps, the same
/// face as a running head. Nothing blooms, and nothing animates on its own.
enum GraphPlate {
    /// A single pool behind the note you're on. Slate, dying into the paper.
    static func pool(_ ctx: inout GraphicsContext, at center: CGPoint, radius: CGFloat, alpha: Double = 0.14) {
        guard radius > 1, alpha > 0.012 else { return }
        let reach = radius * 2.35
        let rect = CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color.cursorBlue.opacity(alpha), location: 0),
                    .init(color: Color.cursorBlue.opacity(alpha * 0.22), location: 0.48),
                    .init(color: Color.cursorBlue.opacity(0), location: 1),
                ]),
                center: center,
                startRadius: radius * 0.15,
                endRadius: reach
            )
        )
    }

    /// A flat wash and an inner hairline. The rim stroke is the caller's.
    static func region(_ ctx: inout GraphicsContext, rect: CGRect, color: Color, fill: Double, rule: Double) {
        guard rect.width > 2 else { return }
        if fill > 0.004 {
            ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity(fill)))
        }
        guard rule > 0.01, rect.width > 36 else { return }
        let inset = rect.width * 0.12
        ctx.stroke(Path(ellipseIn: rect.insetBy(dx: inset, dy: inset)), with: .color(color.opacity(rule)), lineWidth: 0.5)
    }

    /// LM Roman Caps sets lowercase as small caps, the same face as a PDF running head.
    static func smallCaps(_ string: String, size: CGFloat, tracking: CGFloat) -> Text {
        Text(string.lowercased())
            .font(.custom("LMRomanCaps10-Regular", size: size))
            .tracking(tracking)
    }
}

/// Two or three words as a running head: the current one in ink with a hairline, the rest faint.
struct PlateChoice<T: Hashable>: View {
    var options: [(String, T)]
    @Binding var value: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, opt in
                if i > 0 {
                    Text("·")
                        .font(Theme.serif(13))
                        .foregroundStyle(Color.faint.opacity(0.85))
                        .padding(.horizontal, 8)
                        .accessibilityHidden(true)
                }
                Button { value = opt.1 } label: {
                    Text(opt.0.lowercased())
                        .font(.custom("LMRomanCaps10-Regular", size: 11.5))
                        .tracking(1.15)
                        .foregroundStyle(value == opt.1 ? Color.ink : Color.faint)
                        .padding(.vertical, 3)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(value == opt.1 ? Color.ink.opacity(0.65) : Color.clear)
                                .frame(height: 0.6)
                                .offset(y: 1.5)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(opt.0)
                .accessibilityAddTraits(value == opt.1 ? .isSelected : [])
            }
        }
    }
}
