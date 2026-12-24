import AppKit
import PhotonCore
import SwiftUI

// Owner: shapes agent. Properties ▸ Live Shape Properties for shape layers: W/H/X/Y and angle,
// fill and stroke, and the live geometry (rectangle corner radii linked or each corner, polygon
// sides / star ratio / corner radius, line weight and arrowheads). Edits regenerate the path
// from the live shape; each drag or typed value is one History step.

struct LiveShapeProperties: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    @State private var radiiLinked = true

    private var shape: ShapeContent? { if case .shape(let s) = layer.content { return s }; return nil }
    private var id: UUID { layer.id }
    private let label = "Live Shape Properties"

    var body: some View {
        if let s = shape {
            VStack(alignment: .leading, spacing: 10) {
                Text(s.live == nil ? "SHAPE PROPERTIES" : "LIVE SHAPE PROPERTIES").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                placement(s)
                Divider()
                appearance(s)
                if let live = s.live {
                    Divider()
                    liveSection(live, s)
                } else {
                    Text("A regular path (\(s.path.subpaths.count) component\(s.path.subpaths.count == 1 ? "" : "s")): edit it with the Pen tools and Direct Selection\(psKeyHint("tool:directSelection")).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var movable: Bool { layer.locks.canMove }

    private func field(_ title: String, _ value: Double, range: ClosedRange<Double> = -100_000...100_000, suffix: String = "px",
                       decimals: Int = 0, width: CGFloat = 50, enabled: Bool = true, _ set: @escaping (inout ShapeContent, Double) -> Void) -> some View {
        ScrubbyField(label: title, value: decimals == 0 ? value.rounded() : value, range: range, suffix: suffix, decimals: decimals,
                     fieldWidth: width, pointsPerUnit: 1, showsSlider: false, enabled: enabled && movable,
                     begin: { doc.beginGesture(label: label) },
                     set: { v in doc.liveShape(id) { set(&$0, v) } },
                     end: { doc.endGesture() })
    }

    // MARK: W / H / X / Y / angle

    @ViewBuilder private func placement(_ s: ShapeContent) -> some View {
        let size = ShapeGeometry.contentSize(s)
        let sx = max(abs(s.transform.scaleX), 1e-6), sy = max(abs(s.transform.scaleY), 1e-6)
        let b = ShapeGeometry.canvasPath(s).bounds
        HStack(spacing: 8) {
            field("W:", size.width * sx, range: 1...100_000) { x, v in ShapeGeometry.resize(&x, width: v / sx) }
            field("H:", size.height * sy, range: 1...100_000) { x, v in ShapeGeometry.resize(&x, height: v / sy) }
        }
        HStack(spacing: 8) {
            field("X:", b.minX) { x, v in x.transform.x += v - Double(ShapeGeometry.canvasPath(x).bounds.minX) }
            field("Y:", b.minY) { x, v in x.transform.y += v - Double(ShapeGeometry.canvasPath(x).bounds.minY) }
        }
        HStack(spacing: 8) {
            field("Angle:", s.transform.rotation, range: -180...180, suffix: "°", decimals: 1, width: 44) { x, v in x.transform.rotation = v }
            Spacer()
        }
    }

    // MARK: Fill and stroke

    @ViewBuilder private func appearance(_ s: ShapeContent) -> some View {
        let st = s.stroke ?? ShapeOptions.shared.stroke ?? ShapeStroke()
        HStack(spacing: 8) {
            Text("Fill").font(.callout)
            ShapePaintSwatch(paint: Binding(get: { ShapePaint(s.fill) }, set: { p in
                doc.coalescedChange("Change Fill") { d in ShapeGeometry.update(id, in: &d) { $0.fill = p.fill } }
            }), title: "Fill", size: 22)
            Spacer()
            Text("Stroke").font(.callout)
            ShapePaintSwatch(paint: Binding(get: { s.stroke.map { .solid($0.color) } ?? .none }, set: { p in
                doc.coalescedChange("Change Stroke") { d in
                    ShapeGeometry.update(id, in: &d) { x in
                        guard let c = p.color else { x.stroke = nil; return }
                        var k = x.stroke ?? st
                        k.color = c
                        x.stroke = k
                    }
                }
            }), title: "Stroke", gradients: false, size: 22)
        }
        if s.stroke != nil {
            HStack(spacing: 8) {
                field("Width:", st.width, range: 0...1000, decimals: 1, width: 40) { x, v in x.stroke?.width = v }
                Spacer()
                ShapeStrokeTypeMenu(align: strokeBinding(\.alignment, st), cap: strokeBinding(\.capOrDefault, st),
                                    join: strokeBinding(\.joinOrDefault, st), dash: strokeBinding(\.dash, st))
            }
        }
    }

    private func strokeBinding<T>(_ kp: WritableKeyPath<ShapeStroke, T>, _ st: ShapeStroke) -> Binding<T> {
        Binding(get: { st[keyPath: kp] }, set: { v in
            doc.updateShape(id, label: "Change Stroke") { x in x.stroke?[keyPath: kp] = v }
        })
    }

    // MARK: Live geometry

    @ViewBuilder private func liveSection(_ live: LiveShape, _ s: ShapeContent) -> some View {
        switch live {
        case .rectangle(let w, let h, let radii):
            let r = radii.count == 4 ? radii : [0, 0, 0, 0]
            let maxR = min(w, h) / 2
            HStack {
                Text("Corner Radius").font(.callout)
                Spacer()
                Button { radiiLinked.toggle() } label: {
                    Image(systemName: radiiLinked ? "link" : "link.badge.plus").foregroundStyle(radiiLinked ? Color.primary : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(radiiLinked ? "Corners change together. Click to set each one." : "Each corner on its own. Click to link them.")
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    corner("↖", r, 0, w, h, maxR)
                    corner("↗", r, 1, w, h, maxR)
                }
                GridRow {
                    corner("↙", r, 3, w, h, maxR)
                    corner("↘", r, 2, w, h, maxR)
                }
            }
        case .ellipse:
            Text("Ellipse: drag W and H above.").font(.caption).foregroundStyle(.secondary)
        case .triangle(let w, let h, let corner):                                       // track 3: Photoshop 2021's Triangle
            field("Corner Radius:", corner, range: 0...max(min(w, h) / 2, 0), width: 44) { x, v in
                ShapeGeometry.setLive(.triangle(width: w, height: h, cornerRadius: v), on: &x)
            }
        case .polygon(let radius, let sides, let star, let corner):
            HStack(spacing: 8) {
                field("Sides:", Double(sides), range: 3...100, suffix: "", width: 34) { x, v in
                    ShapeGeometry.setLive(.polygon(radius: radius, sides: Int(v.rounded()), starRatio: star, cornerRadius: corner), on: &x)
                }
                field("Radius:", radius, range: 1...50_000, width: 44) { x, v in
                    ShapeGeometry.setLive(.polygon(radius: v, sides: sides, starRatio: star, cornerRadius: corner), on: &x)
                }
            }
            HStack(spacing: 8) {
                field("Star Ratio:", star * 100, range: 1...100, suffix: "%", width: 34) { x, v in
                    ShapeGeometry.setLive(.polygon(radius: radius, sides: sides, starRatio: v / 100, cornerRadius: corner), on: &x)
                }
                field("Corner:", corner, range: 0...radius, width: 40) { x, v in
                    ShapeGeometry.setLive(.polygon(radius: radius, sides: sides, starRatio: star, cornerRadius: v), on: &x)
                }
            }
        case .line(let length, let weight):
            HStack(spacing: 8) {
                field("Length:", length * abs(s.transform.scaleX), range: 1...100_000, width: 48) { x, v in
                    ShapeGeometry.setLive(.line(length: v / max(abs(x.transform.scaleX), 1e-6), weight: weight), on: &x)
                }
                field("Weight:", weight, range: 0.5...1000, decimals: 1, width: 38) { x, v in
                    ShapeGeometry.setLive(.line(length: length, weight: v), on: &x)
                }
            }
            let arrows = s.arrows ?? LineArrows(start: false, end: false)
            HStack(spacing: 12) {
                Text("Arrowheads").font(.callout)
                Toggle("Start", isOn: arrowBinding(arrows, \.start, live)).toggleStyle(.checkbox).controlSize(.small)
                Toggle("End", isOn: arrowBinding(arrows, \.end, live)).toggleStyle(.checkbox).controlSize(.small)
            }
        }
    }

    private func corner(_ glyph: String, _ r: [Double], _ i: Int, _ w: Double, _ h: Double, _ maxR: Double) -> some View {
        field(glyph, r[i], range: 0...max(maxR, 0), width: 40) { x, v in
            var n = r
            if radiiLinked { n = [v, v, v, v] } else { n[i] = v }
            ShapeGeometry.setLive(.rectangle(width: w, height: h, radii: n), on: &x)
        }
        .help(["Top left", "Top right", "Bottom right", "Bottom left"][i] + " corner radius")
    }

    private func arrowBinding(_ a: LineArrows, _ kp: WritableKeyPath<LineArrows, Bool>, _ live: LiveShape) -> Binding<Bool> {
        Binding(get: { a[keyPath: kp] }, set: { v in
            var n = a
            n[keyPath: kp] = v
            doc.updateShape(id, label: label) { ShapeGeometry.setLive(live, arrows: n, on: &$0) }
        })
    }
}

extension ShapeStroke {
    var capOrDefault: StrokeCap {
        get { cap ?? .butt }
        set { cap = newValue == .butt ? nil : newValue }
    }
    var joinOrDefault: StrokeJoin {
        get { join ?? .miter }
        set { join = newValue == .miter ? nil : newValue }
    }
}
