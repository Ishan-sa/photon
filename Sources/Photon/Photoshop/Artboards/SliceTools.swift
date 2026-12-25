import AppKit
import PhotonCore
import SwiftUI

// Owner: artboards & slice agent. Photoshop's Slice tool (draw user slices; ⌘ borrows Slice
// Select) and Slice Select tool (click to select, ⇧ adds, drag to move, handles resize,
// double-click for Slice Options, Delete removes, arrows nudge), both in the C group with Crop.
// Slices themselves live in PhotonCore (Slices.swift); the canvas draws them (SliceOverlay).

/// Slice view state: View ▸ Show ▸ Slices, Lock Slices, the selection per document and the
/// Slice tool's style.
@MainActor @Observable final class SliceUI {
    static let shared = SliceUI()
    /// View ▸ Show ▸ Slices (the slice tools show them whatever this says).
    var show = true
    /// View ▸ Lock Slices.
    var locked = false
    /// Slice Select's Hide Auto Slices.
    var hideAuto = false
    /// Selected user slices, per document.
    var selected: [UUID: Set<UUID>] = [:]
    /// A selected auto slice (Promote turns it into a user slice), per document.
    var selectedAuto: [UUID: CGRect] = [:]

    enum Style: String, CaseIterable { case normal, fixedRatio, fixedSize
        var label: String { self == .normal ? "Normal" : self == .fixedRatio ? "Fixed Aspect Ratio" : "Fixed Size" }
    }
    var style: Style = .normal
    var styleWidth: Double = 1
    var styleHeight: Double = 1

    func selection(_ doc: DocumentModel) -> Set<UUID> { (selected[doc.id] ?? []).filter { id in doc.document.slices.contains { $0.id == id } } }
    func select(_ ids: Set<UUID>, in doc: DocumentModel) { selected[doc.id] = ids; selectedAuto[doc.id] = nil }

    /// Slices show on the canvas: with a slice tool, or (View ▸ Show ▸ Slices) once there are
    /// user slices; a document that was never sliced shows none.
    func visible(_ session: DocumentSession, doc: DocumentModel? = nil) -> Bool {
        if [.slice, .sliceSelect].contains(session.tool) { return true }
        guard show, PSViewOptions.shared.extras else { return false }
        return doc.map { !$0.document.slices.isEmpty } ?? true
    }
}

extension DocumentModel {
    /// Slice edits are one History step each.
    func sliceEdit(_ label: String, _ body: (inout PhotonDocument) -> Void) { change(label: label, body) }

    var selectedSlices: [DocSlice] {
        let sel = SliceUI.shared.selection(self)
        return document.slices.filter { sel.contains($0.id) }
    }

    func deleteSelectedSlices() {
        let sel = SliceUI.shared.selection(self)
        guard !sel.isEmpty else { return }
        sliceEdit(sel.count == 1 ? "Delete Slice" : "Delete Slices") { $0.slices.removeAll { sel.contains($0.id) } }
        SliceUI.shared.select([], in: self)
    }

    func slicesFromGuides() {
        guard !document.guides.isEmpty else { NSSound.beep(); return }
        sliceEdit("Slices From Guides") { _ = SliceOps.fromGuides(&$0) }
        SliceUI.shared.show = true
    }

    func clearSlices() {
        guard !document.slices.isEmpty else { return }
        sliceEdit("Clear Slices") { $0.slices.removeAll() }
        SliceUI.shared.select([], in: self)
    }

    /// Slices picked that stay put: a layer-based one follows its layer until it's promoted.
    var selectedSlicesFree: Bool { SliceOps.free(Array(SliceUI.shared.selection(self)), in: document) }
    /// Promote to User Slice has an auto or a layer-based slice to work on.
    var canPromoteSlice: Bool {
        let sel = selectedSlices
        return sel.isEmpty ? SliceUI.shared.selectedAuto[id] != nil : sel.contains { $0.layer != nil }
    }

    func newLayerSlices() {
        let ids = selectedLayerIDs, r = renderer
        var made: [UUID] = []
        change(label: "New Layer Based Slice") { made = SliceOps.addLayerSlices(ids, in: &$0, renderer: r) }
        SliceUI.shared.show = true
        SliceUI.shared.select(Set(made), in: self)
    }

    func promoteSlices() {
        let ids = selectedSlices.filter { $0.layer != nil }.map(\.id)
        guard !ids.isEmpty else { return promoteAutoSlice() }
        sliceEdit("Promote to User Slice") { SliceOps.promote(layerSlices: ids, in: &$0) }
    }

