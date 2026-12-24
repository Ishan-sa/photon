import PhotonCore
import SwiftUI

/// Lightroom's Lens Blur panel: a background (or foreground) blurred by the photo's depth, as a lens
/// would. Apply, Blur Amount, Bokeh and its Boost, the Focal Range over the photo's depths, Visualize
/// Depth, and Refine's Focus and Blur brushes.
struct LensBlurSection: View {
    let model: LibraryModel
    var body: some View { LensBlurContent(model: model, p: model.edit.lensBlur, ready: model.source != nil).equatable() }
}

/// The panel, drawn again only when its own settings change: it's open while other panels' sliders move.
/// What's in it gets the settings from here and reads the photo's only in its actions.
private struct LensBlurContent: View, @MainActor Equatable {
    let model: LibraryModel, p: LensBlurParams, ready: Bool
    static func == (a: Self, b: Self) -> Bool { a.model === b.model && a.p == b.p && a.ready == b.ready }

    var body: some View {
        PanelSection(title: "Lens Blur", reset: { model.resetLensBlur() }) {
            Toggle("Apply", isOn: Binding(get: { p.active }, set: { v in model.change { $0.lensBlur.active = v } }))
                .controlSize(.small)
                .disabled(!ready)
                .help("Blur what's in front of and behind the subject, by the photo's depth")
            if p.active { DepthStatus(model: model) }
            Group {
                SliderRow(model: model, title: "Blur Amount", key: \.lensBlur.amount, range: 0...100, defaultValue: 50)
                BokehPicker(model: model, now: p.shape)
                SliderRow(model: model, title: "Boost", key: \.lensBlur.boost, range: 0...100, defaultValue: 50)
                    .help("How much bright points stand out as discs of light")
                Divider()
                FocalRangeControl(model: model)
                Toggle("Visualize Depth", isOn: Binding(get: { model.showDepth }, set: { model.showDepth = $0 }))
                    .controlSize(.small)
                    .help("Show the photo's depth: near things yellow and red, far ones blue. What's in focus turns white while the Focal Range is dragged.")
                Divider()
                RefineControls(model: model, painted: !p.strokes.isEmpty)
            }
            .disabled(!p.active)
        }
    }
}

extension LibraryModel {
    /// The current photo's depth; asks for it when it isn't known (it comes later, and the views update).
    var depthState: PhotoDepths.State? {
        _ = depthRevision
        guard let src = source else { return nil }
        return PhotoDepths.state(url: src.url, isRAW: src.isRAW, lensProfile: edit.lens.profile)
    }

    /// Only with Apply on: an open panel alone doesn't have the depth of every photo worked out.
    var photoDepth: PhotoDepth? { if edit.lensBlur.active, case .ready(let d)? = depthState { d } else { nil } }

    func resetLensBlur() {
        showDepth = false
        if case .paint? = pendingPick { pendingPick = nil }
        change(label: "Reset Lens Blur") { $0.lensBlur = LensBlurParams() }
    }

    static let focusPrompt = "Click what should be in focus, or drag a box around it"

    /// Point/Area Focus.
    func pickFocus() {
        let photo = currentID
        pendingPick = .rect(prompt: Self.focusPrompt, small: true) { [weak self] r in
            guard let self, self.currentID == photo else { return }
            self.setFocus(r)
        }
    }

    /// Focus on an area of the photo in mask coordinates (a point when it has no size).
    func setFocus(_ r: CGRect) {
        guard let src = source, let d = photoDepth else { return }
        let a = Pipeline.onDepthMap(CGPoint(x: r.minX, y: r.minY), src.size, edit), b = Pipeline.onDepthMap(CGPoint(x: r.maxX, y: r.maxY), src.size, edit)
        let f = d.focus(x: Double(min(a.x, b.x)), y: Double(min(a.y, b.y)), w: Double(abs(b.x - a.x)), h: Double(abs(b.y - a.y)))
        change(label: r.width > 0.01 && r.height > 0.01 ? "Area Focus" : "Point Focus") { $0.lensBlur.range = f }
    }

    static func refinePrompt(_ k: LensBlurStroke.Kind) -> String { "\(k.label) brush: paint what should be \(k == .focus ? "sharp" : "blurred")" }
    var refining: LensBlurStroke.Kind? {
        guard case .paint(let p, _)? = pendingPick else { return nil }
        return LensBlurStroke.Kind.allCases.first { Self.refinePrompt($0) == p }
    }

