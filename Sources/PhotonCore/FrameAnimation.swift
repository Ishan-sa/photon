import CoreGraphics
import Foundation

// Photoshop's frame animation (Window ▸ Timeline ▸ Create Frame Animation). A frame is the
// document's layers in one state: which show, where they are, their opacity, blending and styles
// (the same things a layer comp keeps). The pixels, text and masks are the document's own, so an
// edit to them is in every frame. The document's layers always show the current frame: changing
// them changes that frame (`followFrames`, called with every edit). Shared by the app and
// photon-cli (`doc timeline`). Tweening is in FrameTween.swift, the files in WebAnimation.swift.

public struct FrameAnimation: Codable, Equatable, Sendable {
    /// What happens to a frame before the next one is drawn.
    public enum Disposal: String, Codable, CaseIterable, Sendable {
        case automatic, doNotDispose, dispose
        public var label: String { switch self { case .automatic: "Automatic"; case .doNotDispose: "Do Not Dispose"; case .dispose: "Dispose" } }
        public init(from d: Decoder) throws { self = Disposal(rawValue: (try? d.singleValueContainer().decode(String.self)) ?? "") ?? .automatic }
    }

    public struct Frame: Codable, Equatable, Sendable, Identifiable {
        public var id = UUID()
        /// How long it shows, seconds; 0 = No delay.
        public var delay = 0.0
        public var disposal = Disposal.automatic
        public var layers: [LayerComp.State]
        public init(delay: Double = 0, disposal: Disposal = .automatic, layers: [LayerComp.State]) { self.delay = delay; self.disposal = disposal; self.layers = layers }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
            delay = FrameAnimation.valid(delay: (try? c.decodeIfPresent(Double.self, forKey: .delay)) ?? 0)
            disposal = (try? c.decodeIfPresent(Disposal.self, forKey: .disposal)) ?? .automatic
            layers = (try? c.decodeIfPresent(LossyArray<LayerComp.State>.self, forKey: .layers))?.values ?? []
        }
        public subscript(_ id: UUID) -> LayerComp.State? { layers.first { $0.id == id } }
    }

    public var frames: [Frame]
    /// The frame the document shows.
    public var current: UUID
    /// Looping: how many times it plays, 0 = Forever.
    public var loops = 1
    /// Propagate Frame 1: a change made in the first frame is made in the others too.
    public var propagateFrame1 = true
    /// New Layers Visible in All Frames.
    public var newLayersInAllFrames = true
    /// Create New Layer for Each New Frame.
    public var newLayerPerFrame = false
    /// Optimize Animation…: Bounding Box, Redundant Pixel Removal.
    public var boundingBox = true
    public var redundantPixels = true

    public init(frames: [Frame], current: UUID) { self.frames = frames; self.current = current }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        frames = (try? c.decodeIfPresent(LossyArray<Frame>.self, forKey: .frames))?.values ?? []
        guard let first = frames.first else { throw DecodingError.dataCorruptedError(forKey: .frames, in: c, debugDescription: "an animation without frames") }
        let now = get(.current, first.id)
        current = frames.contains { $0.id == now } ? now : first.id
        loops = min(max(get(.loops, 1), 0), 9999)
        propagateFrame1 = get(.propagateFrame1, true); newLayersInAllFrames = get(.newLayersInAllFrames, true); newLayerPerFrame = get(.newLayerPerFrame, false)
        boundingBox = get(.boundingBox, true); redundantPixels = get(.redundantPixels, true)
    }

    /// 0…240 seconds, in hundredths (what a GIF keeps).
    public static func valid(delay: Double) -> Double { delay.isFinite ? (min(max(delay, 0), 240) * 100).rounded() / 100 : 0 }

    public var currentIndex: Int { frames.firstIndex { $0.id == current } ?? 0 }
    public func frame(_ id: UUID) -> Frame? { frames.first { $0.id == id } }
    /// All the delays together, seconds.
    public var duration: Double { frames.reduce(0) { $0 + $1.delay } }
    /// "Once", "3 times", "Forever": the Looping Options menu.
    public var loopsLabel: String { Self.loopsLabel(loops) }
    public static func loopsLabel(_ n: Int) -> String { n == 0 ? "Forever" : n == 1 ? "Once" : "\(n) times" }

    /// `ids` in the animation's order; empty = the current frame.
    func ordered(_ ids: Set<UUID>) -> [Int] {
        let some = frames.indices.filter { ids.contains(frames[$0].id) }
        return some.isEmpty ? [currentIndex] : some
    }
}

