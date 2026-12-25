import AppKit
import PhotonCore
import SwiftUI

// Owner: content-aware agent. The J group's Patch, Content-Aware Move and Red Eye tools.
//
// Patch and Content-Aware Move work like Photoshop's: draw around an area (or use the current
// selection), then drag from inside it. Patch's result lands on the Retouch layer (a fill patch,
// like Remove's); Content-Aware Move's on a new pixel layer. Red Eye clicks add a small fill to
// the Retouch layer. All of it reads the canvas up to the active layer ("sample all layers"). With
// alpha channels or a layer mask selected, Patch and Content-Aware Move change those instead.

/// The tools' options and in-progress state (one set for the app, like Photoshop's tool presets).
@MainActor @Observable
final class ContentAwareUI {
    static let shared = ContentAwareUI()

    var patch = ContentAwarePatchOp.Options()
    var move = ContentAwareMoveOp.Options()
    var pupilSize: Double = 50
    var darken: Double = 50

    /// A lasso being drawn (canvas px).
    var lasso: [CGPoint] = []
    /// Dragging the selection: where it started and the offset so far (canvas px).
    var dragStart: CGPoint?
    var dragOffset: CGSize = .zero
    /// A result is being computed.
    var busy: String?
    var lastMessage: String?
}

final class ContentAwareToolHandler: CanvasToolHandler {
    static let shared = ContentAwareToolHandler()
    private var ui: ContentAwareUI { .shared }
    private var lassoOp: SelectionOp = .replace

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard ui.busy == nil else { return }
        if session.tool == .redEye {
            ContentAwareActions.redEye(at: e.point, doc: doc)
            return
        }
        let op = SelectionOp.from(shift: e.modifiers.contains(.shift), option: e.modifiers.contains(.option)) ?? .replace
        if op == .replace, doc.selection != nil, doc.selectionContains(e.point) {
            ui.dragStart = e.point
            ui.dragOffset = .zero
            return
        }
        lassoOp = op
        ui.lasso = [e.point]
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let s = ui.dragStart {
            var d = CGSize(width: e.point.x - s.x, height: e.point.y - s.y)
            if e.modifiers.contains(.shift) { if abs(d.width) > abs(d.height) { d.height = 0 } else { d.width = 0 } }
            ui.dragOffset = d
            return
        }
        guard !ui.lasso.isEmpty, let last = ui.lasso.last, hypot(e.point.x - last.x, e.point.y - last.y) >= 1.5 / max(doc.viewScale, 0.01) else { return }
        ui.lasso.append(e.point)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if ui.dragStart != nil {
            let off = ui.dragOffset
            ui.dragStart = nil
            ui.dragOffset = .zero
            guard hypot(off.width, off.height) >= 1 else { return }
            if session.tool == .patch { ContentAwareActions.patch(offset: CGPoint(x: off.width, y: off.height), doc: doc) }
            else { ContentAwareActions.move(offset: CGPoint(x: off.width, y: off.height), doc: doc) }
            return
        }
        let pts = ui.lasso
        ui.lasso = []
        guard pts.count >= 3 else {
            if lassoOp == .replace, doc.selection != nil { doc.setSelection(nil, label: "Deselect") }
            return
        }
        doc.setSelection(DocumentSelection.polygon(pts, canvas: doc.document.size), op: lassoOp, label: "Lasso")
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        if event.keyCode == 53, ui.dragStart != nil || !ui.lasso.isEmpty {           // Esc
            ui.dragStart = nil; ui.dragOffset = .zero; ui.lasso = []
            return true
        }
        return false
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ContentAwareToolOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// Patch / Content-Aware Move: their icon with the op's badge (they draw a selection first);
    /// Red Eye: the eye. Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool) { i in
            i.insideSelection = doc.selection != nil && (c.point.map(doc.selectionContains) ?? false)
        }
    }
}

/// Running the tools (also used by the harness).
@MainActor enum ContentAwareActions {
    /// The selection, the canvas the tools see, and the layer they act above.
    static func inputs(_ doc: DocumentModel) -> (sel: Mask, document: PhotonDocument, renderer: DocumentRenderer, active: UUID?)? {
        guard let sel = doc.selection else { NSSound.beep(); DocumentSession.shared.alert = ContentAwareError.noSelection.localizedDescription; return nil }
        return (sel, doc.document, doc.renderer, doc.activeLayerID)
    }