    func promoteAutoSlice() {
        guard let r = SliceUI.shared.selectedAuto[id] else { return }
        var made: UUID?
        sliceEdit("Promote to User Slice") { made = SliceOps.promote(r, in: &$0) }
        if let made { SliceUI.shared.select([made], in: self) }
    }

    func arrangeSlices(_ how: SliceOps.Arrange) {
        let sel = Array(SliceUI.shared.selection(self))
        guard SliceOps.free(sel, in: document) else { return }
        let label: String = ["front": "Bring Slice to Front", "forward": "Bring Slice Forward", "backward": "Send Slice Backward",
                             "back": "Send Slice to Back"][how.rawValue]!
        sliceEdit(label) { SliceOps.arrange(sel, how, in: &$0) }
    }

    func combineSlices() {
        let sel = Array(SliceUI.shared.selection(self))
        guard SliceOps.free(sel, in: document) else { return }
        var out: UUID?
        sliceEdit("Combine Slices") { out = SliceOps.combine(sel, in: &$0) }
        if let out { SliceUI.shared.select([out], in: self) }
    }
}

@MainActor final class SliceToolHandler: CanvasToolHandler {
    static let shared = SliceToolHandler()

    private enum Drag {
        case draw(start: CGPoint, id: UUID?)
        case move(start: CGPoint, rects: [UUID: CGRect])
        case resize(id: UUID, handle: TransformBox.Handle, start: CGPoint, rect: CGRect)
    }
    private var drag: Drag?

    /// Slice Select's behaviour: the tool itself, or the Slice tool with ⌘ held (Photoshop).
    private func selecting(_ e: CanvasEvent, _ session: DocumentSession) -> Bool {
        session.tool == .sliceSelect || e.modifiers.contains(.command)
    }

