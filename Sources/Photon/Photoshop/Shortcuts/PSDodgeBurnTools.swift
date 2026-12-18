import AppKit
import PhotonCore
import SwiftUI

/// Dodge, Burn and Sponge (O, ⇧O cycles), done the non-destructive way Photoshop users do them:
/// Dodge and Burn paint white / black onto a "Dodge & Burn" layer (50% grey in Overlay mode, which
/// changes nothing until painted) above the active layer; Sponge paints the mask of a "Sponge"
/// Hue/Saturation layer (Saturation −100, hidden everywhere until painted). ⌥ swaps Dodge ↔ Burn
/// and makes Sponge take the effect back. Exposure is the brush Opacity (1…0 set it).
final class DodgeBurnToolHandler: CanvasToolHandler {
    static let shared = DodgeBurnToolHandler()

    static let dodgeBurnName = "Dodge & Burn"
    static let spongeName = "Sponge"
    /// The grey that Overlay leaves unchanged in Photon's compositor (measured in the tests).
    static let neutralGrey = RGB(0.5, 0.5, 0.5)

    private var active = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard !doc.quickMask else { QuickMaskPainter.shared.down(e, doc: doc, session: session); active = true; return }
        let tool = session.tool
        let flip = e.modifiers.contains(.option)
        guard Self.prepareLayer(for: tool, doc: doc) != nil else { NSSound.beep(); return }
        // the painter reads the colour when the stroke starts: swap it in just for that
        let saved = session.foreground
        switch tool {
        case .dodge: session.foreground = flip ? .black : .white
        case .burn: session.foreground = flip ? .white : .black
        default: session.foreground = flip ? .black : .white            // sponge: white shows the effect
        }
        MaskPaintToolHandler.shared.down(CanvasEvent(point: e.point, viewPoint: e.viewPoint, modifiers: e.modifiers.subtracting(.option),
                                                     clickCount: e.clickCount, pressure: e.pressure), doc: doc, session: session)
        session.foreground = saved
        active = true
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard active else { return }
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.drag(e, doc: doc, session: session); return }
        MaskPaintToolHandler.shared.drag(e, doc: doc, session: session)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard active else { return }
        active = false
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.up(e, doc: doc, session: session); return }
        MaskPaintToolHandler.shared.up(e, doc: doc, session: session)
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { doc.maskToolState.hover = e?.point }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(MaskToolOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool)
    }

    /// The layer a stroke of `tool` paints: the active one if it's already the right kind, else a
    /// new one made above the active layer (part of the stroke's History step). Selects it.
    @discardableResult @MainActor static func prepareLayer(for tool: PSTool, doc: DocumentModel) -> UUID? {
        let sponge = tool == .sponge
        if let l = doc.activeLayer, isOwnLayer(l, sponge: sponge) {
            if sponge { doc.targetsMask = true }
            return l.id
        }
        let above = doc.activeLayerID
        var newID: UUID?
        doc.change(label: sponge ? "New Sponge Layer" : "New Dodge & Burn Layer") { d in
            let l = sponge ? makeSponge(in: d) : makeDodgeBurn(in: d)
            newID = DocumentLayerOps.insertNew(l, active: above, in: &d)
        }
        guard let newID else { return nil }
        doc.select([newID])
        doc.targetsMask = sponge
        return newID
    }

    @MainActor static func isOwnLayer(_ l: DocLayer, sponge: Bool) -> Bool {
        if sponge {
            if case .adjustment(.hueSaturation) = l.content, l.name.hasPrefix(spongeName), l.mask != nil { return true }
            return false
        }
        if case .paint = l.content, l.name.hasPrefix(dodgeBurnName), l.blend == .overlay, l.locks.canPaint { return true }
        return false
    }

    static func makeDodgeBurn(in d: PhotonDocument) -> DocLayer {
        var l = DocumentLayerOps.makePixelLayer(in: d)
        l.name = dodgeBurnName
        l.blend = .overlay
        if case .paint(var p) = l.content {
            p.items.append(.fill(PaintFill(color: neutralGrey, area: DocumentSelection.all)))
            l.content = .paint(p)
        }
        return l
    }

    static func makeSponge(in d: PhotonDocument) -> DocLayer {
        var h = HueSaturation()
        h.master.saturation = -100
        var l = DocumentLayerOps.makeAdjustmentLayer(.hueSaturation, in: d)
        l.content = .adjustment(.hueSaturation(h))
        l.name = spongeName
        l.mask = LayerMask(Mask(base: 0))                     // hidden until painted
        return l
    }

    @MainActor static func installOptionsBar() {
        for t in [PSTool.dodge, .burn, .sponge] {
            PSOptionsBar.register(t) { s, d in AnyView(DodgeBurnOptionsBar(session: s, doc: d)) }
        }
    }
}

struct DodgeBurnOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?

    var body: some View {
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it")
        PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
        divider
        PSValueField(title: session.tool == .sponge ? "Flow" : "Exposure", value: $session.brushOpacity, range: 1...100, unit: "%",
                     help: "1…0 set it")
        divider
        Text(hint).foregroundStyle(.secondary).lineLimit(1)
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private var hint: String {
        switch session.tool {
        case .dodge: "Paints white on a 50% grey Overlay layer (\(DodgeBurnToolHandler.dodgeBurnName))  ·  ⌥: Burn"
        case .burn: "Paints black on a 50% grey Overlay layer (\(DodgeBurnToolHandler.dodgeBurnName))  ·  ⌥: Dodge"
        default: "Desaturates through a Hue/Saturation layer's mask (\(DodgeBurnToolHandler.spongeName))  ·  ⌥: restore"
        }
    }
}
