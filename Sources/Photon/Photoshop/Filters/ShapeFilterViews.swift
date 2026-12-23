import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Owner: smart filters agent. What Custom, Displace and Shear have in their dialogs beside sliders:
// the 5 × 5 table with Load… and Save…, the displacement map, and the curve.

struct CustomFilterTable: View {
    @Bindable var state: SmartFilterDialogState
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach(0..<5, id: \.self) { r in
                        GridRow {
                            ForEach(0..<5, id: \.self) { c in
                                let i = r * 5 + c
                                WeightField(value: Binding(get: { state.filter.weights[i] },
                                                           set: { v in var w = state.filter.weights; w[i] = v; state.filter.weights = w }))
                                    .accessibilityLabel("Row \(r + 1), column \(c + 1)")
                            }
                        }
                    }
                }
                VStack(spacing: 8) {
                    Button("Load…") { load() }.frame(width: 70)
                    Button("Save…") { save() }.frame(width: 70)
                }
                .controlSize(.small)
            }
            if let message { Text(message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private static var type: UTType { UTType(filenameExtension: "acf") ?? .data }

    private func load() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [Self.type]
        p.message = "Choose a custom filter (.acf)"
        SmartFilterDialog.sheet(p) { u in
            do { try state.filter.load(customFile: Data(contentsOf: u)); message = nil }
            catch { message = "“\(u.lastPathComponent)” can't be loaded: \((error as? SmartFilterParams.BadValue)?.description ?? error.localizedDescription)." }
        }
    }

    private func save() {
        let p = NSSavePanel()
        p.allowedContentTypes = [Self.type]
        p.nameFieldStringValue = "Custom.acf"
        SmartFilterDialog.sheet(p) { u in
            do { try state.filter.customFile.write(to: u, options: .atomic); message = nil } catch { message = "It can't be saved: \(error.localizedDescription)" }
        }
    }
}

/// One box of the table: empty for 0. It keeps its own text, so that a "-" can wait for its digits.
struct WeightField: View {
    @Binding var value: Int
    @State private var text = ""

    /// What stays in the box after typing `t`, and the weight it stands for.
    static func typed(_ t: String) -> (text: String, weight: Int) {
        let digits = String(t.filter { $0.isASCII && $0.isNumber }.prefix(3))
        let s = (t.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? "-" : "") + digits
        return (s, Int(s) ?? 0)
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 46)
            .onAppear { text = value == 0 ? "" : String(value) }
            .onChange(of: text) { _, t in
                let n = Self.typed(t)
                if n.text != t { text = n.text }
                if n.weight != value { value = n.weight }
            }
            .onChange(of: value) { _, v in if Self.typed(text).weight != v { text = v == 0 ? "" : String(v) } }      // Load…, Reset
    }
}

/// Which picture Displace uses. Photoshop asks after OK; so does OK here while there is none.
struct DisplaceMapRow: View {
    let state: SmartFilterDialogState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Map:").frame(width: 120, alignment: .leading)
                Text(state.filter.displaceMap?.name ?? "None").lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(state.filter.displaceMap == nil ? .secondary : .primary)
                    .help(state.filter.displaceMap.map { "\($0.name), \($0.width) × \($0.height) pixels" } ?? "OK asks for the map")
                Spacer(minLength: 4)
                Button("Choose…") { SmartFilterDialog.current?.chooseMap(thenOK: false) }.controlSize(.small)
            }
            if let m = state.mapMessage { Text(m).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .help("Its red moves pixels across and its green down; middle grey leaves them where they are")
    }
}

/// Shear's box: click the line for another point, drag a point, drag it off the box to remove it.
struct ShearBox: View {
    @Bindable var state: SmartFilterDialogState
    static let side: CGFloat = 170
    @State private var held: Int?