extension LayerComp {
    /// Layer states as a comp of everything, to put on a document.
    init(states: [State]) {
        id = UUID(); name = ""; comment = ""; visibility = true; position = true; appearance = true
        layers = states
    }
}

public enum FrameError: Error, LocalizedError, Equatable {
    case none, noSuchFrame, needsTwo, notInARow, oneLayer, nothingToTween
    public var errorDescription: String? {
        switch self {
        case .none: "The document has no frame animation. Create one in the Timeline panel first."
        case .noSuchFrame: "There's no such frame."
        case .needsTwo: "Tween needs two frames: select them, or a frame with one before or after it."
        case .notInARow: "The frames to tween must be next to each other (or the first and the last)."
        case .oneLayer: "The document needs layers to make frames from."
        case .nothingToTween: "Choose at least one of Position, Opacity and Effects."
        }
    }
}

extension PhotonDocument {
    /// The document has other states of its layers in it (comps, frames): canvas changes go to them too.
    var hasLooks: Bool { !comps.isEmpty || lastState != nil || animation != nil || video != nil }

    /// Edits of the layers have to go into comps, frames or keyframes too (`followComps`).
    public var hasStates: Bool { !comps.isEmpty || animation != nil || video != nil }

    var layerStates: [LayerComp.State] { allLayers.map(LayerComp.State.init) }

    // MARK: Frames

    /// Create Frame Animation: one frame, the layers as they are.
    public mutating func createFrameAnimation() {
        guard animation == nil, !canvas.isFlat else { return }                // one layer, always (SpecialModes.swift)
        let f = FrameAnimation.Frame(layers: layerStates)
        animation = FrameAnimation(frames: [f], current: f.id)
    }

    /// Delete Animation: the layers stay as the current frame has them.
    public mutating func deleteFrameAnimation() { animation = nil }

    /// The document as frame `id` has it, on its own (thumbnails, playing, exports).
    public func showing(frame id: UUID) -> PhotonDocument {
        guard let f = animation?.frame(id) else { return self }
        return showing(LayerComp(states: f.layers))
    }

    public mutating func selectFrame(_ id: UUID) throws {
        guard let a = animation else { throw FrameError.none }
        guard let f = a.frame(id) else { throw FrameError.noSuchFrame }
        LayerComp(states: f.layers).put(on: &self)
        animation?.current = id
    }

    /// New Frame: a copy of each selected frame after the last of them; the first copy becomes current.
    /// With Create New Layer for Each New Frame, each gets an empty layer that shows only there.
    @discardableResult
    public mutating func newFrames(from ids: Set<UUID> = []) throws -> [UUID] {
        guard var a = animation else { throw FrameError.none }
        let at = a.ordered(ids)
        var copies = at.map { a.frames[$0] }
        for i in copies.indices { copies[i].id = UUID() }
        if a.newLayerPerFrame {
            for i in copies.indices {
                let l = DocLayer(.paint(PaintContent(width: canvas.width, height: canvas.height, transform: .centred(in: canvas))), name: nextLayerName())
                layers.append(l)
                var s = LayerComp.State(l)
                for k in copies.indices { s.visible = k == i; copies[k].layers.append(s) }
                s.visible = false
                for k in a.frames.indices { a.frames[k].layers.append(s) }
            }
        }
        a.frames.insert(contentsOf: copies, at: at.last! + 1)
        animation = a
        try selectFrame(copies[0].id)
        return copies.map(\.id)
    }