    func selectedHandle(at p: CGPoint, doc: DocumentModel) -> (UUID, TransformBox.Handle)? {
        let sel = doc.selectedSlices
        guard sel.count == 1, let s = sel.first, s.layer == nil else { return nil }
        return QuadGesture.handle(at: p, in: ArtboardToolHandler.corners(s.rect), radius: handleRadius(doc)).map { (s.id, $0) }
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        drag = nil
        let ui = SliceUI.shared
        if selecting(e, session) {
            if e.clickCount == 2, let s = SliceOps.userSlice(at: e.point, in: doc.document) {
                ui.select([s.id], in: doc)
                SliceOptionsDialog.present(doc, slice: s.id)
                return
            }
            if !ui.locked, let (id, h) = selectedHandle(at: e.point, doc: doc), let r = doc.document.slices.first(where: { $0.id == id })?.rect {
                doc.beginGesture(label: "Resize Slice")
                drag = .resize(id: id, handle: h, start: e.point, rect: r)
                return
            }
            if let s = SliceOps.userSlice(at: e.point, in: doc.document) {
                var sel = ui.selection(doc)
                if e.modifiers.contains(.shift) {
                    if sel.contains(s.id) { sel.remove(s.id) } else { sel.insert(s.id) }
                } else if !sel.contains(s.id) {
                    sel = [s.id]
                }
                ui.select(sel, in: doc)
                guard !ui.locked, sel.contains(s.id), doc.selectedSlicesFree else { return }
                doc.beginGesture(label: "Move Slice")
                drag = .move(start: e.point, rects: Dictionary(uniqueKeysWithValues: doc.selectedSlices.map { ($0.id, $0.rect) }))
                return
            }
            // an auto slice: selected (Promote makes it a user slice)
            ui.select([], in: doc)
            if let a = SliceOps.numbered(doc.document).first(where: { $0.isAuto && $0.rect.contains(e.point) }) {
                ui.selectedAuto[doc.id] = a.rect
            }
            return
        }
        guard !ui.locked else { NSSound.beep(); return }
        drag = .draw(start: e.point, id: nil)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let d = drag else { return }
        let c = doc.document.canvasRect
        switch d {
        case .draw(let start, let id):
            var w = e.point.x - start.x, h = e.point.y - start.y
            let ui = SliceUI.shared
            switch ui.style {
            case .normal:
                if e.modifiers.contains(.shift) { let s = max(abs(w), abs(h)); w = w < 0 ? -s : s; h = h < 0 ? -s : s }
            case .fixedRatio:
                let k = max(ui.styleWidth, 0.001) / max(ui.styleHeight, 0.001)
                if abs(w) / k > abs(h) { h = (h < 0 ? -1 : 1) * abs(w) / k } else { w = (w < 0 ? -1 : 1) * abs(h) * k }
            case .fixedSize:
                w = ui.styleWidth; h = ui.styleHeight
            }
            let r = (ui.style == .fixedSize ? CGRect(x: e.point.x, y: e.point.y, width: w, height: h)
                     : CGRect(x: min(start.x, start.x + w), y: min(start.y, start.y + h), width: abs(w), height: abs(h)))
                .integral.intersection(c)
            guard !r.isNull, r.width >= 1, r.height >= 1 else { return }
            if let id {
                doc.live { d in if let i = d.slices.firstIndex(where: { $0.id == id }) { d.slices[i].rect = r } }
            } else {
                doc.beginGesture(label: "Slice")
                let s = DocSlice(rect: r)
                doc.live { $0.slices.append(s) }
                SliceUI.shared.select([s.id], in: doc)
                drag = .draw(start: start, id: s.id)
            }
        case .move(let start, let rects):
            var dx = (e.point.x - start.x).rounded(), dy = (e.point.y - start.y).rounded()
            if e.modifiers.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            doc.live { d in
                for i in d.slices.indices { if let r = rects[d.slices[i].id] { d.slices[i].rect = r.offsetBy(dx: dx, dy: dy) } }
            }
        case .resize(let id, let h, let start, let rect):
            let r = ArtboardToolHandler.resized(rect, handle: h, by: CGPoint(x: e.point.x - start.x, y: e.point.y - start.y))
            doc.live { d in if let i = d.slices.firstIndex(where: { $0.id == id }) { d.slices[i].rect = r } }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let d = drag else { return }
        drag = nil
        switch d {
        case .draw(_, let id): if id != nil { doc.endGesture(label: "Slice") }
        case .move: doc.endGesture(label: "Move Slice")
        case .resize: doc.endGesture(label: "Resize Slice")
        }
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        let sel = SliceUI.shared.selection(doc)
        guard !sel.isEmpty else { return false }
        if event.keyCode == 51 || event.keyCode == 117 {            // Delete / forward delete
            doc.deleteSelectedSlices()
            return true
        }
        guard let (dx, dy) = arrowDelta(event), !SliceUI.shared.locked, doc.selectedSlicesFree else { return false }
        doc.sliceEdit("Nudge Slice") { d in
            for i in d.slices.indices where sel.contains(d.slices[i].id) { d.slices[i].rect = d.slices[i].rect.offsetBy(dx: dx, dy: dy) }
        }
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        let sel = doc.selectedSlices
        guard sel.count == 1, sel[0].layer == nil, let r = sel.first?.rect, session.tool == .sliceSelect else { return nil }
        let handles = TransformBox.Handle.allCases.map { mapping.toView(QuadGesture.position(of: $0, in: ArtboardToolHandler.corners(r))) }
        return AnyView(Canvas { ctx, _ in
            for h in handles {
                let b = CGRect(x: h.x - 3, y: h.y - 3, width: 6, height: 6)
                ctx.fill(Path(b), with: .color(Color(red: 0.95, green: 0.75, blue: 0.2)))
                ctx.stroke(Path(b), with: .color(.black.opacity(0.6)), lineWidth: 0.5)
            }
        })
    }

    var cursor: NSCursor { PSCursors.cursor(.slice) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        let selectingNow = session.tool == .sliceSelect || c.modifiers.contains(.command)
        if selectingNow, let p = c.point, let (id, h) = selectedHandle(at: p, doc: doc),
           let r = doc.document.slices.first(where: { $0.id == id })?.rect {
            return PSCursors.cursor(.scale(angle: handleViewAngle(ArtboardToolHandler.corners(r), h, c.mapping) % 180))
        }
        if session.tool == .slice, c.modifiers.contains(.command) {
            var m = c; m.modifiers.remove(.command)
            return m.standard(.sliceSelect)
        }
        return c.standard(session.tool)
    }

    // MARK: Options bars

    private static var installed = false
    static func installOptionsBars() {
        guard !installed else { return }
        installed = true
        PSOptionsBar.register(.slice) { s, d in AnyView(SliceOptionsBar(session: s, doc: d)) }
        PSOptionsBar.register(.sliceSelect) { s, d in AnyView(SliceSelectOptionsBar(session: s, doc: d)) }
    }
}

/// The Slice tool's options bar: Style (Normal / Fixed Aspect Ratio / Fixed Size), Width,
/// Height, Slices From Guides.
struct SliceOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var ui = SliceUI.shared

