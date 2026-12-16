import PhotonCore
import SwiftUI

/// Lightroom's Tone Curve: a parametric curve (four region sliders, three split points) and
/// point curves for RGB and each channel.
struct ToneCurveSection: View {
    @Bindable var model: LibraryModel
    @AppStorage("panel.toneCurve.tab") private var tab = 0

    private let tabs = ["Parametric", "Point", "Red", "Green", "Blue"]
    private let channels: [WritableKeyPath<ToneCurveParams, [CurvePoint]>] = [\.rgb, \.red, \.green, \.blue]
    private let tints: [Color] = [.white, Color(red: 1, green: 0.38, blue: 0.36),
                                  Color(red: 0.4, green: 0.85, blue: 0.42), Color(red: 0.42, green: 0.6, blue: 1)]

    private var p: ToneCurveParams { model.edit.toneCurve }

    var body: some View {
        PanelSection(title: "Tone Curve", reset: { model.change { $0.toneCurve = ToneCurveParams() } }) {
            Picker("", selection: $tab) {
                ForEach(tabs.indices, id: \.self) { i in
                    Text(tabs[i]).tag(i)
                }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)

            if tab == 0 {
                parametric
            } else {
                let key = channels[min(tab - 1, 3)]
                CurveEditor(model: model, points: points(key), tint: tints[min(tab - 1, 3)])
                HStack(alignment: .firstTextBaseline) {
                    Text("Click to add a point, drag to shape, drag a point off the box to remove it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Reset") { model.change { $0.toneCurve[keyPath: key] = ToneCurveParams.identity } }
                        .buttonStyle(.link).font(.caption)
                        .disabled(ToneCurve.isIdentity(p[keyPath: key]))
                }
            }
        }
    }

    @ViewBuilder private var parametric: some View {
        ParametricCurvePreview(params: p)
        HStack {
            Text("Region").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
            Button("Reset") {
                model.change {
                    let points = ($0.toneCurve.rgb, $0.toneCurve.red, $0.toneCurve.green, $0.toneCurve.blue)
                    $0.toneCurve = ToneCurveParams()
                    ($0.toneCurve.rgb, $0.toneCurve.red, $0.toneCurve.green, $0.toneCurve.blue) = points
                }
            }
            .buttonStyle(.link).font(.caption)
            .disabled(p.parametricIsFlat && p.shadowSplit == 25 && p.midSplit == 50 && p.highlightSplit == 75)
        }
        SliderRow(model: model, title: "Highlights", key: \.toneCurve.highlights, range: -100...100)
        SliderRow(model: model, title: "Lights", key: \.toneCurve.lights, range: -100...100)
        SliderRow(model: model, title: "Darks", key: \.toneCurve.darks, range: -100...100)
        SliderRow(model: model, title: "Shadows", key: \.toneCurve.shadows, range: -100...100)
        Divider()
        Text("Splits").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        // each split stays between its neighbours, 5 apart, like Lightroom's
        SliderRow(model: model, title: "Shadows / Darks", key: \.toneCurve.shadowSplit,
                  range: 5...max(10, p.midSplit - 5), defaultValue: 25)
        let midLow = min(p.shadowSplit + 5, 85)
        SliderRow(model: model, title: "Darks / Lights", key: \.toneCurve.midSplit,
                  range: midLow...max(p.highlightSplit - 5, midLow + 1), defaultValue: 50)
        SliderRow(model: model, title: "Lights / Highlights", key: \.toneCurve.highlightSplit,
                  range: min(p.midSplit + 5, 90)...95, defaultValue: 75)
    }

    /// One point curve; CurveEditor wraps a drag in beginChange/endChange, so a drag is one undo step.
    private func points(_ key: WritableKeyPath<ToneCurveParams, [CurvePoint]>) -> Binding<[CurvePoint]> {
        Binding(get: { model.edit.toneCurve[keyPath: key] }, set: { v in
            var e = model.edit
            e.toneCurve[keyPath: key] = v
            model.edit = e
        })
    }
}

/// Read-only picture of the parametric curve: the range the four sliders can reach (shaded),
/// the split points, and the curve itself.
private struct ParametricCurvePreview: View {
    let params: ToneCurveParams

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * w, y: (1 - CGFloat(min(max(y, 0), 1))) * h) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.1)))
            var grid = Path()
            for i in 1..<4 {
                let f = CGFloat(i) / 4
                grid.move(to: CGPoint(x: f * w, y: 0)); grid.addLine(to: CGPoint(x: f * w, y: h))
                grid.move(to: CGPoint(x: 0, y: f * h)); grid.addLine(to: CGPoint(x: w, y: f * h))
            }
            ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)

            // the envelope: every slider at −100 and at +100, with the current splits
            var lo = params, hi = params
            lo.shadows = -100; lo.darks = -100; lo.lights = -100; lo.highlights = -100
            hi.shadows = 100; hi.darks = 100; hi.lights = 100; hi.highlights = 100
            let fl = ToneCurve.parametric(lo), fh = ToneCurve.parametric(hi), f = ToneCurve.parametric(params)
            let n = 96
            var band = Path()
            band.move(to: pt(0, 0))
            for i in 0...n { let x = Double(i) / Double(n); band.addLine(to: pt(x, fh(x))) }
            for i in stride(from: n, through: 0, by: -1) { let x = Double(i) / Double(n); band.addLine(to: pt(x, fl(x))) }
            band.closeSubpath()
            ctx.fill(band, with: .color(.white.opacity(0.07)))

            let s = params.splits
            var splits = Path()
            for x in [s.shadow, s.mid, s.highlight] {
                splits.move(to: CGPoint(x: CGFloat(x) * w, y: 0)); splits.addLine(to: CGPoint(x: CGFloat(x) * w, y: h))
            }
            ctx.stroke(splits, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
            for x in [s.shadow, s.mid, s.highlight] {
                var tri = Path()
                let cx = CGFloat(x) * w
                tri.move(to: CGPoint(x: cx, y: h - 6)); tri.addLine(to: CGPoint(x: cx - 4, y: h)); tri.addLine(to: CGPoint(x: cx + 4, y: h))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(.white.opacity(0.55)))
            }

            var diag = Path(); diag.move(to: pt(0, 0)); diag.addLine(to: pt(1, 1))
            ctx.stroke(diag, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
            var curve = Path()
            for i in 0...160 {
                let x = Double(i) / 160
                i == 0 ? curve.move(to: pt(x, f(x))) : curve.addLine(to: pt(x, f(x)))
            }
            ctx.stroke(curve, with: .color(.white), lineWidth: 1.5)
        }
        .aspectRatio(1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityLabel("Parametric curve preview")
    }
}
