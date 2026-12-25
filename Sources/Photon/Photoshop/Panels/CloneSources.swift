import AppKit
import CoreImage
import Observation
import PhotonCore
import SwiftUI

// What the Clone Stamp and Healing Brush copy from (Window ▸ Clone Source): five sources, each a point in an
// open document with its own offset, scale, angle and flips.

@MainActor @Observable final class CloneSources {
    static let shared = CloneSources()

    struct Slot {
        /// The document it is in, and what the panel calls it.
        var doc: UUID?
        var name = ""
        /// Canvas px of that document.
        var point: CGPoint?
        /// Where the point is copied to: set by the first stroke, kept while Aligned is on.
        var target: CGPoint?
        var turn = CloneTurn()

        /// How far the copy is from the source.
        var offset: CGPoint? {
            guard let p = point, let t = target else { return nil }
            return CGPoint(x: t.x - p.x, y: t.y - p.y)
        }
    }

    var slots = [Slot](repeating: Slot(), count: 5)
    var current = 0
    var slot: Slot { get { slots[current] } set { slots[current] = newValue } }
    /// The options bar's Aligned.
    var aligned = true
    /// W and H go together.
    var linked = true

    // Show Overlay
    var showsOverlay = true
    var opacity = 1.0
    var clipped = true
    var autoHide = false
    var invert = false
    var blend = CloneOverlay.Blend.normal
    /// A stroke is being painted (Auto-Hide).
    var painting = false
    /// Another document's picture is being read.
    private(set) var reading = false

    // MARK: Setting

    /// ⌥-click.
    func set(_ p: CGPoint, in doc: DocumentModel) {
        slot.doc = doc.id
        slot.name = [doc.title, doc.activeLayer?.name].compactMap { $0 }.joined(separator: ": ")
        slot.point = p
        slot.target = nil
    }

    func document(_ s: Slot) -> DocumentModel? { DocumentSession.shared.documents.first { $0.id == s.doc } }

    /// Where the point under the brush is copied from, for a stroke that starts at `p`.
    func target(for p: CGPoint) -> CGPoint { aligned ? slot.target ?? p : p }

    /// Offset X and Y typed in the panel.
    func setOffset(x: Double? = nil, y: Double? = nil) {
        guard let p = slot.point else { return }
        let o = slot.offset ?? .zero
        slot.target = CGPoint(x: p.x + CGFloat(x ?? Double(o.x)), y: p.y + CGFloat(y ?? Double(o.y)))
    }

    /// ⌥⇧-arrows: the source moves under the brush.
    func nudge(_ dx: Double, _ dy: Double) {
        guard let p = slot.point else { return }
        slot.point = CGPoint(x: p.x + CGFloat(dx), y: p.y + CGFloat(dy))
    }

    /// W or H in percent; the other keeps up while they are linked. The flips stay.
    func scale(w: Double? = nil, h: Double? = nil) {
        func put(_ v: Double, _ old: Double) -> Double {
            let s = min(max(abs(v) / 100, CloneTurn.scales.lowerBound), CloneTurn.scales.upperBound)
            return old < 0 ? -s : s
        }
        if let w { slot.turn.scaleX = put(w, slot.turn.scaleX); if linked { slot.turn.scaleY = put(w, slot.turn.scaleY) } }
        if let h { slot.turn.scaleY = put(h, slot.turn.scaleY); if linked { slot.turn.scaleX = put(h, slot.turn.scaleX) } }
    }

    /// Bigger or smaller, W and H in proportion.
    func scale(by d: Double) {
        let x = abs(slot.turn.scaleX), y = abs(slot.turn.scaleY), r = CloneTurn.scales
        let k = min(max((x + d) / x, r.lowerBound / min(x, y)), r.upperBound / max(x, y))
        slot.turn.scaleX *= k; slot.turn.scaleY *= k
    }

    func rotate(to a: Double) {
        var v = a.truncatingRemainder(dividingBy: 360)
        if v > 180 { v -= 360 } else if v < -180 { v += 360 }
        slot.turn.angle = v
    }

    /// The canvas changed (cropped, resized, turned): the points stay on what they were on.
    func map(_ doc: DocumentModel, _ f: (CGPoint) -> CGPoint) {
        for i in slots.indices where slots[i].doc == doc.id {
            slots[i].point = slots[i].point.map(f)
            slots[i].target = slots[i].target.map(f)
        }
    }

