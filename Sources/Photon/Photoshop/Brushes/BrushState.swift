import AppKit
import PhotonCore
import SwiftUI

// The brush in hand (Window ▸ Brush Settings), shared by every tool that paints with one, and the
// stroke being painted with it. Size and hardness stay the session's and spacing and smoothing
// PaintSettings', where the options bars and the keys have them; this holds the rest. A brush with
// nothing but those paints as it always did (no BrushMark).

/// The sections of Brush Settings, each with its lock.
enum BrushSection: String, CaseIterable, Identifiable {
    case tip, shape, scatter, texture, dual, color, transfer, pose, noise, wetEdges, buildUp, smoothing, protectTexture
    var id: String { rawValue }
    var label: String {
        switch self {
        case .tip: "Brush Tip Shape"
        case .shape: "Shape Dynamics"
        case .scatter: "Scattering"
        case .texture: "Texture"
        case .dual: "Dual Brush"
        case .color: "Color Dynamics"
        case .transfer: "Transfer"
        case .pose: "Brush Pose"
        case .noise: "Noise"
        case .wetEdges: "Wet Edges"
        case .buildUp: "Build-up"
        case .smoothing: "Smoothing"
        case .protectTexture: "Protect Texture"
        }
    }
    /// These have a page of their own; the rest are just on or off.
    var hasPage: Bool { ![.noise, .wetEdges, .buildUp, .smoothing, .protectTexture].contains(self) }
}

@MainActor @Observable final class Brushes {
    static let shared = Brushes()

    /// Everything but the size, the hardness and the spacing (see `settings`). Its own diameter is what a dual
    /// brush's size is measured against.
    private(set) var held = BrushSettings(tip: BrushTip(diameter: 60, spacing: 0.1))
    var locked: Set<BrushSection> = []
    /// The preset picked last, and what it was, to tell when it has been changed.
    private(set) var picked: BrushPreset?

    private var session: DocumentSession { .shared }
    private var paint: PaintSettings { .shared }

    /// The brush as it is now.
    var settings: BrushSettings {
        get {
            var s = held.sized(session.brushSize)
            s.tip.hardness = session.brushHardness / 100
            if s.tip.spacing != nil { s.tip.spacing = min(max(paint.spacing / 100, 0.01), 10) }
            return s
        }
        set {
            held = newValue
            if session.brushSize != newValue.tip.diameter { session.brushSize = min(max(newValue.tip.diameter, 1), 5000) }
            if newValue.tip.sample == nil { session.brushHardness = (newValue.tip.hardness * 100).rounded() }
            if let s = newValue.tip.spacing { paint.spacing = (s * 100).rounded() }
        }
    }

    /// Picks a preset: what is locked stays, and Protect Texture keeps the pattern.
    func choose(_ p: BrushPreset, remember: Bool = true) {
        let old = settings
        var s = p.keepsSize ? p.brush : p.brush.sized(session.brushSize)
        for l in locked {
            switch l {
            case .tip: s.tip = old.tip
            case .shape: s.shape = old.shape
            case .scatter: s.scatter = old.scatter
            case .texture: s.texture = old.texture
            case .dual: s.dual = old.dual
            case .color: s.color = old.color
            case .transfer: s.transfer = old.transfer
            case .pose: s.pose = old.pose
            case .noise: s.noise = old.noise
            case .wetEdges: s.wetEdges = old.wetEdges
            case .buildUp: s.buildUp = old.buildUp
            case .smoothing: s.smoothing = old.smoothing
            case .protectTexture: s.protectTexture = old.protectTexture
            }
        }
        if old.protectTexture, let t = old.texture, s.texture != nil, !locked.contains(.texture) { s.texture?.pattern = t.pattern }
        if old.protectTexture { s.protectTexture = true }
        settings = s
        if let t = p.tool {
            if let v = t.opacity { session.brushOpacity = (v * 100).rounded() }
            if let v = t.flow { session.brushFlow = (v * 100).rounded() }
            if let m = t.mode { paint.brushMode = m == .normal ? .normal : .blend(m) }
        }
        if let c = p.color { session.foreground = c }
        picked = p
        if remember { BrushLibrary.shared.used(p); BrushShelf.shared.reload() }
    }

    // MARK: Sections

