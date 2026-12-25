import Foundation

// Tween…: frames between two frames, with the layers' position, opacity and effects going evenly
// from one to the other.

public struct TweenOptions: Equatable, Sendable {
    public enum With: String, CaseIterable, Sendable {
        case selection, previousFrame, nextFrame, firstFrame
        public var label: String { switch self { case .selection: "Selection"; case .previousFrame: "Previous Frame"; case .nextFrame: "Next Frame"; case .firstFrame: "First Frame" } }
    }
    public var with: With = .selection
    /// Frames to Add, 1…999.
    public var count = 5
    /// Selected Layers; nil = All Layers.
    public var layers: Set<UUID>?
    public var position = true, opacity = true, effects = true
    public init() {}
}

extension FrameAnimation {
    /// What Tween With can be for `ids` (the dialog's menu), the first being its choice.
    public func tweenChoices(_ ids: Set<UUID>) -> [TweenOptions.With] {
        let at = ordered(ids)
        if at.count > 1 { return [.selection] }
        guard frames.count > 1 else { return [] }
        var o: [TweenOptions.With] = []
        if at[0] > 0 { o.append(.previousFrame) }
        if at[0] < frames.count - 1 { o.append(.nextFrame) }
        if at[0] == frames.count - 1, frames.count > 1 { o.append(.firstFrame) }
        return o
    }
}

extension PhotonDocument {
    /// Adds the frames and returns them. With more than two frames selected the ones between the
    /// first and the last are made again instead (Frames to Add doesn't matter then); with only the
    /// first and the last, the new ones go after the last.
    @discardableResult
    public mutating func tween(_ ids: Set<UUID> = [], _ o: TweenOptions = TweenOptions()) throws -> [UUID] {
        guard var a = animation else { throw FrameError.none }
        guard o.position || o.opacity || o.effects else { throw FrameError.nothingToTween }
        let at = a.ordered(ids), last = a.frames.count - 1
        guard last > 0 else { throw FrameError.needsTwo }
        var from = at[0], to = at.last!, insert = to, n = min(max(o.count, 1), 999), remake = false
        if at.count == 1 {
            switch o.with {
            case .previousFrame: guard from > 0 else { throw FrameError.needsTwo }; from -= 1; insert = to
            case .firstFrame: guard from == last else { throw FrameError.needsTwo }; to = 0; insert = last + 1
            case .nextFrame, .selection: guard from < last else { throw FrameError.needsTwo }; to = from + 1; insert = to
            }
        } else if at.count == 2, to - from > 1 {
            guard from == 0, to == last else { throw FrameError.notInARow }
            (from, to) = (last, 0); insert = last + 1
        } else if at.count > 2 {
            guard to - from == at.count - 1 else { throw FrameError.notInARow }
            remake = true; n = at.count - 2
        }
        let x = a.frames[from], y = a.frames[to]
        var made: [FrameAnimation.Frame] = []
        let end = Dictionary(y.layers.map { ($0.id, $0) }, uniquingKeysWith: { p, _ in p })
        for i in 1...n {
            var f = x
            f.id = remake ? a.frames[from + i].id : UUID()
            if remake { f.delay = a.frames[from + i].delay; f.disposal = a.frames[from + i].disposal }
            f.layers = x.layers.map { s in
                guard o.layers?.contains(s.id) != false, let e = end[s.id] else { return s }
                return s.tweened(to: e, Double(i) / Double(n + 1), position: o.position, opacity: o.opacity, effects: o.effects)
            }
            made.append(f)
        }
        if remake { for (i, f) in made.enumerated() { a.frames[from + 1 + i] = f } } else { a.frames.insert(contentsOf: made, at: insert) }
        animation = a
        try selectFrame(a.current)
        return made.map(\.id)
    }
}

enum Tween {
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a == b ? a : a + (b - a) * t }
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a == b ? a : RGB(mix(a.r, b.r, t), mix(a.g, b.g, t), mix(a.b, b.b, t)) }
}

extension LayerTransform {
    /// Evenly on the way to `b`. A warp or distortion only one end has, or of another grid, stays this one's.
    func tweened(to b: LayerTransform, _ t: Double) -> LayerTransform {
        guard self != b else { return self }
        var o = self
        o.x = Tween.mix(x, b.x, t); o.y = Tween.mix(y, b.y, t); o.scaleX = Tween.mix(scaleX, b.scaleX, t); o.scaleY = Tween.mix(scaleY, b.scaleY, t)
        o.rotation = Tween.mix(rotation, b.rotation, t)
        if distortion != b.distortion {
            let none = [Double](repeating: 0, count: 8)
            o.distortion = LayerTransform.validDistortion(zip(distortion ?? none, b.distortion ?? none).map { Tween.mix($0, $1, t) })
        }
        if var w = warp, let v = b.warp, w != v, w.style == v.style, w.vertical == v.vertical, w.points?.count == v.points?.count {
            w.bend = Tween.mix(w.bend, v.bend, t)
            w.horizontalDistortion = Tween.mix(w.horizontalDistortion, v.horizontalDistortion, t); w.verticalDistortion = Tween.mix(w.verticalDistortion, v.verticalDistortion, t)
            if let p = w.points, let q = v.points { w.points = zip(p, q).map { Tween.mix($0, $1, t) } }
            o.warp = w
        }
        return o
    }
}

