import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Gradient Editor: presets (built-in and saved), the gradient bar with opacity stops
// above it and colour stops below it, the midpoint diamonds between the selected stop and its
// neighbours, and the selected stop's settings. Click above or below the bar to add a stop, drag
// a stop along to move it or away to remove it.

/// The gradient as a SwiftUI fill over a checkerboard (opacity shown).
struct FXGradientBar: View {
    let gradient: GradientFill

    var body: some View {
        ZStack {
            Checkerboard(cell: 4)
            LinearGradient(stops: (0...48).map { i in
                let t = Double(i) / 48
                let c = gradient.color(at: t)
                return Gradient.Stop(color: Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: gradient.opacity(at: t)), location: t)
            }, startPoint: .leading, endPoint: .trailing)
        }
    }
}

struct GradientEditorView: View {
    @Binding var gradient: GradientFill
    enum Sel: Equatable { case color(Int), opacity(Int) }
    @State private var selection: Sel? = .color(0)
    @State private var name = "Custom"
    @State private var saved: [GradientPreset] = GradientPresetLibrary.shared.saved
    @State private var dragFrom: Double?
    private let barWidth: CGFloat = 420
    private let stopSize: CGFloat = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gradient Editor").font(.headline)
            presets
            HStack {
                Text("Name:")
                TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 220)
                Button("New") { save() }.help("Save this gradient as a preset")
            }
            bar
            stopFields
        }
        .padding(14)
        .frame(width: barWidth + 40)
        .environment(\.colorScheme, .dark)
        .onAppear {
            var g = gradient
            g.detachOpacityStops()
            g.sortStops()
            if g != gradient { gradient = g }
        }
    }

    // MARK: Presets

    private var presets: some View {
        let all = GradientPreset.builtIn(foreground: DocumentSession.shared.foreground, background: DocumentSession.shared.background) + saved
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(42), spacing: 6), count: 9), spacing: 6) {
            ForEach(all) { p in
                FXGradientBar(gradient: p.gradient)
                    .frame(width: 42, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4)))
                    .help(p.name)
                    .contentShape(Rectangle())
                    .onTapGesture { apply(p) }
                    .contextMenu {
                        if saved.contains(p) {
                            Button("Delete Gradient") { GradientsPanelModel.shared.delete(.preset(p.name)); saved = GradientPresetLibrary.shared.saved }
                        } else {
                            Text(p.name)
                        }
                    }
            }
        }
    }

    private func apply(_ p: GradientPreset) {
        var g = gradient
        g.stops = p.gradient.stops
        g.opacities = p.gradient.opacities
        g.midpoints = p.gradient.midpoints
        g.opacityStops = p.gradient.opacityStops
        g.detachOpacityStops()
        g.sortStops()
        gradient = g
        name = p.name
        selection = .color(0)
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        var g = GradientFill()
        g.stops = gradient.stops; g.midpoints = gradient.midpoints; g.opacityStops = gradient.opacityStops; g.opacities = gradient.opacities
        try? GradientPresetLibrary.shared.add(GradientPreset(n.isEmpty ? "Custom" : n, g))
        GradientsPanelModel.shared.reload()
        saved = GradientPresetLibrary.shared.saved
    }

    // MARK: The bar

    private var bar: some View {
        let ops = gradient.effectiveOpacityStops
        let cols = gradient.sortedStops
        return ZStack(alignment: .topLeading) {
            // click strips above and below the bar add stops
            Color.clear.frame(width: barWidth, height: 16).contentShape(Rectangle())
                .onTapGesture { loc in selection = .opacity(gradient.addOpacityStop(at: Double(loc.x / barWidth))) }
            Color.clear.frame(width: barWidth, height: 16).contentShape(Rectangle()).offset(y: 46)
                .onTapGesture { loc in selection = .color(gradient.addColorStop(at: Double(loc.x / barWidth))) }
            FXGradientBar(gradient: gradient)
                .frame(width: barWidth, height: 28)
                .overlay(Rectangle().stroke(Color(white: 0.45)))
                .offset(y: 16)
            ForEach(Array(ops.enumerated()), id: \.offset) { i, s in
                stopMarker(fill: Color(white: s.opacity), up: false, selected: selection == .opacity(i))
                    .offset(x: CGFloat(s.location) * barWidth - stopSize / 2, y: 2)
                    .gesture(stopDrag(.opacity(i)))
            }
            ForEach(Array(cols.enumerated()), id: \.offset) { i, s in
                stopMarker(fill: Color(.sRGB, red: s.color.r, green: s.color.g, blue: s.color.b), up: true, selected: selection == .color(i))
                    .offset(x: CGFloat(s.location) * barWidth - stopSize / 2, y: 46)
                    .gesture(stopDrag(.color(i)))
            }
            midpointMarkers
        }
        .frame(width: barWidth, height: 64, alignment: .topLeading)
    }

    private func stopMarker(fill: Color, up: Bool, selected: Bool) -> some View {
        VStack(spacing: 0) {
            if up { Triangle(up: true).fill(selected ? Color.white : Color(white: 0.5)).frame(width: stopSize, height: 5) }
            Rectangle().fill(fill).frame(width: stopSize, height: stopSize - 2)
                .overlay(Rectangle().stroke(selected ? Color.white : Color(white: 0.6), lineWidth: selected ? 1.5 : 1))
            if !up { Triangle(up: false).fill(selected ? Color.white : Color(white: 0.5)).frame(width: stopSize, height: 5) }
        }
        .contentShape(Rectangle())
    }

    /// The diamonds between the selected stop and its neighbours.
    @ViewBuilder private var midpointMarkers: some View {
        switch selection {
        case .color(let i)?:
            let s = gradient.sortedStops
            ForEach([i - 1, i].filter { $0 >= 0 && $0 + 1 < s.count }, id: \.self) { seg in
                let a = s[seg].location, b = s[seg + 1].location, m = gradient.midpoint(seg)
                diamond.offset(x: CGFloat(a + (b - a) * m) * barWidth - 4, y: 47)
                    .gesture(DragGesture().onChanged { v in
                        let t = Double(v.location.x / barWidth)
                        gradient.setMidpoint(seg, (t - a) / max(b - a, 1e-6))
                    })
                    .help("Midpoint \(Int((m * 100).rounded()))%")
            }
        case .opacity(let i)?:
            let s = gradient.effectiveOpacityStops
            ForEach([i - 1, i].filter { $0 >= 0 && $0 + 1 < s.count }, id: \.self) { seg in
                let a = s[seg].location, b = s[seg + 1].location, m = s[seg].midpoint
                diamond.offset(x: CGFloat(a + (b - a) * m) * barWidth - 4, y: 4)
                    .gesture(DragGesture().onChanged { v in
                        let t = Double(v.location.x / barWidth)
                        var g = gradient
                        g.detachOpacityStops()
                        g.opacityStops.sort { $0.location < $1.location }
                        if g.opacityStops.indices.contains(seg) {
                            g.opacityStops[seg].midpoint = min(max((t - a) / max(b - a, 1e-6), 0.05), 0.95)
                        }
                        gradient = g
                    })
                    .help("Midpoint \(Int((m * 100).rounded()))%")
            }
        case nil:
            EmptyView()
        }
    }

    private var diamond: some View {
        Rectangle().fill(Color(white: 0.85)).frame(width: 6, height: 6).rotationEffect(.degrees(45)).frame(width: 8, height: 8)
            .contentShape(Rectangle())
    }

    private func stopDrag(_ s: Sel) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                selection = s
                if dragFrom == nil { dragFrom = location(s) }
                guard let from = dragFrom else { return }
                setLocation(s, from + Double(v.translation.width / barWidth))
            }
            .onEnded { v in
                dragFrom = nil
                // dragged away from the bar: removed
                if abs(v.translation.height) > 30 { remove(s) } else { gradient.sortStops() }
            }
    }

    private func location(_ s: Sel) -> Double? {
        switch s {
        case .color(let i): gradient.sortedStops.indices.contains(i) ? gradient.sortedStops[i].location : nil
        case .opacity(let i): gradient.effectiveOpacityStops.indices.contains(i) ? gradient.effectiveOpacityStops[i].location : nil
        }
    }

    private func setLocation(_ s: Sel, _ t: Double) {
        let x = min(max(t, 0), 1)
        var g = gradient
        g.detachOpacityStops()
        switch s {
        case .color(let i):
            g.sortStops()
            guard g.stops.indices.contains(i) else { return }
            // keep the order while dragging: a stop can't pass its neighbours
            let lo = i > 0 ? g.stops[i - 1].location : 0, hi = i + 1 < g.stops.count ? g.stops[i + 1].location : 1
            g.stops[i].location = min(max(x, lo), hi)
        case .opacity(let i):
            g.opacityStops.sort { $0.location < $1.location }
            guard g.opacityStops.indices.contains(i) else { return }
            let lo = i > 0 ? g.opacityStops[i - 1].location : 0, hi = i + 1 < g.opacityStops.count ? g.opacityStops[i + 1].location : 1
            g.opacityStops[i].location = min(max(x, lo), hi)
        }
        gradient = g
    }

    private func remove(_ s: Sel) {
        switch s {
        case .color(let i): gradient.sortStops(); gradient.removeColorStop(i)
        case .opacity(let i): gradient.removeOpacityStop(i)
        }
        selection = nil
    }

    // MARK: Stop settings

    @ViewBuilder private var stopFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stops").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if case .opacity(let i)? = selection, gradient.effectiveOpacityStops.indices.contains(i) {
                    Text("Opacity:")
                    TextField("", value: opacityBinding(i), format: .number).frame(width: 44)
                    Text("%").foregroundStyle(.secondary)
                    Text("Location:")
                    TextField("", value: Binding(get: { ((location(.opacity(i)) ?? 0) * 100).rounded() },
                                                 set: { setLocation(.opacity(i), $0 / 100) }), format: .number).frame(width: 44)
                    Text("%").foregroundStyle(.secondary)
                    Button("Delete") { remove(.opacity(i)) }.disabled(gradient.effectiveOpacityStops.count <= 2)
                } else if case .color(let i)? = selection, gradient.sortedStops.indices.contains(i) {
                    Text("Color:")
                    FXColorWell(color: colorBinding(i))
                    Text("Location:")
                    TextField("", value: Binding(get: { ((location(.color(i)) ?? 0) * 100).rounded() },
                                                 set: { setLocation(.color(i), $0 / 100); gradient.sortStops() }), format: .number).frame(width: 44)
                    Text("%").foregroundStyle(.secondary)
                    Button("Delete") { remove(.color(i)) }.disabled(gradient.stops.count <= 2)
                } else {
                    Text("Select a stop, or click above or below the bar to add one.").foregroundStyle(.secondary)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
        }
    }

    private func opacityBinding(_ i: Int) -> Binding<Double> {
        Binding(get: { (gradient.effectiveOpacityStops[safe: i]?.opacity ?? 1) * 100 },
                set: { v in
                    var g = gradient
                    g.detachOpacityStops()
                    g.opacityStops.sort { $0.location < $1.location }
                    if g.opacityStops.indices.contains(i) { g.opacityStops[i].opacity = min(max(v / 100, 0), 1) }
                    gradient = g
                })
    }

    private func colorBinding(_ i: Int) -> Binding<RGB> {
        Binding(get: { gradient.sortedStops[safe: i]?.color ?? .black },
                set: { c in
                    var g = gradient
                    g.sortStops()
                    if g.stops.indices.contains(i) { g.stops[i].color = c }
                    gradient = g
                })
    }
}

private struct Triangle: Shape {
    let up: Bool
    func path(in r: CGRect) -> Path {
        Path { p in
            if up {
                p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            } else {
                p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            }
            p.closeSubpath()
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