    var body: some View {
        HStack(spacing: 10) {
            Text("Style:").foregroundStyle(.secondary)
            Picker("", selection: $ui.style) { ForEach(SliceUI.Style.allCases, id: \.self) { Text($0.label).tag($0) } }
                .labelsHidden().controlSize(.small).fixedSize()
            if ui.style != .normal {
                field("Width", $ui.styleWidth)
                Button { (ui.styleWidth, ui.styleHeight) = (ui.styleHeight, ui.styleWidth) } label: { Image(systemName: "arrow.left.arrow.right") }
                    .buttonStyle(.borderless).help("Swap width and height")
                field("Height", $ui.styleHeight)
            }
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            PSBarButton(title: "Slices From Guides", help: "Replaces the slices with the cells between the guides",
                        disabled: doc?.document.guides.isEmpty != false) { doc?.slicesFromGuides() }
        }
    }

    private func field(_ label: String, _ v: Binding<Double>) -> some View {
        HStack(spacing: 3) {
            Text(label + ":").foregroundStyle(.secondary)
            TextField("", value: v, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 52)
            if ui.style == .fixedSize { Text("px").foregroundStyle(.secondary) }
        }
    }
}

/// Slice Select's options bar: stacking order, Promote, Divide…, Hide Auto Slices, Slice Options.
struct SliceSelectOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var ui = SliceUI.shared

    var body: some View {
        let sel = doc.map { ui.selection($0) } ?? [], free = doc?.selectedSlicesFree == true
        HStack(spacing: 8) {
            ForEach([(SliceOps.Arrange.front, "square.3.layers.3d.top.filled", "Bring to Front"),
                     (.forward, "square.2.layers.3d.top.filled", "Bring Forward"),
                     (.backward, "square.2.layers.3d.bottom.filled", "Send Backward"),
                     (.back, "square.3.layers.3d.bottom.filled", "Send to Back")], id: \.2) { how, symbol, help in
                PSBarButton(title: "", symbol: symbol, help: help, disabled: !free) { doc?.arrangeSlices(how) }
            }
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            PSBarButton(title: "Promote", help: "Make the selected auto or layer-based slice a user slice",
                        disabled: doc?.canPromoteSlice != true) { doc?.promoteSlices() }
            PSBarButton(title: "Divide…", help: "Divide Slice", disabled: sel.count != 1 || !free) {
                if let d = doc, let id = sel.first { DivideSliceDialog.present(d, slice: id) }
            }
            PSBarButton(title: ui.hideAuto ? "Show Auto Slices" : "Hide Auto Slices") { ui.hideAuto.toggle() }
            PSBarButton(title: "", symbol: "slider.horizontal.3", help: "Slice Options", disabled: sel.count != 1) {
                if let d = doc, let id = sel.first { SliceOptionsDialog.present(d, slice: id) }
            }
        }
    }
}

// MARK: - Dialogs

@MainActor enum SliceOptionsDialog {
    static func present(_ doc: DocumentModel, slice id: UUID) {
        guard let s = doc.document.slices.first(where: { $0.id == id }) else { return }
        let n = SliceOps.numbered(doc.document).first { $0.userID == id }?.number ?? 1
        PSDialog.present { close in
            SliceOptionsView(slice: s, defaultName: SliceOps.defaultName(document: doc.title, number: n), close: close) { edited in
                doc.sliceEdit("Slice Options") { d in if let i = d.slices.firstIndex(where: { $0.id == id }) { d.slices[i] = edited } }
            }
        }
    }
}

