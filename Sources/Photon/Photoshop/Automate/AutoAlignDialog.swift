import AppKit
import PhotonCore
import SwiftUI

/// Edit ▸ Auto-Align Layers…: the projection, then the selected layers are lined up off the main
/// thread and land as one History step. Photoshop's Lens Correction boxes (Vignette Removal,
/// Geometric Distortion) aren't here: the aligner doesn't measure a lens, so they'd do nothing.
@MainActor @Observable final class AutoAlignModel {
    var projection = AutoAlign.Projection.auto
    private(set) var running = false
    let doc: DocumentModel
    @ObservationIgnored private var task: Task<Void, Never>?
    static var current: AutoAlignModel?

    init(_ d: DocumentModel) { doc = d }

    static func canRun(_ d: DocumentModel?) -> Bool {
        guard let d, d.editsWholePicture, !PSDialog.isOpen else { return false }
        return AutoAlign.refusal(d.selectedLayers.map(\.id), in: d.document) == nil
    }

    func run(close: @escaping () -> Void) {
        guard !running else { return }
        running = true
        let doc = doc, before = doc.document, package = doc.package, ids = doc.selectedLayers.map(\.id), way = projection
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var d = before
            let result = Result { try AutoAlign.align(ids, projection: way, in: &d, renderer: DocumentRenderer(package: package), cancelled: { Task.isCancelled }) }
            let after = d
            await MainActor.run {
                self?.running = false
                close()
                switch result {
                case .failure(let e): if !(e is CancellationError) { DocumentSession.shared.alert = e.localizedDescription }
                case .success(let r):
                    guard doc.document == before else { DocumentSession.shared.alert = "The document changed while the layers were being aligned. Nothing was moved."; return }
                    doc.changeCanvas(label: "Auto-Align Layers", to: after, moved: r.moved)
                    if after.canvasRect != before.canvasRect || r.moved != .identity {
                        let o = r.moved.apply(0, 0)
                        let remap = CanvasRemap(map: CGAffineTransform(translationX: o.x, y: o.y), oldSize: before.canvasRect.size, newSize: after.canvasRect.size)
                        doc.selection = doc.selection.map { remap.apply(to: $0) }
                    }
                    if !r.unaligned.isEmpty {
                        let names = r.unaligned.compactMap { after.layer($0)?.name }
                        DocumentSession.shared.alert = "Some layers couldn't be aligned and stay where they were: \(names.map { "“\($0)”" }.joined(separator: ", ")). They have too little in common with the rest; layers should overlap by about 40%."
                    }
                }
            }
        }
    }

    func stop() { task?.cancel() }
}

struct AutoAlignDialog: View {
    @Bindable var model: AutoAlignModel
    let close: () -> Void

    static func present(_ d: DocumentModel) {
        if d.transformState.isActive { d.commitTransform() }
        let m = AutoAlignModel(d)
        if PSDialog.present({ close in AutoAlignDialog(model: m) { AutoAlignModel.current = nil; close() } }) { AutoAlignModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Auto-Align Layers").font(.headline)
            GroupBox("Projection") {
                LayoutChoice(choice: $model.projection, columns: 3).padding(4)
            }
            .disabled(model.running)
            Text(model.projection.note).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
            HStack {
                if model.running { ProgressView().controlSize(.small); Text("Aligning…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if model.running {
                    Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    PSCancelButton(cancel: close, reset: { model.projection = .auto })
                }
                Button("OK") { model.run(close: close) }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
        }
        .frame(width: 480)
    }
}

/// Auto-Align's projections and Photomerge's layouts: a radio button each, with its picture.
struct LayoutChoice: View {
    @Binding var choice: AutoAlign.Projection
    let columns: Int
    private let all: [AutoAlign.Projection] = [.auto, .perspective, .cylindrical, .spherical, .collage, .reposition]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: all.count, by: columns)), id: \.self) { r in
                GridRow { ForEach(all[r..<min(all.count, r + columns)], id: \.self) { item($0) } }
            }
        }
    }

    private func item(_ p: AutoAlign.Projection) -> some View {
        Toggle(isOn: Binding(get: { choice == p }, set: { if $0 { choice = p } })) {
            HStack(spacing: 6) {
                LayoutPicture(projection: p).frame(width: 34, height: 22)
                Text(p.label).frame(width: 74, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(RadioStyle())
        .help(p.note)
        .accessibilityAddTraits(choice == p ? .isSelected : [])
    }
}

private struct RadioStyle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn = true } label: {
            HStack(spacing: 6) {
                Image(systemName: c.isOn ? "largecircle.fill.circle" : "circle").foregroundStyle(c.isOn ? Color.accentColor : .secondary)
                c.label
            }
        }
        .buttonStyle(.plain)
    }
}

/// Two frames as the projection lays them.
private struct LayoutPicture: View {
    let projection: AutoAlign.Projection
    var body: some View {
        Canvas { g, s in
            func shape(_ p: [(CGFloat, CGFloat)]) -> Path { Path { q in q.addLines(p.map { CGPoint(x: $0.0 * s.width, y: $0.1 * s.height) }); q.closeSubpath() } }
            func bent(_ x0: CGFloat, _ x1: CGFloat, _ d: CGFloat) -> Path {
                Path { q in
                    let y0 = 0.2 * s.height, y1 = 0.8 * s.height, w = s.width
                    q.move(to: CGPoint(x: x0 * w, y: y0))
                    q.addQuadCurve(to: CGPoint(x: x1 * w, y: y0), control: CGPoint(x: (x0 + x1) / 2 * w, y: y0 - d * s.height))
                    q.addLine(to: CGPoint(x: x1 * w, y: y1))
                    q.addQuadCurve(to: CGPoint(x: x0 * w, y: y1), control: CGPoint(x: (x0 + x1) / 2 * w, y: y1 + d * s.height))
                    q.closeSubpath()
                }
            }
            let two: [Path] = switch projection {
            case .auto: [shape([(0.05, 0.15), (0.55, 0.15), (0.55, 0.85), (0.05, 0.85)]), shape([(0.45, 0.15), (0.95, 0.15), (0.95, 0.85), (0.45, 0.85)])]
            case .perspective: [shape([(0.02, 0.02), (0.55, 0.22), (0.55, 0.78), (0.02, 0.98)]), shape([(0.45, 0.22), (0.98, 0.02), (0.98, 0.98), (0.45, 0.78)])]
            case .cylindrical: [bent(0.04, 0.56, 0.18), bent(0.44, 0.96, 0.18)]
            case .spherical: [bent(0.1, 0.9, 0.38), bent(0.3, 0.7, 0.38)]
            case .collage: [shape([(0.02, 0.24), (0.5, 0.08), (0.6, 0.74), (0.12, 0.92)]), shape([(0.46, 0.2), (0.96, 0.2), (0.96, 0.84), (0.46, 0.84)])]
            case .reposition: [shape([(0.04, 0.05), (0.54, 0.05), (0.54, 0.7), (0.04, 0.7)]), shape([(0.44, 0.3), (0.94, 0.3), (0.94, 0.95), (0.44, 0.95)])]
            }
            for p in two { g.fill(p, with: .color(.primary.opacity(0.18))); g.stroke(p, with: .color(.primary.opacity(0.7)), lineWidth: 1) }
        }
        .accessibilityHidden(true)
    }
}
