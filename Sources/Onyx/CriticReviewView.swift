import AppKit
import SwiftUI
import OnyxCore

/// Overlay listing every CriticMarkup span in the open note, with Accept / Reject on each row.
/// Opened by Review CriticMarkup (⌘⇧C). Esc or the dimmer closes it.
struct CriticReviewView: View {
    var ws: Workspace
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var spans: [CriticSpan] { CriticMarkup.find(ws.text) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.hairline)
            list
            Divider().overlay(Color.hairline)
            footer
        }
        .frame(width: 560)
        .panelChrome(floating: true)
        .focusable()
        // Keep keyboard navigation without drawing the system focus ring, which
        // otherwise remains visible while the overlay animates out.
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            selected = min(selected, max(0, spans.count - 1))
            revealSelected()
        }
        .onChange(of: ws.text) {
            let n = spans.count
            if n == 0 { selected = 0; return }
            selected = min(selected, n - 1)
        }
        .onChange(of: ws.renderToken) {
            let n = spans.count
            if n == 0 { selected = 0; return }
            selected = min(selected, n - 1)
        }
        .onKeyPress(.escape) { ws.show(.none); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) { acceptSelected(); return .handled }
        .onKeyPress(KeyEquivalent("a")) { acceptSelected(); return .handled }
        .onKeyPress(KeyEquivalent("r")) { rejectSelected(); return .handled }
    }

    var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Review CriticMarkup").font(Theme.serif(20)).foregroundStyle(Color.ink)
                Text(statusLine).font(.system(size: 11)).foregroundStyle(Color.faint)
            }
            Spacer(minLength: 8)
            Button { ws.show(.none) } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain).help("Close (Esc)")
        }
        .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 12)
    }

    var statusLine: String {
        let n = spans.count
        if n == 0 { return "Nothing to review in this note." }
        return n == 1 ? "1 proposal" : "\(n) proposals"
    }

    var list: some View {
        Group {
            if spans.isEmpty {
                QuietEmpty(title: "No CriticMarkup in this note.", hint: "Suggest an edit from Format, or ask an agent to propose one as {++…++} / {--…--} / {~~…~>…~~}.")
                    .padding(.vertical, 36)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(spans.enumerated()), id: \.offset) { i, span in
                                row(i, span)
                                    .id(i)
                            }
                        }
                    }
                    .thinScrollers()
                    .frame(maxHeight: 420)
                    .onChange(of: selected) { proxy.scrollTo(selected, anchor: .center) }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .top)
    }

    func row(_ i: Int, _ span: CriticSpan) -> some View {
        let on = i == selected
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.kindLabel(span.kind))
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Self.kindColor(span.kind))
                Text(Self.summary(span))
                    .font(Theme.serif(14))
                    .foregroundStyle(Color.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = Self.clingingComment(span, in: ws.text) {
                    Text(note)
                        .font(.system(size: 11.5).italic())
                        .foregroundStyle(Color.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Button("Accept") { resolve(i, accept: true) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Self.kindColor(.addition))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Self.kindColor(.addition).opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    .help("Accept (↩ or A)")
                Button("Reject") { resolve(i, accept: false) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Self.kindColor(.deletion))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Self.kindColor(.deletion).opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    .help("Reject (R)")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(on ? Color.ink.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            selected = i
            revealSelected()
        }
    }

    var footer: some View {
        HStack(spacing: 12) {
            Text("↑↓ select  ·  ↩ / A accept  ·  R reject  ·  Esc close")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.faint)
            Spacer()
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func move(_ delta: Int) {
        let n = spans.count
        guard n > 0 else { return }
        selected = (selected + delta + n) % n
        revealSelected()
    }

    private func acceptSelected() { resolve(selected, accept: true) }
    private func rejectSelected() { resolve(selected, accept: false) }

    private func resolve(_ i: Int, accept: Bool) {
        let list = spans
        guard list.indices.contains(i) else { return }
        let span = list[i]
        let ns = ws.text as NSString
        let raw = ns.substring(with: span.fullRange)
        let occ = list.prefix(i).filter { ns.substring(with: $0.fullRange) == raw }.count
        ws.resolveCritic(raw: raw, occurrence: occ, accept: accept)
        let next = CriticMarkup.find(ws.text)
        if next.isEmpty {
            selected = 0
        } else {
            selected = min(i, next.count - 1)
            revealSelected()
        }
    }

    private func revealSelected() {
        let list = spans
        guard list.indices.contains(selected) else { return }
        ws.revealCritic(list[selected])
    }

    static func kindLabel(_ kind: CriticKind) -> String {
        switch kind {
        case .addition: return "ADDITION"
        case .deletion: return "DELETION"
        case .substitution: return "SUBSTITUTION"
        case .highlight: return "MARK"
        case .comment: return "COMMENT"
        }
    }

    static func kindColor(_ kind: CriticKind) -> Color {
        switch kind {
        case .addition: return Color(nsColor: NSColor(hex: 0x3f7a5c))
        case .deletion: return Color(nsColor: NSColor(hex: 0xa8423c))
        case .substitution: return Color(nsColor: NSColor(hex: 0x5a7a9e))
        case .highlight: return Color.ink.opacity(0.65)
        case .comment: return Color.muted
        }
    }

    static func summary(_ span: CriticSpan) -> String {
        switch span.kind {
        case .addition, .deletion, .highlight, .comment:
            let s = span.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? "(empty)" : s
        case .substitution:
            let old = (span.original ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let neu = (span.replacement ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(old.isEmpty ? "∅" : old) → \(neu.isEmpty ? "∅" : neu)"
        }
    }

    /// Inner text of a clinging `{>>…<<}`, if any.
    static func clingingComment(_ span: CriticSpan, in text: String) -> String? {
        guard let r = span.commentRange, r.length > 6 else { return nil }
        let ns = text as NSString
        guard NSMaxRange(r) <= ns.length else { return nil }
        let inner = NSRange(location: r.location + 3, length: r.length - 6)
        let s = ns.substring(with: inner).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}
