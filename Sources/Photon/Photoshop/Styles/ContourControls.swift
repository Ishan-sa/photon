import AppKit
import PhotonCore
import SwiftUI

// The Layer Style dialog's contour controls, as Photoshop's: a thumbnail of the curve (click to
// edit it in the Contour Editor), a picker of the preset contours, and Anti-aliased.

/// The curve drawn on a dark square.
struct ContourThumb: View {
    let contour: StyleContour

    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size)
            ctx.fill(Path(r), with: .color(Color(white: 0.12)))
            let n = max(Int(size.width), 16)
            var p = Path()
            for i in 0...n {
                let x = Double(i) / Double(n)
                let pt = CGPoint(x: x * size.width, y: (1 - contour.value(x)) * size.height)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            var fill = p
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .color(Color(white: 0.32)))
            ctx.stroke(p, with: .color(.white), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4)))
    }
}

/// "Contour: [curve] ▾  ☐ Anti-aliased"
struct FXContourPicker: View {
    var label = "Contour:"
    @Binding var contour: StyleContour
    var antiAlias: Binding<Bool>?
    @State private var editing = false
    @State private var picking = false

    var body: some View {
        FXRow(label: label) {
            Button { editing = true } label: { ContourThumb(contour: contour).frame(width: 28, height: 28) }
                .buttonStyle(.plain)
                .help("\(contour.name) — click to edit the contour")
                .popover(isPresented: $editing) { ContourEditor(contour: $contour) }
            Button { picking = true } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain)
                .help("Contour presets")
                .popover(isPresented: $picking) {
                    ContourPresetGrid(selection: contour) { contour = $0; picking = false }.padding(10)
                }
            if let antiAlias { Toggle("Anti-aliased", isOn: antiAlias).toggleStyle(.checkbox) }
        }
    }
}

/// Photoshop's contour picker: the presets as thumbnails.
struct ContourPresetGrid: View {
    let selection: StyleContour
    let pick: (StyleContour) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 6), spacing: 6) {
            ForEach(StyleContour.presets, id: \.name) { c in
                ContourThumb(contour: c).frame(width: 36, height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(c.points == selection.points ? PSLook.accent : .clear, lineWidth: 2))
                    .help(c.name)
                    .contentShape(Rectangle())
                    .onTapGesture { pick(c) }
            }
        }
    }
}