extension LayerComp.State {
    /// This state on the way to `b`. Hidden counts as Opacity 0, so a layer that shows in only one of
    /// the two fades in or out.
    func tweened(to b: LayerComp.State, _ t: Double, position: Bool, opacity fade: Bool, effects: Bool) -> LayerComp.State {
        var o = self
        if position {
            if let x = transform, let y = b.transform { o.transform = x.tweened(to: y, t) }
            if let x = artboard, let y = b.artboard {
                o.artboard = CGRect(x: Tween.mix(x.minX, y.minX, t), y: Tween.mix(x.minY, y.minY, t), width: Tween.mix(x.width, y.width, t), height: Tween.mix(x.height, y.height, t))
            }
        }
        if fade {
            o.opacity = visible || b.visible ? Tween.mix(visible ? opacity : 0, b.visible ? b.opacity : 0, t) : Tween.mix(opacity, b.opacity, t)
            o.fill = visible && b.visible ? Tween.mix(fill, b.fill, t) : visible ? fill : b.fill
            o.visible = visible || b.visible
            // one that only the other end shows looks as it does there
            if !visible, b.visible { o.blend = b.blend; o.passThrough = b.passThrough; o.blendIf = b.blendIf; o.advancedBlending = b.advancedBlending; if !effects { o.styles = b.styles } }
        }
        if effects { o.styles = fade && visible != b.visible ? (visible ? styles : b.styles) : LayerStyle.tween(styles, b.styles, t) }
        return o
    }
}

extension LayerStyle {
    /// Effects of the same kind go from one to the other in order; one only one side has fades.
    static func tween(_ a: [LayerStyle], _ b: [LayerStyle], _ t: Double) -> [LayerStyle] {
        guard a != b else { return a }
        var left = b, out: [LayerStyle] = []
        for s in a {
            if let i = left.firstIndex(where: { $0.kind == s.kind }) { out.append(s.tweened(to: left.remove(at: i), t)) }
            else { out.append(s.faded(1 - t)) }
        }
        return out + left.map { $0.faded(t) }
    }

    /// The effect with its opacities times `k`.
    func faded(_ k: Double) -> LayerStyle {
        switch self {
        case .dropShadow(var s): s.opacity *= k; return .dropShadow(s)
        case .innerShadow(var s): s.opacity *= k; return .innerShadow(s)
        case .outerGlow(var s): s.opacity *= k; return .outerGlow(s)
        case .innerGlow(var s): s.opacity *= k; return .innerGlow(s)
        case .stroke(var s): s.opacity *= k; return .stroke(s)
        case .colorOverlay(var s): s.opacity *= k; return .colorOverlay(s)
        case .gradientOverlay(var s): s.opacity *= k; return .gradientOverlay(s)
        case .patternOverlay(var s): s.opacity *= k; return .patternOverlay(s)
        case .satin(var s): s.opacity *= k; return .satin(s)
        case .bevel(var s): s.highlightOpacity *= k; s.shadowOpacity *= k; return .bevel(s)
        }
    }

    /// Off counts as none, so an effect switched on at one end fades too.
    private var on: Bool {
        switch self {
        case .dropShadow(let s), .innerShadow(let s): s.enabled
        case .outerGlow(let s), .innerGlow(let s): s.enabled
        case .stroke(let s): s.enabled
        case .colorOverlay(let s): s.enabled
        case .gradientOverlay(let s): s.enabled
        case .patternOverlay(let s): s.enabled
        case .satin(let s): s.enabled
        case .bevel(let s): s.enabled
        }
    }