    /// What the unticked sections had, for when they're ticked again.
    @ObservationIgnored private var parked = BrushSettings()

    func isOn(_ s: BrushSection) -> Bool {
        switch s {
        case .tip: true
        case .shape: held.shape != nil
        case .scatter: held.scatter != nil
        case .texture: held.texture != nil
        case .dual: held.dual != nil
        case .color: held.color != nil
        case .transfer: held.transfer != nil
        case .pose: held.pose != nil
        case .noise: held.noise
        case .wetEdges: held.wetEdges
        case .buildUp: held.buildUp
        case .smoothing: held.smoothing
        case .protectTexture: held.protectTexture
        }
    }

    /// Ticks or unticks a section.
    func set(_ s: BrushSection, _ on: Bool) {
        guard on != isOn(s) else { return }
        func flip<T>(_ k: WritableKeyPath<BrushSettings, T?>, _ first: @autoclosure () -> T) {
            if on { held[keyPath: k] = parked[keyPath: k] ?? first() } else { parked[keyPath: k] = held[keyPath: k]; held[keyPath: k] = nil }
        }
        switch s {
        case .tip: break
        case .shape: flip(\.shape, ShapeDynamics())
        case .scatter: flip(\.scatter, BrushScatter(1, bothAxes: true))
        case .texture: flip(\.texture, BrushTexture(PatternFill(.noise)))
        case .dual:
            var d = DualBrush(BrushTip(diameter: session.brushSize, spacing: 0.25, sample: BuiltInBrushTip.grit.image.id))
            d.count = 1
            flip(\.dual, d)
            let size = held.tip.diameter
            if on, held.dual?.tip.sample == d.tip.sample { held.dual?.tip.diameter = size }
        case .color: flip(\.color, ColorDynamics())
        case .transfer:
            var t = BrushTransfer(); t.opacity.control = .penPressure
            flip(\.transfer, t)
        case .pose: flip(\.pose, BrushPose())
        case .noise: held.noise = on
        case .wetEdges: held.wetEdges = on
        case .buildUp: held.buildUp = on
        case .smoothing: held.smoothing = on
        case .protectTexture: held.protectTexture = on
        }
    }

    /// Clear Brush Controls: every section off but the tip.
    func clearControls() { for s in BrushSection.allCases where !locked.contains(s) && s != .smoothing { set(s, false) } }

    /// The preset picked last is still what's in hand.
    var isPicked: Bool {
        guard let p = picked else { return false }
        var a = settings, b = p.brush.sized(session.brushSize)
        if a.tip.sample != nil { a.tip.hardness = b.tip.hardness }
        a.tip.hardness = (a.tip.hardness * 100).rounded(); b.tip.hardness = (b.tip.hardness * 100).rounded()
        a.tip.spacing = a.tip.spacing.map { ($0 * 100).rounded() }; b.tip.spacing = b.tip.spacing.map { ($0 * 100).rounded() }
        return a == b
    }

    /// Back to a plain round brush of the size and hardness it has.
    func reset() { held = BrushSettings(tip: BrushTip(diameter: session.brushSize, spacing: 0.1)); picked = nil }

    /// Is there anything in it a tool that only knows round brushes leaves out?
    var isPlain: Bool { held.isPlain }

    /// The tools that paint with the whole brush.
    static let tools: Set<PSTool> = [.brush, .pencil, .eraser, .mixerBrush, .cloneStamp, .historyBrush, .blur, .sharpen, .smudge, .dodge, .burn, .sponge]

    /// What `tool` paints a stroke with; nil: a plain round brush, which strokes know how to draw by themselves.
    func mark(for tool: PSTool, _ session: DocumentSession, doc: DocumentModel) -> BrushMark? {
        guard Self.tools.contains(tool), !held.isPlain else { return nil }
        var s = settings
        let mode: PaintOps.EraserMode? = tool == .eraser ? paint.eraserMode : nil
        if mode == .block { return nil }
        if tool == .pencil || mode == .pencil { s.tip.hardness = 1; s.wetEdges = false; s.buildUp = false; s.noise = false }
        if tool != .brush, tool != .pencil { s.color = nil }                         // nothing to colour
        if tool == .mixerBrush || tool == .smudge { s.wetEdges = false; s.texture = nil; s.dual = nil; s.buildUp = false }
        // the options bar's pressure buttons go over what the brush says
        if paint.pressureSize { if s.shape == nil { s.shape = ShapeDynamics() }; s.shape?.size.control = .penPressure }
        if paint.pressureOpacity || paint.pressureFlow {
            if s.transfer == nil { s.transfer = BrushTransfer() }
            if paint.pressureOpacity { s.transfer?.opacity.control = .penPressure }
            if paint.pressureFlow { s.transfer?.flow.control = .penPressure }
        }
        return BrushMark(doc.package.embed(s), background: s.color == nil ? nil : session.background)
    }