    /// A closed document's sources go with it.
    func forget(_ doc: DocumentModel) {
        for i in slots.indices where slots[i].doc == doc.id { slots[i] = Slot() }
        copies = copies.filter { $0.key.source != doc.id && $0.key.into != doc.id }
    }

    // MARK: Another document's picture

    private struct Key: Hashable { var source: UUID; var revision: Int; var into: UUID; var format: DocPixelFormat }
    @ObservationIgnored private var copies: [Key: String] = [:]
    @ObservationIgnored private var asked: Key?

    /// The source's picture kept in `doc`'s package, once it has been read. nil: not yet (it is being read).
    private func asset(of source: DocumentModel, in doc: DocumentModel) -> String? {
        let key = Key(source: source.id, revision: source.revision, into: doc.id, format: doc.document.canvas.pixelFormat)
        if let c = copies[key] { return c }
        guard asked != key else { return nil }
        asked = key
        reading = true
        let d = source.document, r = source.renderer, package = doc.package
        Task {
            let made = await Task.detached(priority: .userInitiated) { () -> String? in
                guard let cg = DocumentPixels.cgImage(r.render(d, scale: 1), key.format) else { return nil }
                return try? package.addAsset(image: cg, format: key.format)
            }.value
            if let made {
                copies = copies.filter { $0.key.source != key.source || $0.key.into != key.into }
                copies[key] = made
            }
            if asked == key { asked = nil; reading = false }
        }
        return nil
    }

    /// Before the first stroke: another document's picture is read as soon as the brush is over the canvas.
    func prepare(for doc: DocumentModel) {
        guard slot.point != nil, let s = document(slot), s !== doc else { return }
        _ = asset(of: s, in: doc)
    }

    enum Start { case ready(dx: Double, dy: Double, from: CloneMap?), noSource, reading }

    /// What a stroke that starts at `p` (canvas px) keeps about its source; from here on Aligned strokes follow it.
    func start(at p: CGPoint, in doc: DocumentModel) -> Start {
        guard let source = slot.point, let from = document(slot) else { return .noSource }
        var image: (asset: String, size: CGSize)?
        if from !== doc {
            guard let a = asset(of: from, in: doc) else { return .reading }
            image = (a, from.canvasSize)
        }
        let t = target(for: p), c = doc.canvasSize
        slot.target = t
        let q = p.applying(slot.turn.map(source: source, target: t))
        return .ready(dx: image == nil ? Double((q.x - p.x) / c.width) : 0, dy: image == nil ? Double((q.y - p.y) / c.height) : 0,
                      from: slot.turn.stored(source: source, target: t, canvas: c, from: image))
    }
}

