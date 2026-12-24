import PhotonCore
import SwiftUI

/// A Photoshop-mode dock: the workspace's panels for this side (only Photoshop's panel set),
/// on the darker chrome. Same drag, fold and float behaviour as Lightroom mode's docks.
struct PSDockView: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var library: LibraryModel
    @Bindable var session: DocumentSession

    private static let padding: CGFloat = 6
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        let ws = WorkspaceController.shared
        let inner = max(0, (contentWidth > 0 ? min(contentWidth, width) : width) - Self.padding * 2)
        let ids = ws.layout.dock(side).panels.filter { PanelID.photoshop.contains($0) }
        ScrollViewReader { scroll in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(ids, id: \.self) { id in
                    PanelContent(id: id, model: library)
                        .environment(\.panelHost, PanelHost(id: id, floating: false))
                        .id(id)
                }
                if ids.isEmpty, ws.drag != nil {
                    Text("Drop panels here")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(.tertiary))
                }
            }
            .environment(\.panelWidth, inner)
            .environment(\.panelCardFill, PSLook.card)
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
        }
        .scrollIndicators(.automatic)
        .onChange(of: ws.revealed) { _, r in
            guard let r, ws.layout.dock(side).panels.contains(r.id) else { return }
            // once a panel just opened is laid out; no further than it takes to see it
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(r.id) }
            }
        }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(PSLook.dock)
        .clipped()
        .background {
            GeometryReader { g in
                Color.clear.preference(key: DockFrameKey.self, value: [side: g.frame(in: .named(WorkspaceController.space))])
            }
        }
    }
}

/// Photoshop's Histogram panel: the document composite's RGB and luminance, or a Grayscale one's grey.
struct DocHistogramView: View {
    @Bindable var session: DocumentSession
    @State private var histogram: Histogram?

    private struct Key: Equatable { var doc: UUID?; var revision: Int }

    var body: some View {
        let doc = session.active
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.07)))
            guard let h = histogram, h.red.count == Histogram.bins else { return }
            if doc?.document.canvas.isGray == true {                          // one channel
                let peak = h.luminance[2..<(Histogram.bins - 2)].max() ?? 0
                if peak > 0 { ctx.fill(Self.curve(h.luminance, peak: peak, size: size), with: .color(Color(white: 0.6))) }
                return
            }
            let all = [h.red, h.green, h.blue]
            let peak = all.flatMap { $0[2..<(Histogram.bins - 2)] }.max() ?? 0
            guard peak > 0 else { return }
            let colors: [Color] = [Color(red: 0.55, green: 0.1, blue: 0.1), Color(red: 0.1, green: 0.5, blue: 0.12), Color(red: 0.1, green: 0.18, blue: 0.55)]
            ctx.drawLayer { layer in
                layer.blendMode = .plusLighter
                for (bins, color) in zip(all, colors) { layer.fill(Self.curve(bins, peak: peak, size: size), with: .color(color)) }
            }
            ctx.stroke(Self.curve(h.luminance, peak: peak, size: size, closed: false), with: .color(.white.opacity(0.55)), lineWidth: 1)
        }
        .frame(height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay {
            if doc == nil { Text("No document").font(.caption).foregroundStyle(.tertiary) }
        }
        .task(id: Key(doc: doc?.id, revision: doc?.revision ?? -1)) {
            guard let doc else { histogram = nil; return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let c = doc.document.canvas
            let scale = min(1, Histogram.maxEdge / CGFloat(max(c.width, c.height, 1)))
            let img = doc.renderer.render(doc.document, scale: scale)
            let h = await HistogramWorker.compute(img)
            if !Task.isCancelled { histogram = h }
        }
    }

    static func curve(_ bins: [Float], peak: Float, size: CGSize, closed: Bool = true) -> Path {
        let n = bins.count
        return Path { p in
            for i in 0..<n {
                let x = size.width * CGFloat(i) / CGFloat(n - 1)
                let y = size.height - size.height * 0.94 * CGFloat(min(1, bins[i] / peak))
                if i == 0 { closed ? p.move(to: CGPoint(x: 0, y: size.height)) : p.move(to: CGPoint(x: x, y: y)) }
                p.addLine(to: CGPoint(x: x, y: y))
            }
            if closed { p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath() }
        }
    }
}