    func tweened(to b: LayerStyle, _ t: Double) -> LayerStyle {
        guard self != b else { return self }
        guard on, b.on else { return on ? faded(1 - t) : b.on ? b.faded(t) : self }
        func shadow(_ x: StyleShadow, _ y: StyleShadow) -> StyleShadow {
            var o = x
            o.color = Tween.mix(x.color, y.color, t); o.opacity = Tween.mix(x.opacity, y.opacity, t); o.angle = Tween.mix(x.angle, y.angle, t)
            o.distance = Tween.mix(x.distance, y.distance, t); o.spread = Tween.mix(x.spread, y.spread, t); o.size = Tween.mix(x.size, y.size, t); o.noise = Tween.mix(x.noise, y.noise, t)
            return o
        }
        func glow(_ x: StyleGlow, _ y: StyleGlow) -> StyleGlow {
            var o = x
            o.color = Tween.mix(x.color, y.color, t); o.opacity = Tween.mix(x.opacity, y.opacity, t); o.spread = Tween.mix(x.spread, y.spread, t)
            o.size = Tween.mix(x.size, y.size, t); o.range = Tween.mix(x.range, y.range, t); o.noise = Tween.mix(x.noise, y.noise, t)
            if let p = x.gradient, let q = y.gradient { o.gradient = p.tweened(to: q, t) }
            return o
        }
        switch (self, b) {
        case (.dropShadow(let x), .dropShadow(let y)): return .dropShadow(shadow(x, y))
        case (.innerShadow(let x), .innerShadow(let y)): return .innerShadow(shadow(x, y))
        case (.outerGlow(let x), .outerGlow(let y)): return .outerGlow(glow(x, y))
        case (.innerGlow(let x), .innerGlow(let y)): return .innerGlow(glow(x, y))
        case (.stroke(let x), .stroke(let y)):
            var o = x
            o.width = Tween.mix(x.width, y.width, t); o.color = Tween.mix(x.color, y.color, t); o.opacity = Tween.mix(x.opacity, y.opacity, t)
            if let p = x.gradient, let q = y.gradient { o.gradient = p.tweened(to: q, t) }
            return .stroke(o)
        case (.colorOverlay(let x), .colorOverlay(let y)):
            var o = x
            o.color = Tween.mix(x.color, y.color, t); o.opacity = Tween.mix(x.opacity, y.opacity, t)
            return .colorOverlay(o)
        case (.gradientOverlay(let x), .gradientOverlay(let y)):
            var o = x
            o.opacity = Tween.mix(x.opacity, y.opacity, t); o.gradient = x.gradient.tweened(to: y.gradient, t)
            return .gradientOverlay(o)
        case (.patternOverlay(let x), .patternOverlay(let y)):
            var o = x
            o.opacity = Tween.mix(x.opacity, y.opacity, t); o.pattern.scale = Tween.mix(x.pattern.scale, y.pattern.scale, t); o.pattern.angle = Tween.mix(x.pattern.angle, y.pattern.angle, t)
            o.pattern.offsetX = Tween.mix(x.pattern.offsetX, y.pattern.offsetX, t); o.pattern.offsetY = Tween.mix(x.pattern.offsetY, y.pattern.offsetY, t)
            return .patternOverlay(o)
        case (.satin(let x), .satin(let y)):
            var o = x
            o.color = Tween.mix(x.color, y.color, t); o.opacity = Tween.mix(x.opacity, y.opacity, t); o.angle = Tween.mix(x.angle, y.angle, t)
            o.distance = Tween.mix(x.distance, y.distance, t); o.size = Tween.mix(x.size, y.size, t)
            return .satin(o)
        case (.bevel(let x), .bevel(let y)):
            var o = x
            o.depth = Tween.mix(x.depth, y.depth, t); o.size = Tween.mix(x.size, y.size, t); o.soften = Tween.mix(x.soften, y.soften, t)
            o.angle = Tween.mix(x.angle, y.angle, t); o.altitude = Tween.mix(x.altitude, y.altitude, t)
            o.highlightColor = Tween.mix(x.highlightColor, y.highlightColor, t); o.highlightOpacity = Tween.mix(x.highlightOpacity, y.highlightOpacity, t)
            o.shadowColor = Tween.mix(x.shadowColor, y.shadowColor, t); o.shadowOpacity = Tween.mix(x.shadowOpacity, y.shadowOpacity, t)
            o.contourRange = Tween.mix(x.contourRange, y.contourRange, t); o.textureDepth = Tween.mix(x.textureDepth, y.textureDepth, t)
            return .bevel(o)
        default: return self
        }
    }
}

extension GradientFill {
    func tweened(to b: GradientFill, _ t: Double) -> GradientFill {
        guard self != b else { return self }
        var o = self
        o.angle = Tween.mix(angle, b.angle, t); o.scale = Tween.mix(scale, b.scale, t)
        if stops.count == b.stops.count {
            o.stops = zip(stops, b.stops).map { GradientStop(Tween.mix($0.location, $1.location, t), Tween.mix($0.color, $1.color, t)) }
        }
        if opacities.count == b.opacities.count { o.opacities = zip(opacities, b.opacities).map { Tween.mix($0, $1, t) } }
        if opacityStops.count == b.opacityStops.count {
            o.opacityStops = zip(opacityStops, b.opacityStops).map { GradientOpacityStop(Tween.mix($0.location, $1.location, t), Tween.mix($0.opacity, $1.opacity, t), midpoint: Tween.mix($0.midpoint, $1.midpoint, t)) }
        }
        return o
    }
}