/// The source over the picture: what the brush would copy, where it would go.
struct CloneOverlayView: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping
    @State private var source: CGImage?
    @State private var base: CGImage?

    private struct Key: Equatable { var source: UUID?; var revision: Int; var own: Int; var layer: UUID?; var scale: CGFloat; var blend: Bool }
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])

    private var st: CloneSources { .shared }
    private var isOn: Bool {
        st.slot.point != nil && (PSCursorState.shared.optionShift || (st.showsOverlay && !(st.autoHide && st.painting)))
    }
    /// Pictures are kept at about the screen's resolution, in powers of two so zooming doesn't read them again.
    private func scale(_ size: CGSize) -> CGFloat {
        min(1, pow(2, ceil(log2(max(min(mapping.scale * PSView.backing, 2048 / max(size.width, size.height, 1)), 1e-3)))))
    }

    var body: some View {
        ZStack {
            if isOn, let from = st.document(st.slot), let made = picture(from) {
                Image(decorative: made.image, scale: 1).resizable().interpolation(.medium)
                    .frame(width: made.area.width * mapping.scale, height: made.area.height * mapping.scale)
                    .mask { if st.clipped { tip } else { Rectangle() } }
                    .opacity(st.opacity)
                    .rotationEffect(.radians(mapping.rotation)).scaleEffect(x: mapping.flipped ? -1 : 1, y: 1)
                    .position(mapping.toView(CGPoint(x: made.area.midX, y: made.area.midY)))
            }
        }
        .allowsHitTesting(false)
        .task(id: key) { await read() }
    }

    private var key: Key? {
        guard isOn, let from = st.document(st.slot) else { return nil }
        return Key(source: from.id, revision: from.revision, own: doc.revision, layer: from === doc ? doc.activeLayerID : nil, scale: scale(from.canvasSize), blend: st.blend != .normal)
    }

    /// The brush: hard to its hardness, then soft to the edge.
    private var tip: some View {
        GeometryReader { g in
            Circle().fill(RadialGradient(stops: [.init(color: .white, location: min(session.brushHardness / 100, 0.98)), .init(color: .clear, location: 1)],
                                         center: .center, startRadius: 0, endRadius: max(g.size.width, 1) / 2))
        }
    }

    private func picture(_ from: DocumentModel) -> (image: CGImage, area: CGRect)? {
        guard let source, let p = st.slot.point, let h = doc.brushSpot.point ?? (st.clipped ? nil : st.slot.target) else { return nil }
        let c = doc.canvasSize, whole = CGRect(origin: .zero, size: c)
        let area: CGRect
        if st.clipped {
            // the whole tip, also where it is past the edge: the mask stays round
            let r = CGFloat(session.brushSize) / 2
            area = CGRect(x: h.x - r, y: h.y - r, width: 2 * r, height: 2 * r)
        } else {
            area = whole
        }
        // at most a screenful of pixels
        let s = min(mapping.scale * PSView.backing, 1400 / max(area.width, area.height, 1))
        let map = st.slot.turn.full(source: p, target: st.target(for: h), canvas: c, from: from === doc ? nil : ("source", from.canvasSize))
        guard let ci = CloneOverlay.picture(source: CIImage(cgImage: source), base: CIImage(cgImage: base ?? source), map: map, canvas: c, area: area.intersection(whole),
                                            scale: s, blend: base == nil ? .normal : st.blend, invert: st.invert) else { return nil }
        let H = (c.height * s)
        let box = CGRect(x: (area.minX * s).rounded(), y: (H - area.maxY * s).rounded(), width: max((area.width * s).rounded(), 1), height: max((area.height * s).rounded(), 1))
        guard let cg = Self.context.createCGImage(ci, from: box, format: .RGBA8, colorSpace: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        return (cg, area)
    }

    private func read() async {
        guard let k = key, let from = st.document(st.slot) else { source = nil; base = nil; return }
        if source != nil { try? await Task.sleep(for: .milliseconds(120)) }
        guard !Task.isCancelled else { return }
        let d = from.document, r = from.renderer, own = doc.document, mine = doc.renderer, same = from === doc, mineScale = scale(doc.canvasSize)
        // in the document itself a stroke copies what is up to its own layer (`retouchTarget`)
        let reads = same ? RetouchTools.removeReads(active: doc.activeLayerID, in: d) : nil
        let made = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
            let s = r.cgImage(reads.map { r.render(d, layers: $0, scale: k.scale) } ?? r.render(d, scale: k.scale), colorSpace: d.canvas.colorSpace)
            return (s, !k.blend ? nil : mine.cgImage(mine.render(own, scale: mineScale), colorSpace: own.canvas.colorSpace))
        }.value
        if !Task.isCancelled { (source, base) = made }
    }
}

/// ⌥⇧ with the Clone Stamp or Healing Brush: arrows move the source, [ and ] scale it, < and > turn it.
@MainActor enum CloneSourceKeys {
    static func handle(_ e: NSEvent, down: Bool, session: DocumentSession) -> Bool {
        guard session.tool == .cloneStamp || session.tool == .healing, session.active != nil,
              e.modifierFlags.intersection([.command, .option, .control, .shift]) == [.option, .shift] else { return false }
        let st = CloneSources.shared
        let act: () -> Void
        switch e.keyCode {
        case 123: act = { st.nudge(-1, 0) }
        case 124: act = { st.nudge(1, 0) }
        case 125: act = { st.nudge(0, 1) }
        case 126: act = { st.nudge(0, -1) }
        case 33: act = { st.scale(by: -0.01) }                                     // [
        case 30: act = { st.scale(by: 0.01) }                                      // ]
        case 43: act = { st.rotate(to: st.slot.turn.angle - 1) }                   // <
        case 47: act = { st.rotate(to: st.slot.turn.angle + 1) }                   // >
        default: return false
        }
        if down { act() }
        return true
    }
}