    /// Refine's brush, until Esc or its button puts it away. The brush's size, feather and flow are the masks' brush's.
    func refine(_ k: LensBlurStroke.Kind?) {
        guard let k else { if refining != nil { pendingPick = nil }; return }
        pendingPick = .paint(prompt: Self.refinePrompt(k)) { [weak self] p, starts in self?.paintRefine(k, at: p, starts: starts) }
    }

    /// One more point (mask coordinates) of a Refine stroke.
    func paintRefine(_ k: LensBlurStroke.Kind, at m: CGPoint, starts: Bool) {
        guard let src = source else { return }
        let w = edit.workingSize(src.size)
        let p = Pipeline.beforeTransform(m, src.size, edit)
        if starts {
            beginChange()
            let s = BrushStroke(points: [CurvePoint(p.x, p.y)], size: brushSize / w.width, hardness: brushHardness / 100, flow: brushFlow / 100)
            edit.lensBlur.strokes.append(LensBlurStroke(kind: k, amount: refineAmount, stroke: s))
        } else if let last = edit.lensBlur.strokes.last?.stroke.points.last {
            guard hypot((p.x - last.x) * w.width, (p.y - last.y) * w.height) >= max(1.5, brushSize * 0.05) else { return }
            edit.lensBlur.strokes[edit.lensBlur.strokes.count - 1].stroke.points.append(CurvePoint(p.x, p.y))
        }
    }
}

/// Where the photo's depth comes from, or why there's none.
private struct DepthStatus: View {
    @Bindable var model: LibraryModel

    var body: some View {
        switch model.depthState {
        case .ready(let d)?:
            Label(d.fromFile ? "Depth from the photo's own depth map" : "Depth estimated by \(d.source)", systemImage: "square.3.layers.3d.down.right")
                .font(.caption2).foregroundStyle(.secondary)
        case .working?:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Working out the photo's depth…").font(.caption2).foregroundStyle(.secondary) }
        case .missing(let why)?:
            Label(why, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        case nil: EmptyView()
        }
    }
}

/// The five bokeh shapes.
private struct BokehPicker: View {
    let model: LibraryModel, now: BokehShape

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text("Bokeh").font(.callout); Spacer(); Text(now.label).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                ForEach(BokehShape.allCases, id: \.self) { s in
                    Button { model.change { $0.lensBlur.shape = s } } label: {
                        BokehIcon(shape: s).frame(width: 20, height: 20)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(s == now ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(s == now ? Color.accentColor : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(s.label): \(s.help)")
                    .accessibilityLabel(s.label)
                    .accessibilityAddTraits(s == now ? .isSelected : [])
                }
            }
        }
    }
}

private struct BokehIcon: View {
    let shape: BokehShape
    var body: some View {
        Canvas { c, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2), light = GraphicsContext.Shading.color(.white.opacity(0.85))
            switch shape {
            case .circle: c.fill(Path(ellipseIn: r), with: light)
            case .bubble:
                c.fill(Path(ellipseIn: r), with: .color(.white.opacity(0.35)))
                c.stroke(Path(ellipseIn: r.insetBy(dx: 1, dy: 1)), with: light, lineWidth: 2)
            case .blade:
                var p = Path()
                for i in 0..<5 {
                    let a = Double(i) * 2 * .pi / 5 - .pi / 2, q = CGPoint(x: r.midX + cos(a) * r.width / 2, y: r.midY + sin(a) * r.height / 2)
                    i == 0 ? p.move(to: q) : p.addLine(to: q)
                }
                p.closeSubpath()
                c.fill(p, with: light)
            case .ring: c.stroke(Path(ellipseIn: r.insetBy(dx: 2, dy: 2)), with: light, lineWidth: 4)
            case .catEye:
                c.rotate(by: .degrees(0))
                var one = c
                one.clip(to: Path(ellipseIn: r.offsetBy(dx: 4, dy: 4)))
                one.fill(Path(ellipseIn: r.offsetBy(dx: -4, dy: -4)), with: light)
            }
        }
    }
}

