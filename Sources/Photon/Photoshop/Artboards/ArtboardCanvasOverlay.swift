import AppKit
import PhotonCore
import SwiftUI

// What the canvas shows for artboards and slices whatever the tool: each artboard's name above
// its top-left corner (click it to select the artboard, drag it to move the artboard), and the
// slices with their numbered badges (View ▸ Show ▸ Slices, or a slice tool). Also the right-click
// menus of the slice tools.

@MainActor @Observable final class ArtboardViewOptions {
    static let shared = ArtboardViewOptions()
    /// View ▸ Show ▸ Artboard Names.
    var showNames = true
}

struct ArtboardSliceOverlay: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession
    let mapping: CanvasMapping
    @State private var labelDrag: (id: UUID, rect: CGRect, transforms: [UUID: LayerTransform], moved: Bool)?

    var body: some View {
        let _ = doc.followLive()
        let _ = ArtboardToolHandler.installOptionsBar()
        let _ = SliceToolHandler.installOptionsBars()
        ZStack(alignment: .topLeading) {
            if SliceUI.shared.visible(session, doc: doc) { slices.allowsHitTesting(false) }
            if ArtboardViewOptions.shared.showNames && PSViewOptions.shared.extras {
                ForEach(doc.document.artboards, id: \.id) { ab in label(ab) }
            }
        }
    }

    // MARK: Artboard names

    @ViewBuilder private func label(_ ab: DocLayer) -> some View {
        if let r = ab.artboardRect {
            let p = mapping.toView(CGPoint(x: mapping.flipped ? r.maxX : r.minX, y: r.minY))      // mirrored, its other corner is on the left
            let active = doc.activeArtboardID == ab.id
            Text(ab.name)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.white : Color(white: 0.72))
                .shadow(color: .black.opacity(0.85), radius: 1)       // readable over a light layer too
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
                .rotationEffect(.radians(mapping.flipped ? -mapping.rotation : mapping.rotation), anchor: .bottomLeading)
                .alignmentGuide(.leading) { _ in 0 }
                .offset(x: p.x, y: p.y - 17)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { g in dragLabel(ab, g.translation) }
                    .onEnded { g in endLabel(ab, g.translation) })
                .help("“\(ab.name)”: click to select the artboard, drag to move it")
                .opacity(ab.visible ? 1 : 0.5)
        }
    }

    private func canvasDelta(_ t: CGSize) -> CGPoint {
        let s = max(mapping.scale, 0.0001)
        let c = cos(-mapping.rotation), sn = sin(-mapping.rotation), w = mapping.flipped ? -t.width : t.width
        return CGPoint(x: ((w * c - t.height * sn) / s).rounded(), y: ((w * sn + t.height * c) / s).rounded())
    }

    private func dragLabel(_ ab: DocLayer, _ t: CGSize) {
        if labelDrag == nil {
            guard let r = ab.artboardRect else { return }
            let placed = doc.document.movableLayers(for: [ab.id])
            let starts = Dictionary(uniqueKeysWithValues: placed.compactMap { id in doc.document.layer(id)?.content.transform.map { (id, $0) } })
            labelDrag = (ab.id, r, starts, false)
        }
        guard var d = labelDrag, ab.locks.canMove else { return }
        if !d.moved, hypot(t.width, t.height) < 3 { return }
        if !d.moved { d.moved = true; labelDrag = d; doc.select([ab.id]); doc.beginGesture(label: "Move Artboard") }
        let delta = canvasDelta(t)
        doc.live { doc in
            for (id, tr) in d.transforms { var u = tr; u.x += Double(delta.x); u.y += Double(delta.y); doc.update(id) { $0.content.transform = u } }
            doc.update(d.id) { $0.artboard?.rect = d.rect.offsetBy(dx: delta.x, dy: delta.y) }
        }
    }

    private func endLabel(_ ab: DocLayer, _ t: CGSize) {
        defer { labelDrag = nil }
        guard let d = labelDrag, d.moved else { doc.select([ab.id]); return }
        doc.growCanvasForArtboards()
        doc.endGesture(label: "Move Artboard")
    }

    // MARK: Slices

    private var slices: some View {
        let ui = SliceUI.shared
        let sel = ui.selection(doc)
        let auto = ui.selectedAuto[doc.id]
        let all = SliceOps.numbered(doc.document).filter { !($0.isAuto && ui.hideAuto) }
        let m = mapping
        let blue = Color(red: 0.35, green: 0.62, blue: 1)
        return Canvas { ctx, _ in
            for s in all {
                let q = ArtboardToolHandler.corners(s.rect).map(m.toView)
                var p = Path(); p.addLines(q); p.closeSubpath()
                let picked = s.userID.map(sel.contains) ?? (auto == s.rect)
                if s.isAuto {
                    ctx.stroke(p, with: .color(Color(white: 0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else {
                    ctx.stroke(p, with: .color(picked ? Color(red: 0.95, green: 0.75, blue: 0.2) : blue), lineWidth: picked ? 1.5 : 1)
                }
                if picked, s.isAuto { ctx.stroke(p, with: .color(Color(red: 0.95, green: 0.75, blue: 0.2)), lineWidth: 1.5) }
                // the badge: number and a small slice mark, in the top-left corner
                let tl = q[0]
                let text = ctx.resolve(Text(String(format: "%02d", s.number)).font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
                let size = text.measure(in: CGSize(width: 60, height: 20))
                let box = CGRect(x: tl.x + 2, y: tl.y + 2, width: size.width + 14, height: size.height + 2)
                ctx.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(s.isAuto ? Color(white: 0.45).opacity(0.85) : blue.opacity(picked ? 1 : 0.85)))
                ctx.draw(text, at: CGPoint(x: box.minX + 3, y: box.midY), anchor: .leading)
                var mark = Path()
                mark.addRect(CGRect(x: box.maxX - 9, y: box.minY + 3, width: 6, height: box.height - 6))
                ctx.stroke(mark, with: .color(.white.opacity(0.9)), lineWidth: 0.8)
                let own = s.userID.flatMap { id in doc.document.slices.first { $0.id == id } }
                if own?.layer != nil {                                           // a layer-based slice: a second sheet behind
                    var back = Path(); let y = box.minY + 1.5
                    back.move(to: CGPoint(x: box.maxX - 7, y: y)); back.addLine(to: CGPoint(x: box.maxX - 1.5, y: y)); back.addLine(to: CGPoint(x: box.maxX - 1.5, y: box.maxY - 5))
                    ctx.stroke(back, with: .color(.white.opacity(0.9)), lineWidth: 0.8)
                }
                if own?.kind == .noImage {
                    var x = Path(); x.move(to: CGPoint(x: box.maxX - 9, y: box.minY + 3)); x.addLine(to: CGPoint(x: box.maxX - 3, y: box.maxY - 3))
                    ctx.stroke(x, with: .color(.white), lineWidth: 0.8)
                }
            }
        }
    }
}

// MARK: - Right-click menus

@MainActor enum ArtboardSliceMenus {
    /// The slice tools' menu (Photoshop's, on a slice): Delete Slice, Edit Slice Options…,
    /// Promote to User Slice, Combine Slices, Divide Slice…, and the stacking order.
    static func items(doc: DocumentModel, session: DocumentSession, point: CGPoint) -> [CanvasMenuItem]? {
        guard [.slice, .sliceSelect].contains(session.tool) else { return nil }
        let ui = SliceUI.shared
        if let s = SliceOps.userSlice(at: point, in: doc.document), !ui.selection(doc).contains(s.id) {
            ui.select([s.id], in: doc)
        } else if SliceOps.userSlice(at: point, in: doc.document) == nil,
                  let a = SliceOps.numbered(doc.document).first(where: { $0.isAuto && $0.rect.contains(point) }) {
            ui.select([], in: doc)
            ui.selectedAuto[doc.id] = a.rect
        }
        let sel = ui.selection(doc)
        let isAuto = sel.isEmpty && ui.selectedAuto[doc.id] != nil
        guard !sel.isEmpty || isAuto else { return nil }
        let one = sel.count == 1, free = SliceOps.free(Array(sel), in: doc.document)
        return [
            CanvasMenuItem(id: "slice.delete", title: sel.count > 1 ? "Delete Slices" : "Delete Slice", enabled: !sel.isEmpty),
            CanvasMenuItem(id: "slice.options", title: "Edit Slice Options…", enabled: one),
            CanvasMenuItem(id: "slice.promote", title: "Promote to User Slice", enabled: isAuto || doc.canPromoteSlice),
            CanvasMenuItem(id: "slice.combine", title: "Combine Slices", enabled: sel.count > 1 && free),
            CanvasMenuItem(id: "slice.divide", title: "Divide Slice…", enabled: one && free),
            .separator,
            CanvasMenuItem(id: "slice.front", title: "Bring to Front", enabled: free),
            CanvasMenuItem(id: "slice.forward", title: "Bring Forward", enabled: free),
            CanvasMenuItem(id: "slice.backward", title: "Send Backward", enabled: free),
            CanvasMenuItem(id: "slice.back", title: "Send to Back", enabled: free),
        ]
    }

    static func perform(_ id: String, doc: DocumentModel) {
        let sel = SliceUI.shared.selection(doc)
        switch id {
        case "slice.delete": doc.deleteSelectedSlices()
        case "slice.options": if let s = sel.first { SliceOptionsDialog.present(doc, slice: s) }
        case "slice.promote": doc.promoteSlices()
        case "slice.combine": doc.combineSlices()
        case "slice.divide": if let s = sel.first { DivideSliceDialog.present(doc, slice: s) }
        case "slice.front": doc.arrangeSlices(.front)
        case "slice.forward": doc.arrangeSlices(.forward)
        case "slice.backward": doc.arrangeSlices(.backward)
        case "slice.back": doc.arrangeSlices(.back)
        default: break
        }
    }

    /// The canvas's right-click, for the slice tools; false when it isn't theirs.
    static func show(in view: NSView, event: NSEvent, doc: DocumentModel, session: DocumentSession, point: CGPoint) -> Bool {
        guard [.slice, .sliceSelect].contains(session.tool) else { return false }
        guard let items = items(doc: doc, session: session, point: point) else { return true }
        let m = CanvasContextMenu.nsMenu(items) { [weak doc] id in if let doc { perform(id, doc: doc) } }
        m.open(with: event, for: view)
        return true
    }
}

// MARK: - Menus

/// View ▸ Show's items for artboards and slices.
struct ArtboardSliceShowMenuItems: View {
    var body: some View {
        let ui = SliceUI.shared, a = ArtboardViewOptions.shared
        PSMenuItem(id: "view.artboardNames", title: (a.showNames ? "✓ " : "") + "Artboard Names")
        PSMenuItem(id: "view.slices", title: (ui.show ? "✓ " : "") + "Slices")
        PSMenuItem(id: "view.notes", title: (NotesUI.shared.showNotes ? "✓ " : "") + "Notes")
        PSMenuItem(id: "view.count", title: (NotesUI.shared.showCounts ? "✓ " : "") + "Count")
    }
}

/// View ▸ Lock Slices and Clear Slices (they sit after Clear Guides in Photoshop).
struct SliceViewMenuItems: View {
    var body: some View {
        PSMenuItem(id: "view.lockSlices", title: (SliceUI.shared.locked ? "✓ " : "") + "Lock Slices")
        PSMenuItem(id: "view.clearSlices")
    }
}