    static func patch(offset: CGPoint, doc: DocumentModel) {
        guard let (sel, d, renderer, active) = inputs(doc) else { return }
        let opts = ContentAwareUI.shared.patch, channels = doc.partialColors
        if !doc.greyTargets.isEmpty {
            if doc.maskIsLocked(for: .patch) { return }
            doc.runOnAlphas("Patch Tool") { try DocumentChannels.patch(sel, offset: offset, options: opts, on: $0, in: &$1, renderer: $2) }
            return
        }
        run("Patching…", doc: doc, label: "Patch Tool", compute: {
            try ContentAwareTools.patch(sel, offset: offset, options: opts, in: d, active: active, renderer: renderer)
        }, apply: { p, x in
            try ContentAwareTools.addPatch(p, options: opts, active: active, channels: channels, in: &x, package: renderer.package)
        })
    }

    static func move(offset: CGPoint, doc: DocumentModel) {
        guard let (sel, d, renderer, active) = inputs(doc) else { return }
        let opts = ContentAwareUI.shared.move, channels = doc.partialColors
        if !doc.greyTargets.isEmpty {
            if doc.maskIsLocked(for: .contentAwareMove) { return }
            doc.runOnAlphas("Content-Aware Move", after: { doc.moveSelection(dx: offset.x, dy: offset.y, label: "Move Selection") }) {
                try DocumentChannels.contentAwareMove(sel, offset: offset, options: opts, on: $0, in: &$1, renderer: $2)
            }
            return
        }
        run("Moving…", doc: doc, label: "Content-Aware Move", compute: {
            try ContentAwareTools.move(sel, offset: offset, options: opts, in: d, active: active, renderer: renderer)
        }, apply: { p, x in
            try ContentAwareTools.addMove(p, options: opts, active: active, channels: channels, in: &x, renderer: renderer)
        }, after: {
            // the selection follows the moved patch, as in Photoshop
            doc.moveSelection(dx: offset.x, dy: offset.y, label: "Move Selection")
        })
    }

    static func redEye(at point: CGPoint, doc: DocumentModel) {
        let d = doc.document, renderer = doc.renderer, active = doc.activeLayerID
        let ui = ContentAwareUI.shared
        let (size, dark) = (ui.pupilSize, ui.darken), sel = doc.selection
        run("Red Eye…", doc: doc, label: "Red Eye Tool", compute: {
            try ContentAwareTools.redEye(at: point, pupilSize: size, darken: dark, in: d, active: active, selection: sel, renderer: renderer)
        }, apply: { p, x in
            try ContentAwareDocument.addRetouchPatch(p, engine: "red-eye", active: active, in: &x, package: renderer.package)
        })
    }