/// Focal Range: the photo's depths from near (left) to far, and the slice that's in focus. Drag the slice
/// to move it, its sides to widen it, the slopes' ends to make the blur set in sooner or later.
private struct FocalRangeControl: View {
    let model: LibraryModel
    var body: some View {
        let d = model.photoDepth
        FocalRangeGraph(model: model, chosen: model.edit.lensBlur.range, subject: d?.subjectFocus, bars: d?.bars).equatable()
    }
}

private struct FocalRangeGraph: View, @MainActor Equatable {
    let model: LibraryModel
    /// The range set, the one that holds the subject, and the photo's depths (nil: not known).
    let chosen: FocalRange?, subject: FocalRange?, bars: [Double]?
    static func == (a: Self, b: Self) -> Bool { a.model === b.model && a.chosen == b.chosen && a.subject == b.subject && a.bars == b.bars }

    enum Part { case nearEdge, near, whole, far, farEdge }
    @State private var drag: (part: Part, start: FocalRange)?

    private var range: FocalRange { chosen ?? subject ?? FocalRange(sharp: 0, 100) }

    var body: some View {
        let r = range, auto = chosen == nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Focal Range").font(.callout)
                Spacer()
                Button { model.change(label: "Subject Focus") { $0.lensBlur.range = nil } } label: { Image(systemName: "person.crop.rectangle") }
                    .tint(auto ? .accentColor : nil).buttonStyle(.bordered).controlSize(.small)
                    .help("Subject Focus: keep the photo's subject in focus")
                    .accessibilityLabel("Subject Focus")
                Toggle(isOn: Binding(get: { model.pendingPick?.prompt == LibraryModel.focusPrompt }, set: { $0 ? model.pickFocus() : (model.pendingPick = nil) })) {
                    Image(systemName: "scope")
                }
                .toggleStyle(.button).controlSize(.small)
                .help("Point/Area Focus: click what should be in focus, or drag a box around it")
                .accessibilityLabel("Point/Area Focus")
            }
            GeometryReader { geo in
                Canvas { c, size in Self.draw(c, size, bars ?? [], r) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { move($0, geo.size.width) }
                        .onEnded { _ in drag = nil; model.adjustingFocalRange = false; model.endChange() })
            }
            .frame(height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.15)))
            .help("The photo's depths, near on the left. Drag the bright slice to move what's in focus, its sides to widen it, the slopes to change how fast the blur grows.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Focal Range")
            .accessibilityValue("In focus from \(Int(r.near)) to \(Int(r.far)) of 100\(auto ? ", Subject Focus" : "")")
            HStack {
                Text("Near"); Spacer()
                Text(auto ? "Subject Focus" : "\(Int(r.near.rounded())) – \(Int(r.far.rounded()))").monospacedDigit()
                Spacer(); Text("Far")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .disabled(bars == nil)
        .opacity(bars == nil ? 0.5 : 1)
    }

    private static func draw(_ c: GraphicsContext, _ size: CGSize, _ bars: [Double], _ r: FocalRange) {
        func x(_ v: Double) -> CGFloat { CGFloat(v / 100) * size.width }
        c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.35)))
        let colours: [Color] = [Color(red: 1, green: 0.86, blue: 0.28), Color(red: 0.93, green: 0.38, blue: 0.35), Color(red: 0.55, green: 0.25, blue: 0.70), Color(red: 0.12, green: 0.25, blue: 0.68)]
        let shade = GraphicsContext.Shading.linearGradient(Gradient(colors: colours), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        var h = Path()
        let w = size.width / CGFloat(max(bars.count, 1))
        for (i, b) in bars.enumerated() {
            let t = CGFloat(pow(b, 0.6)) * (size.height - 6)
            h.addRect(CGRect(x: CGFloat(i) * w, y: size.height - t, width: w + 0.5, height: t))
        }
        var dim = c
        dim.opacity = 0.45
        dim.fill(h, with: shade)
        // the slopes, and the slice in focus
        var slope = Path()
        slope.move(to: CGPoint(x: x(r.nearEdge), y: size.height)); slope.addLine(to: CGPoint(x: x(r.near), y: 0))
        slope.addLine(to: CGPoint(x: x(r.far), y: 0)); slope.addLine(to: CGPoint(x: x(r.farEdge), y: size.height)); slope.closeSubpath()
        c.fill(slope, with: .color(.white.opacity(0.12)))
        c.stroke(slope, with: .color(.white.opacity(0.35)), lineWidth: 0.7)
        let slice = CGRect(x: x(r.near), y: 0, width: max(2, x(r.far) - x(r.near)), height: size.height)
        var bright = c
        bright.clip(to: Path(slice))
        bright.fill(h, with: shade)
        c.fill(Path(slice), with: .color(.white.opacity(0.18)))
        for e in [slice.minX, slice.maxX] {
            c.fill(Path(roundedRect: CGRect(x: e - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5), with: .color(.white))
        }
        for e in [r.nearEdge, r.farEdge] {
            let p = min(max(x(e), 4), size.width - 4)
            c.fill(Path(ellipseIn: CGRect(x: p - 3.5, y: size.height - 8, width: 7, height: 7)), with: .color(.white.opacity(0.9)))
        }
    }

    /// What a press at `x` (0…100) and `low` (near the bottom) takes hold of.
    static func part(at x: Double, low: Bool, _ r: FocalRange, reach: Double) -> Part {
        func shown(_ v: Double) -> Double { min(max(v, 1.5), 98.5) }
        if low, abs(x - shown(r.nearEdge)) < reach { return .nearEdge }
        if low, abs(x - shown(r.farEdge)) < reach { return .farEdge }
        let (a, b) = (abs(x - r.near), abs(x - r.far))
        if min(a, b) < reach * 0.7, r.far - r.near > reach || x < r.near || x > r.far { return a <= b && (a < b || x < r.near) ? .near : .far }
        return .whole
    }

    static func moved(_ part: Part, _ s: FocalRange, by d: Double) -> FocalRange {
        switch part {
        case .whole: return s.moved(by: d)
        case .near: let n = min(max(s.near + d, 0), s.far); return FocalRange(nearEdge: s.nearEdge + n - s.near, near: n, far: s.far, farEdge: s.farEdge)
        case .far: let f = max(min(s.far + d, 100), s.near); return FocalRange(nearEdge: s.nearEdge, near: s.near, far: f, farEdge: s.farEdge + f - s.far)
        case .nearEdge: return FocalRange(nearEdge: min(min(max(s.nearEdge, 0), s.near) + d, s.near), near: s.near, far: s.far, farEdge: s.farEdge)
        case .farEdge: return FocalRange(nearEdge: s.nearEdge, near: s.near, far: s.far, farEdge: max(max(min(s.farEdge, 100), s.far) + d, s.far))
        }
    }

    private func move(_ g: DragGesture.Value, _ width: CGFloat) {
        let k = 100 / Double(max(width, 1))
        if drag == nil {
            model.beginChange()
            model.adjustingFocalRange = true
            drag = (Self.part(at: Double(g.startLocation.x) * k, low: g.startLocation.y > 28, range, reach: 7 * k), range)
        }
        guard let d = drag else { return }
        let r = Self.moved(d.part, d.start, by: Double(g.translation.width) * k)
        if g.translation != .zero, r != model.edit.lensBlur.range { model.edit.lensBlur.range = r }
    }
}