/// The Contour Editor: drag points, click the curve to add one, drag a point off the graph (or
/// ⌥-click it) to remove it; Corner makes the selected point a sharp bend.
struct ContourEditor: View {
    @Binding var contour: StyleContour
    @State private var selected: Int?
    @State private var dragStart: [ContourPoint]?
    private let side: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Contour Editor").font(.headline)
                Spacer()
                Menu("Preset") {
                    ForEach(StyleContour.presets, id: \.name) { c in Button(c.name) { contour = c; selected = nil } }
                }
                .fixedSize()
            }
            graph
                .frame(width: side, height: side)
            HStack(spacing: 8) {
                if let i = selected, contour.points.indices.contains(i) {
                    Text("Input:")
                    TextField("", value: Binding(get: { (contour.points[i].x * 100).rounded() },
                                                 set: { move(i, x: $0 / 100, y: contour.points[i].y) }), format: .number)
                        .frame(width: 40)
                    Text("Output:")
                    TextField("", value: Binding(get: { (contour.points[i].y * 100).rounded() },
                                                 set: { move(i, x: contour.points[i].x, y: $0 / 100) }), format: .number)
                        .frame(width: 40)
                    Toggle("Corner", isOn: Binding(get: { contour.points[i].corner },
                                                   set: { var c = contour; c.points[i].corner = $0; c.name = "Custom"; contour = c }))
                        .toggleStyle(.checkbox)
                } else {
                    Text("Click the curve to add a point").foregroundStyle(.secondary)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11))
        }
        .padding(12)
        .environment(\.colorScheme, .dark)
    }

    private var graph: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size)
            ctx.fill(Path(r), with: .color(Color(white: 0.1)))
            for i in 1..<4 {
                let t = size.width * CGFloat(i) / 4
                ctx.stroke(Path { $0.move(to: CGPoint(x: t, y: 0)); $0.addLine(to: CGPoint(x: t, y: size.height)) }, with: .color(Color(white: 0.22)))
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: t)); $0.addLine(to: CGPoint(x: size.width, y: t)) }, with: .color(Color(white: 0.22)))
            }
            var p = Path()
            let n = Int(size.width)
            for i in 0...n {
                let x = Double(i) / Double(n)
                let pt = CGPoint(x: x * size.width, y: (1 - contour.value(x)) * size.height)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            ctx.stroke(p, with: .color(.white), lineWidth: 1.5)
            for (i, pt) in contour.points.enumerated() {
                let c = CGPoint(x: pt.x * size.width, y: (1 - pt.y) * size.height)
                let box = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
                let shape = pt.corner ? Path(box) : Path(ellipseIn: box)
                if i == selected { ctx.fill(shape, with: .color(.white)) } else { ctx.stroke(shape, with: .color(.white), lineWidth: 1) }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4)))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in drag(v) }
            .onEnded { v in end(v) })
    }

    private func unit(_ p: CGPoint) -> (Double, Double) {
        (Double(p.x / side), Double(1 - p.y / side))
    }

    private func hit(_ p: CGPoint) -> Int? {
        contour.points.indices.min { a, b in
            dist(contour.points[a], p) < dist(contour.points[b], p)
        }.flatMap { dist(contour.points[$0], p) < 8 ? $0 : nil }
    }

    private func dist(_ q: ContourPoint, _ p: CGPoint) -> CGFloat {
        hypot(CGFloat(q.x) * side - p.x, CGFloat(1 - q.y) * side - p.y)
    }

    private func drag(_ v: DragGesture.Value) {
        if dragStart == nil {
            dragStart = contour.points
            if NSEvent.modifierFlags.contains(.option), let i = hit(v.startLocation) {
                remove(i); return
            }
            if let i = hit(v.startLocation) {
                selected = i
            } else {
                let (x, y) = unit(v.startLocation)
                var pts = contour.points
                pts.append(ContourPoint(min(max(x, 0), 1), min(max(y, 0), 1)))
                contour = StyleContour("Custom", pts)
                selected = contour.points.firstIndex { abs($0.x - min(max(x, 0), 1)) < 1e-9 }
            }
        }
        guard let i = selected, contour.points.indices.contains(i) else { return }
        let (x, y) = unit(v.location)
        move(i, x: x, y: y)
    }

    private func end(_ v: DragGesture.Value) {
        defer { dragStart = nil }
        guard let i = selected, contour.points.indices.contains(i) else { return }
        // dragged off the graph: gone (the end points stay)
        let out = v.location.x < -20 || v.location.y < -20 || v.location.x > side + 20 || v.location.y > side + 20
        if out { remove(i) }
    }

    private func remove(_ i: Int) {
        guard contour.points.indices.contains(i), contour.points.count > 2, i != 0, i != contour.points.count - 1 else { return }
        var pts = contour.points
        pts.remove(at: i)
        contour = StyleContour("Custom", pts)
        selected = nil
    }

    private func move(_ i: Int, x: Double, y: Double) {
        var pts = contour.points
        let last = pts.count - 1
        // the end points keep their x; others stay between their neighbours
        let lo = i == 0 ? 0 : pts[i - 1].x + 0.004, hi = i == last ? 1 : pts[i + 1].x - 0.004
        pts[i].x = i == 0 ? 0 : (i == last ? 1 : min(max(x, lo), hi))
        pts[i].y = min(max(y, 0), 1)
        var c = contour
        c.points = pts
        c.name = "Custom"
        contour = c
    }
}