    /// Smoothing now, % (the panel's Smoothing off: none).
    var smoothing: Double { held.smoothing ? paint.smoothing : 0 }
}

/// The stroke being painted: its brush, and the pen at each of its points. One at a time, whichever
/// tool has it; the tools ask it for what goes in the stroke.
@MainActor final class LiveBrush {
    static let shared = LiveBrush()
    private(set) var mark: BrushMark?
    private(set) var pens: [PenPoint] = []
    private var hasPressure = false
    private var timer: Timer?
    /// How often Build-up lays another dab while the pointer rests, a second.
    static let rate = 20.0

    /// A stroke starts, with `points` points at the event. `rest`: called again and again while the pointer
    /// is down, for Build-up; it adds the last point again.
    func begin(_ e: CanvasEvent, points: Int, doc: DocumentModel, session: DocumentSession, rest: (@MainActor () -> Void)? = nil) {
        end()
        mark = Brushes.shared.mark(for: session.tool, session, doc: doc)
        guard mark != nil else { return }
        pens = Array(repeating: e.pen, count: points)
        hasPressure = e.pressure < 0.999
        if mark?.settings.buildUp == true, let rest {
            let t = Timer(timeInterval: 1 / Self.rate, repeats: true) { _ in MainActor.assumeIsolated { rest() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// `n` more points came of the pointer getting to the event.
    func add(_ n: Int, _ e: CanvasEvent) { add(n, e.pen) }
    private func add(_ n: Int, _ to: PenPoint) {
        guard mark != nil, n > 0 else { return }
        let from = pens.last ?? to
        for i in 1...n { pens.append(from.to(to, Double(i) / Double(n))) }
        if to.pressure < 0.999 { hasPressure = true }
    }
    /// The same with the pen as it was.
    func rest(_ n: Int = 1) { if let p = pens.last { add(n, p) } }

    /// What the pen did, for the stroke; with its pressure where the stroke has nowhere else for it.
    func track(pressure: Bool) -> PenTrack? {
        guard mark != nil else { return nil }
        var t = PenTrack()
        if pressure, hasPressure { t.pressure = pens.map(\.pressure) }
        if pens.contains(where: { $0.tiltX != 0 || $0.tiltY != 0 }) { t.tiltX = pens.map(\.tiltX); t.tiltY = pens.map(\.tiltY) }
        if pens.contains(where: { $0.rotation != 0 }) { t.rotation = pens.map(\.rotation) }
        if pens.contains(where: { $0.wheel < 1 }) { t.wheel = pens.map(\.wheel) }
        return t.isEmpty ? nil : t
    }

    /// Puts the brush in a stroke.
    func dress(_ s: inout BrushStroke, pressure: Bool = true) {
        guard let mark else { return }
        s.brush = mark
        s.pen = track(pressure: pressure)
    }

    func end() {
        timer?.invalidate(); timer = nil
        mark = nil; pens = []; hasPressure = false
    }
}

/// The library as the panels show it, read again when anything changes it.
@MainActor @Observable final class BrushShelf {
    static let shared = BrushShelf()
    private(set) var sheet = BrushLibrary.shared.sheet
    private(set) var recent = BrushLibrary.shared.recent

    func reload() { sheet = BrushLibrary.shared.sheet; recent = BrushLibrary.shared.recent }

    /// Changes the library; what went wrong is said.
    @discardableResult
    func change(_ body: (inout BrushSheet) throws -> Void) -> Bool {
        do { try BrushLibrary.shared.change(body) } catch { DocumentSession.shared.alert = error.localizedDescription; return false }
        reload()
        return true
    }
}