/// Photoshop's Slice Options: Slice Type, Name, URL, Target, Message Text, Alt Tag, Dimensions.
struct SliceOptionsView: View {
    @State var slice: DocSlice
    let defaultName: String
    let close: () -> Void
    let ok: (DocSlice) -> Void
    @State private var opening: DocSlice?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Slice Options").font(.headline)
            Grid(alignment: .leading, verticalSpacing: 7) {
                GridRow {
                    Text("Slice Type:")
                    Picker("", selection: $slice.kind) { ForEach(SliceKind.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 120)
                }
                GridRow { Text("Name:"); TextField(defaultName, text: $name).frame(width: 240) }
                GridRow { Text("URL:"); TextField("", text: $slice.url).frame(width: 240).disabled(slice.kind == .noImage) }
                GridRow { Text("Target:"); TextField("", text: $slice.target).frame(width: 240).disabled(slice.kind == .noImage) }
                GridRow { Text("Message Text:"); TextField("", text: $slice.message).frame(width: 240) }
                GridRow { Text("Alt Tag:"); TextField("", text: $slice.altText).frame(width: 240).disabled(slice.kind == .noImage) }
            }
            GroupBox("Dimensions") {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow {
                        Text("X:"); TextField("", value: $slice.x, format: .number.grouping(.never)).frame(width: 70)
                        Text("W:"); TextField("", value: $slice.width, format: .number.grouping(.never)).frame(width: 70)
                    }
                    GridRow {
                        Text("Y:"); TextField("", value: $slice.y, format: .number.grouping(.never)).frame(width: 70)
                        Text("H:"); TextField("", value: $slice.height, format: .number.grouping(.never)).frame(width: 70)
                    }
                }
                .padding(4)
            }
            .disabled(slice.layer != nil)                                      // its layer sets them
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { slice = o; name = o.name ?? "" } })
                Button("OK") {
                    var s = slice
                    s.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name
                    s.width = max(1, s.width); s.height = max(1, s.height)
                    ok(s); close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 380)
        .onAppear { if opening == nil { opening = slice; name = slice.name ?? "" } }
    }
}

@MainActor enum DivideSliceDialog {
    static func present(_ doc: DocumentModel, slice id: UUID) {
        guard let s = doc.document.slices.first(where: { $0.id == id }) else { return }
        PSDialog.present { close in
            DivideSliceView(slice: s, close: close) { rows, cols, rowPx, colPx in
                var made: [UUID] = []
                doc.sliceEdit("Divide Slice") { d in
                    if rowPx != nil || colPx != nil {
                        made = SliceOps.divide(id, pieceHeight: rowPx, pieceWidth: colPx, in: &d)
                        if rowPx == nil, rows > 1 { for m in made { _ = SliceOps.divide(m, rows: rows, columns: 1, in: &d) } }
                        if colPx == nil, cols > 1 { for m in made { _ = SliceOps.divide(m, rows: 1, columns: cols, in: &d) } }
                    } else {
                        made = SliceOps.divide(id, rows: rows, columns: cols, in: &d)
                    }
                }
                SliceUI.shared.select(Set(made), in: doc)
            }
        }
    }
}

/// Photoshop's Divide Slice: Divide Horizontally Into (… slices down, evenly spaced / … pixels per
/// slice) and Divide Vertically Into (… slices across / … pixels per slice).
struct DivideSliceView: View {
    let slice: DocSlice
    let close: () -> Void
    let ok: (Int, Int, Int?, Int?) -> Void
    @State private var horizontal = true
    @State private var vertical = false
    @State private var rowsByCount = true
    @State private var colsByCount = true
    @State private var rows = 2
    @State private var cols = 2
    @State private var rowPx = 0
    @State private var colPx = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Divide Slice").font(.headline)
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Divide Horizontally Into", isOn: $horizontal)
                    Picker("", selection: $rowsByCount) {
                        HStack { TextField("", value: $rows, format: .number).frame(width: 50); Text("slices down, evenly spaced") }.tag(true)
                        HStack { TextField("", value: $rowPx, format: .number).frame(width: 50); Text("pixels per slice") }.tag(false)
                    }
                    .pickerStyle(.radioGroup).labelsHidden().disabled(!horizontal)
                }
                .padding(4)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Divide Vertically Into", isOn: $vertical)
                    Picker("", selection: $colsByCount) {
                        HStack { TextField("", value: $cols, format: .number).frame(width: 50); Text("slices across, evenly spaced") }.tag(true)
                        HStack { TextField("", value: $colPx, format: .number).frame(width: 50); Text("pixels per slice") }.tag(false)
                    }
                    .pickerStyle(.radioGroup).labelsHidden().disabled(!vertical)
                }
                .padding(4)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { horizontal = true; vertical = false; rows = 2; cols = 2; rowPx = 0; colPx = 0 })
                Button("OK") {
                    let r = horizontal && rowsByCount ? max(1, rows) : 1
                    let c = vertical && colsByCount ? max(1, cols) : 1
                    let rp = horizontal && !rowsByCount && rowPx > 0 ? rowPx : nil
                    let cp = vertical && !colsByCount && colPx > 0 ? colPx : nil
                    ok(r, c, rp, cp); close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 340)
        .onAppear { rowPx = slice.height / 2; colPx = slice.width / 2 }
    }
}