    /// Delete Frame. The last frame can't go (Delete Animation is for that); the next one becomes current.
    public mutating func deleteFrames(_ ids: Set<UUID> = []) throws {
        guard var a = animation else { throw FrameError.none }
        let at = a.ordered(ids)
        guard a.frames.count > 1 else { return }
        var gone = Set(at.map { a.frames[$0].id })
        if gone.count == a.frames.count { gone.remove(a.frames[0].id) }
        let first = a.currentIndex
        let next = gone.contains(a.current) ? a.frames[(first + 1)...].first { !gone.contains($0.id) } ?? a.frames[..<first].last { !gone.contains($0.id) } : nil
        a.frames.removeAll { gone.contains($0.id) }
        animation = a
        if let next { try selectFrame(next.id) }
    }

    /// Dragging frames: `ids` in their order go before the frame now at `index` (0-based; the count = last).
    public mutating func moveFrames(_ ids: Set<UUID>, to index: Int) throws {
        guard var a = animation else { throw FrameError.none }
        let moving = a.ordered(ids).map { a.frames[$0] }, set = Set(moving.map(\.id))
        let to = a.frames.prefix(min(max(index, 0), a.frames.count)).filter { !set.contains($0.id) }.count
        a.frames.removeAll { set.contains($0.id) }
        a.frames.insert(contentsOf: moving, at: to)
        animation = a
    }

    /// Reverse Frames: the selected ones (two or more), else all.
    public mutating func reverseFrames(_ ids: Set<UUID> = []) throws {
        guard var a = animation else { throw FrameError.none }
        var at = a.ordered(ids)
        if at.count < 2 { at = Array(a.frames.indices) }
        for (i, f) in zip(at, at.reversed().map { a.frames[$0] }) { a.frames[i] = f }
        animation = a
    }

    public enum FramePaste: String, CaseIterable, Sendable {
        case replace, before, after
        public var label: String { switch self { case .replace: "Replace Frames"; case .before: "Paste Before Selection"; case .after: "Paste After Selection" } }
    }