/// Refine: the Focus and Blur brushes, for where the depth has an edge wrong.
private struct RefineControls: View {
    @Bindable var model: LibraryModel
    let painted: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("Refine").font(.callout)
            Spacer()
            ForEach(LensBlurStroke.Kind.allCases, id: \.self) { k in
                Toggle(k.label, isOn: Binding(get: { model.refining == k }, set: { model.refine($0 ? k : nil) }))
                    .toggleStyle(.button).controlSize(.small)
                    .help(k == .focus ? "Paint over what should be sharp" : "Paint over what should be blurred")
            }
            Button("Reset") { model.change(label: "Reset Lens Blur Brushes") { $0.lensBlur.strokes = [] } }
                .controlSize(.small)
                .disabled(!painted)
        }
        if model.refining != nil {
            RefineRow(title: "Amount", value: $model.refineAmount, range: 1...100)
            RefineRow(title: "Size", value: $model.brushSize, range: 2...1500)
            RefineRow(title: "Feather", value: Binding(get: { 100 - model.brushHardness }, set: { model.brushHardness = 100 - $0 }), range: 0...100)
            RefineRow(title: "Flow", value: $model.brushFlow, range: 1...100)
        }
    }
}

private struct RefineRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Slider(value: $value, in: range).controlSize(.mini)
            Text("\(Int(value.rounded()))").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