    private var curve: ShearCurve { state.filter.shear ?? .straight }
    static func place(_ p: ShearCurve.Point) -> CGPoint { CGPoint(x: (p.shift + 0.5) * side, y: p.at * side) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            Canvas { g, size in
                var grid = Path()
                for i in 1..<4 {
                    let v = size.width * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: v, y: 0)); grid.addLine(to: CGPoint(x: v, y: size.height))
                    grid.move(to: CGPoint(x: 0, y: v)); grid.addLine(to: CGPoint(x: size.width, y: v))
                }
                g.stroke(grid, with: .color(Color(white: 0.32)), lineWidth: 1)
                var line = Path()
                for y in stride(from: 0.0, through: 1.0, by: 1.0 / 85) {
                    let q = Self.place(.init(y, curve.value(y)))
                    if y == 0 { line.move(to: q) } else { line.addLine(to: q) }
                }
                g.stroke(line, with: .color(.white), lineWidth: 1.5)
                for p in curve.points {
                    let q = Self.place(p)
                    g.fill(Path(CGRect(x: q.x - 3.5, y: q.y - 3.5, width: 7, height: 7)), with: .color(.white))
                }
            }
            .frame(width: Self.side, height: Self.side)
            .background(Color(white: 0.14))
            .overlay(Rectangle().stroke(Color(white: 0.4), lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in held = state.dragShear(held, to: g.location, side: Self.side) }
                .onEnded { _ in held = nil })
            .help("Click the line to add a point, drag points to bend it, drag one off the box to remove it")
            Button("Defaults") { state.filter.shear = nil }.controlSize(.small)
        }
    }
}

extension SmartFilterDialogState {
    /// The pointer at `p` in Shear's box, with point `held` under it (nil as it goes down: the point
    /// there, or a new one). The point it holds now; −1 once it was dragged off and is gone.
    func dragShear(_ held: Int?, to p: CGPoint, side: CGFloat) -> Int? {
        var pts = (filter.shear ?? .straight).points
        let at = min(max(p.y / side, 0), 1), shift = min(max(p.x / side - 0.5, -0.5), 0.5)
        if held == -1 { return -1 }
        guard let i = held else {
            if let i = pts.firstIndex(where: { hypot(($0.shift + 0.5) * side - p.x, $0.at * side - p.y) < 9 }) { return i }
            guard pts.count < ShearCurve.limit, let next = pts.firstIndex(where: { $0.at > at }), next > 0,
                  at - pts[next - 1].at > 0.02, pts[next].at - at > 0.02 else { return -1 }
            pts.insert(.init(at, shift), at: next)
            filter.shear = ShearCurve(pts)
            return next
        }
        guard pts.indices.contains(i) else { return -1 }
        if i > 0, i < pts.count - 1 {
            if p.x < -24 || p.y < -24 || p.x > side + 24 || p.y > side + 24 { pts.remove(at: i); filter.shear = ShearCurve(pts); return -1 }
            pts[i] = .init(min(max(at, pts[i - 1].at + 0.02), pts[i + 1].at - 0.02), shift)
        } else { pts[i].shift = shift }                                  // the ends stay at the top and the bottom
        filter.shear = ShearCurve(pts)
        return i
    }
}

extension SmartFilterDialog {
    /// An open or save panel on the open dialog.
    static func sheet(_ p: NSSavePanel, _ done: @escaping @MainActor (URL) -> Void) {
        let answer: (NSApplication.ModalResponse) -> Void = { r in if r == .OK, let u = p.url { MainActor.assumeIsolated { done(u) } } }
        if let w = current?.panel { p.beginSheetModal(for: w, completionHandler: answer) } else { answer(p.runModal()) }
    }

    /// Displace's map: a PSD as in Photoshop, or any picture.
    func chooseMap(thenOK: Bool) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        p.message = "Choose a displacement map"
        Self.sheet(p) { [weak self] u in
            guard let self, self.useMap(u), thenOK else { return }
            self.commit()
        }
    }

    @discardableResult func useMap(_ u: URL) -> Bool {
        do {
            state.filter.displaceMap = try DisplaceMap.load(u, into: doc.package)
            state.mapMessage = nil
            apply()
            return true
        } catch { state.mapMessage = error.localizedDescription; return false }
    }
}
