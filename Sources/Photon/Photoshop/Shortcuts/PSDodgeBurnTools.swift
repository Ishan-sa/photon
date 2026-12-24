import AppKit
import PhotonCore
import SwiftUI

/// Dodge, Burn and Sponge (O, ⇧O cycles), done the non-destructive way Photoshop users do them:
/// Dodge and Burn paint white / black onto a "Dodge & Burn" layer (50% grey in Overlay mode, which
/// changes nothing until painted) above the active layer; Sponge paints the mask of a "Sponge"
/// Hue/Saturation layer (Saturation −100, hidden everywhere until painted). ⌥ swaps Dodge ↔ Burn
/// and makes Sponge take the effect back. Exposure is the brush Opacity (1…0 set it).
/// On an alpha channel or a targeted layer mask Dodge and Burn change its own greys, in the Range picked (DodgeBurn.stroke).
final class DodgeBurnToolHandler: CanvasToolHandler {
    static let shared = DodgeBurnToolHandler()

    static let dodgeBurnName = DodgeBurn.name
    static let spongeName = DodgeBurn.spongeName

    private var active = false
    /// The stroke is on alpha channels: the brush does it, changing their greys.
    private var onChannel = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard !doc.quickMask else { QuickMaskPainter.shared.down(e, doc: doc, session: session); active = true; return }
        let tool = session.tool
        let flip = e.modifiers.contains(.option)
        onChannel = !doc.greyTargets.isEmpty && tool != .sponge
        if onChannel, doc.maskIsLocked(for: tool) { return }
        if onChannel {
            PaintToolHandler.shared.beginTone(e, dodge: (tool == .dodge) != flip, range: PaintSettings.shared.toneRange, doc: doc, session: session)
            active = true
            return
        }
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
        if onChannel { PaintToolHandler.shared.drag(e, doc: doc, session: session); return }
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.drag(e, doc: doc, session: session); return }
        MaskPaintToolHandler.shared.drag(e, doc: doc, session: session)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard active else { return }
        active = false
        if onChannel { PaintToolHandler.shared.up(e, doc: doc, session: session); return }
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.up(e, doc: doc, session: session); return }
        MaskPaintToolHandler.shared.up(e, doc: doc, session: session)
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { doc.brushSpot.point = e?.point }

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
        if let l = doc.activeLayer, DodgeBurn.isOwnLayer(l, sponge: sponge) {
            if sponge { doc.targetsMask = true }
            return l.id
        }
        let above = doc.activeLayerID
        var newID: UUID?
        doc.change(label: sponge ? "New Sponge Layer" : "New Dodge & Burn Layer") { d in
            newID = DocumentLayerOps.insertNew(DodgeBurn.makeLayer(sponge: sponge, in: d), active: above, in: &d)
        }
        guard let newID else { return nil }
        doc.select([newID])
        doc.targetsMask = sponge
        return newID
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
    @Bindable private var paint = PaintSettings.shared

    private var onChannel: Bool { doc?.greyTargets.isEmpty == false && session.tool != .sponge }

    var body: some View {
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp())
        PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
        divider
        PSValueField(title: session.tool == .sponge ? "Flow" : "Exposure", value: $session.brushOpacity, range: 1...100, unit: "%",
                     help: "1…0 set it")
        divider
        if onChannel {
            Text("Range:").foregroundStyle(.secondary).fixedSize()
            Picker("", selection: $paint.toneRange) { ForEach(DodgeBurn.Range.allCases, id: \.self) { Text($0.label).tag($0) } }
                .labelsHidden().fixedSize().accessibilityLabel("Range")
                .help("The greys to change most")
            divider
        }
        Text(hint).foregroundStyle(.secondary).lineLimit(1)
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private var hint: String {
        if onChannel { return PaintTarget.hint(session.tool, doc: doc) + "  ·  ⌥: \(session.tool == .dodge ? "Burn" : "Dodge")" }
        return switch session.tool {
        case .dodge: "Paints white on a 50% grey Overlay layer (\(DodgeBurnToolHandler.dodgeBurnName))  ·  ⌥: Burn"
        case .burn: "Paints black on a 50% grey Overlay layer (\(DodgeBurnToolHandler.dodgeBurnName))  ·  ⌥: Dodge"
        default: "Desaturates through a Hue/Saturation layer's mask (\(DodgeBurnToolHandler.spongeName))  ·  ⌥: restore"
        }
    }
}