    /// Computes off the main thread, then applies as one History step and makes the result active.
    static func run(_ busy: String, doc: DocumentModel, label: String,
                    compute: @escaping @Sendable () throws -> ContentAwarePatch,
                    apply: @escaping (ContentAwarePatch, inout PhotonDocument) throws -> UUID,
                    after: (() -> Void)? = nil) {
        let ui = ContentAwareUI.shared
        ui.busy = busy
        Task {
            let result: Result<ContentAwarePatch, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try compute()) } catch { return .failure(error) }
            }.value
            ui.busy = nil
            switch result {
            case .failure(let err):
                ui.lastMessage = err.localizedDescription
                DocumentSession.shared.alert = err.localizedDescription
            case .success(let p):
                var x = doc.document
                do {
                    let id = try apply(p, &x)
                    doc.change(label: label) { $0 = x }
                    doc.activeLayerID = id
                    doc.targetsMask = false
                    ui.lastMessage = "\(label): \(Int(p.box.width))×\(Int(p.box.height)) px"
                    after?()
                } catch {
                    DocumentSession.shared.alert = error.localizedDescription
                }
            }
        }
    }

    static func waitUntilIdle() async {
        while ContentAwareUI.shared.busy != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

/// The lasso being drawn, the selection outline following the drag, and a busy badge.
struct ContentAwareToolOverlay: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping
    private var ui: ContentAwareUI { .shared }

    var body: some View {
        let _ = doc.followLive()
        ZStack {
            Canvas { ctx, _ in
                if ui.lasso.count > 1 {
                    var p = Path()
                    p.addLines(ui.lasso.map { mapping.toView($0) })
                    ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 1))
                    ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                if ui.dragStart != nil, let outline = SelectionOutlines.shared.cached(doc: doc) {
                    let t = SelectionOutlines.viewTransform(mapping, offset: ui.dragOffset)
                    let moved = Path(outline).applying(t)
                    ctx.stroke(moved, with: .color(.black), style: StrokeStyle(lineWidth: 1))
                    ctx.stroke(moved, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    // where it copies from / to
                    let a = mapping.toView(ui.dragStart!)
                    let b = mapping.toView(CGPoint(x: ui.dragStart!.x + ui.dragOffset.width, y: ui.dragStart!.y + ui.dragOffset.height))
                    var arrow = Path(); arrow.move(to: a); arrow.addLine(to: b)
                    ctx.stroke(arrow, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
            }
            if let b = ui.busy { BusyBadge(text: b) }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Options bars

@MainActor enum ContentAwareToolOptions {
    private static var done = false
    static func install() {
        guard !done else { return }
        done = true
        PSOptionsBar.register(.patch) { _, d in AnyView(PatchOptionsBar(doc: d)) }
        PSOptionsBar.register(.contentAwareMove) { _, d in AnyView(MoveOptionsBar(doc: d)) }
        PSOptionsBar.register(.redEye) { _, _ in AnyView(RedEyeOptionsBar()) }
    }
}

private struct BarDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
}

private func intBinding(_ get: @escaping () -> Int, _ set: @escaping (Int) -> Void) -> Binding<Double> {
    Binding(get: { Double(get()) }, set: { set(Int($0.rounded())) })
}

struct PatchOptionsBar: View {
    let doc: DocumentModel?
    @Bindable private var ui = ContentAwareUI.shared

    var body: some View {
        Text("Patch:").foregroundStyle(.secondary)
        Picker("", selection: $ui.patch.contentAware) {
            Text("Normal").tag(false)
            Text("Content-Aware").tag(true)
        }
        .labelsHidden().controlSize(.small).fixedSize()
        BarDivider()
        if ui.patch.contentAware {
            PSValueField(title: "Structure", value: intBinding({ ui.patch.structure }, { ui.patch.structure = max(1, min(7, $0)) }), range: 1...7, unit: "",
                         help: "How closely the patch keeps the source's structure (1–7)")
            PSValueField(title: "Color", value: intBinding({ ui.patch.color }, { ui.patch.color = max(0, min(10, $0)) }), range: 0...10, unit: "",
                         help: "How much colour blends in (0–10)")
        } else {
            Picker("", selection: $ui.patch.mode) { ForEach(ContentAwarePatchOp.Mode.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Source: drag the selection to the area to copy from. Destination: drag it to where the copy goes.")
            PSValueField(title: "Diffusion", value: intBinding({ ui.patch.diffusion }, { ui.patch.diffusion = max(1, min(7, $0)) }), range: 1...7, unit: "",
                         help: "How softly the patch's edge blends in (1–7)")
        }
        BarDivider()
        Text(doc?.selection == nil ? "Draw around the area to patch" : "Drag the selection to the area to sample from")
            .foregroundStyle(.secondary).lineLimit(1)
        if doc?.greyTargets.isEmpty != false { Text("Sample: All Layers").foregroundStyle(.secondary) }
    }
}

struct MoveOptionsBar: View {
    let doc: DocumentModel?
    @Bindable private var ui = ContentAwareUI.shared

    var body: some View {
        Text("Mode:").foregroundStyle(.secondary)
        Picker("", selection: $ui.move.mode) { ForEach(ContentAwareMoveOp.Mode.allCases) { Text($0.label).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        BarDivider()
        PSValueField(title: "Structure", value: intBinding({ ui.move.structure }, { ui.move.structure = max(1, min(7, $0)) }), range: 1...7, unit: "",
                     help: "How closely the moved area keeps its own edge (1–7)")
        PSValueField(title: "Color", value: intBinding({ ui.move.color }, { ui.move.color = max(0, min(10, $0)) }), range: 0...10, unit: "",
                     help: "How much its colour adapts to where it lands (0–10)")
        BarDivider()
        Text(doc?.selection == nil ? "Draw around what to move" : "Drag the selection to move it; the hole is filled")
            .foregroundStyle(.secondary).lineLimit(1)
        if doc?.greyTargets.isEmpty != false { Text("Output: New Layer").foregroundStyle(.secondary) }
    }
}

struct RedEyeOptionsBar: View {
    @Bindable private var ui = ContentAwareUI.shared

    var body: some View {
        PSValueField(title: "Pupil Size", value: $ui.pupilSize, range: 1...100, unit: "%", help: "Grows or shrinks the area darkened")
        PSValueField(title: "Darken Amount", value: $ui.darken, range: 1...100, unit: "%", help: "How dark the pupil becomes")
        BarDivider()
        Text("Click in a red pupil. The fix goes on the Retouch layer.").foregroundStyle(.secondary).lineLimit(1)
    }
}