    /// Paste Frame…: copied frames in place of the selected ones, or beside them.
    @discardableResult
    public mutating func pasteFrames(_ copied: [FrameAnimation.Frame], _ how: FramePaste, at ids: Set<UUID> = []) throws -> [UUID] {
        guard var a = animation else { throw FrameError.none }
        guard !copied.isEmpty else { return [] }
        // a layer made since they were copied isn't in them: hidden there
        let now = layerStates
        let new = copied.map { f in
            var f = f
            f.id = UUID()
            let had = Dictionary(f.layers.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
            f.layers = now.map { had[$0.id] ?? { var s = $0; s.visible = false; return s }($0) }
            return f
        }
        let at = a.ordered(ids)
        switch how {
        case .before: a.frames.insert(contentsOf: new, at: at[0])
        case .after: a.frames.insert(contentsOf: new, at: at.last! + 1)
        case .replace:
            let gone = Set(at.map { a.frames[$0].id })
            a.frames.insert(contentsOf: new, at: at[0])
            a.frames.removeAll { gone.contains($0.id) }
        }
        animation = a
        try selectFrame(new[0].id)
        return new.map(\.id)
    }

    /// Make Frames From Layers: a frame for each layer (or group) of the document, bottom to top,
    /// with only that one showing.
    public mutating func makeFramesFromLayers() throws {
        guard !layers.isEmpty else { throw FrameError.oneLayer }
        if animation == nil { createFrameAnimation() }
        guard var a = animation else { return }
        let top = layers.map(\.id), delay = a.frames[a.currentIndex].delay, now = layerStates
        a.frames = top.map { shown in
            FrameAnimation.Frame(delay: delay, layers: now.map { s in
                var s = s
                if top.contains(s.id) { s.visible = s.id == shown }
                return s
            })
        }
        animation = a
        try selectFrame(a.frames[0].id)
    }

    /// Flatten Frames Into Layers: a pixel layer of each frame ("Frame 1"…) on top, showing only in
    /// that frame; the layers they were made from stay, hidden.
    public mutating func flattenFramesIntoLayers(renderer: DocumentRenderer) throws {
        guard var a = animation else { throw FrameError.none }
        let made = try a.frames.enumerated().map { i, f in
            DocumentLayerOps.bitmapLayer(asset: try DocumentLayerOps.renderAsset(showing(frame: f.id), ids: nil, renderer: renderer), name: "Frame \(i + 1)", canvas: canvas)
        }
        layers += made
        let new = made.map(LayerComp.State.init)
        for i in a.frames.indices {
            for k in a.frames[i].layers.indices { a.frames[i].layers[k].visible = false }
            a.frames[i].layers += new.enumerated().map { k, s in var s = s; s.visible = k == i; return s }
        }
        animation = a
        try selectFrame(a.current)
    }

    /// Match Layer Across Frames…, and the Layers panel's Unify buttons: the layers in the other
    /// frames as they are in the current one.
    public mutating func matchLayers(_ ids: Set<UUID>, _ parts: LayerComp.Parts, in frames: Set<UUID>? = nil) throws {
        guard var a = animation else { throw FrameError.none }
        let now = Dictionary(layerStates.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        for i in a.frames.indices where frames?.contains(a.frames[i].id) != false {
            for k in a.frames[i].layers.indices {
                guard ids.contains(a.frames[i].layers[k].id), let s = now[a.frames[i].layers[k].id] else { continue }
                a.frames[i].layers[k].take(parts, from: s)
            }
        }
        animation = a
    }

    // MARK: Keeping up with edits

    /// After an edit of the layers: the current frame takes them as they are, new layers go into the
    /// other frames, and with Propagate Frame 1 a change made in the first frame is made in the rest.
    /// An edit of the frames themselves (`animation` changed) needs none of it.
    mutating func followFrames(from old: PhotonDocument) {
        guard var a = animation, a == old.animation, canvas == old.canvas, layers != old.layers else { return }
        let was = Dictionary(old.layerStates.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x }), now = layerStates
        let at = a.currentIndex, moves = contentMoves(from: old)
        for i in a.frames.indices {
            if i == at { a.frames[i].layers = now; continue }
            let had = Dictionary(a.frames[i].layers.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
            a.frames[i].layers = now.map { n in
                guard var s = had[n.id] else { var s = n; s.visible = a.newLayersInAllFrames && n.visible; return s }
                if let m = moves[n.id] { s.transform = m.carry(s.transform) }
                if at == 0, a.propagateFrame1, var b = was[n.id], b != n {
                    if let m = moves[n.id] { b.transform = m.carry(b.transform) }
                    s.follow(from: b, to: n)
                }
                return s
            }
        }
        animation = a
    }
}

extension LayerComp.State {
    mutating func take(_ p: LayerComp.Parts, from s: LayerComp.State) {
        if p.contains(.visibility) { visible = s.visible }
        if p.contains(.position) { transform = s.transform; artboard = s.artboard }
        if p.contains(.appearance) {
            opacity = s.opacity; fill = s.fill; blend = s.blend; passThrough = s.passThrough
            styles = s.styles; blendIf = s.blendIf; advancedBlending = s.advancedBlending
        }
    }

    /// The change `b` → `n` made here too, relative to what this frame has: a layer moved 10 px moves
    /// 10 px here; what this frame has the same as `b` becomes the same as `n`.
    mutating func follow(from b: LayerComp.State, to n: LayerComp.State) {
        if visible == b.visible { visible = n.visible }
        if transform == b.transform { transform = n.transform }
        else if var t = transform, let x = b.transform, let y = n.transform {
            t.x += y.x - x.x; t.y += y.y - x.y; t.rotation += y.rotation - x.rotation
            if abs(x.scaleX) > 1e-9, abs(x.scaleY) > 1e-9 { t.scaleX *= y.scaleX / x.scaleX; t.scaleY *= y.scaleY / x.scaleY }
            if t.distortion == x.distortion { t.distortion = y.distortion }
            if t.warp == x.warp { t.warp = y.warp }
            transform = t
        }
        if artboard == b.artboard { artboard = n.artboard }
        opacity = opacity == b.opacity ? n.opacity : min(max(opacity + n.opacity - b.opacity, 0), 1)
        fill = fill == b.fill ? n.fill : min(max(fill + n.fill - b.fill, 0), 1)
        if blend == b.blend { blend = n.blend }
        if passThrough == b.passThrough { passThrough = n.passThrough }
        if styles == b.styles { styles = n.styles }
        if blendIf == b.blendIf { blendIf = n.blendIf }
        if advancedBlending == b.advancedBlending { advancedBlending = n.advancedBlending }
    }
}
