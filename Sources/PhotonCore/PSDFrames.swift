import Foundation

// A frame animation in a PSD. Photoshop keeps the frames in a plug-in image resource (4000: 'mani',
// 'IRFR', then an '8BIM' 'AnDs' section holding a descriptor): FrIn, each frame's id, delay in
// hundredths of a second and disposal, and FSts, the order they play in, the current one and how many
// times. What each layer does in them is in the layer's metadata block 'shmd' under 'mlst': settings
// with the frames they're for (FrLs), as layer comps have theirs under 'cmls'. A layer's place is how
// far it is from where it's saved. Which layers show and where they are go both ways, with the delays,
// disposal and looping; a frame's own opacity, blending and styles aren't written, and the report says so.

enum PSDFrames {
    static let resourceID = 4000

    static func number(_ i: Int) -> Int { i + 1 }

    static func resource(_ doc: PhotonDocument) -> Data? {
        guard let a = doc.animation else { return nil }
        let info = a.frames.enumerated().map { i, f -> PSDValue in
            var items: [(String, PSDValue)] = [("FrID", .long(number(i)))]
            if f.delay > 0 { items.append(("FrDl", .long(Int((f.delay * 100).rounded())))) }
            if f.disposal != .automatic { items.append(("FrDs", .enumerated(type: "FrmD", value: f.disposal == .dispose ? "Disp" : "None"))) }
            return .object(PSDDescriptor("null", items))
        }
        let set = PSDDescriptor("null", [("FsID", .long(0)), ("AFrm", .long(a.currentIndex)), ("FsFr", .list(a.frames.indices.map { .long(number($0)) })), ("LCnt", .long(a.loops))])
        let d = PSDDescriptor("null", [("AFSt", .long(0)), ("FrIn", .list(info)), ("FSts", .list([.object(set)]))]).blockData
        var inner = PSDBytes()
        inner.bytes(Array("8BIMAnDs".utf8)); inner.u32(UInt32(d.count)); inner.bytes(Array(d)); inner.zeros(d.count % 2)
        var b = PSDBytes()
        b.bytes(Array("maniIRFR".utf8)); b.u32(UInt32(inner.data.count)); b.bytes(Array(inner.data))
        return b.data
    }

    /// The layer's 'mlst' item for its 'shmd' block.
    static func item(_ l: DocLayer, layerID: Int, in doc: PhotonDocument) -> PSDLayerComps.Item? {
        guard let a = doc.animation else { return nil }
        struct Setting: Equatable { var on: Bool, dx: Int, dy: Int }
        var settings: [(Setting, [Int])] = []
        for (i, f) in a.frames.enumerated() {
            var s = Setting(on: l.visible, dx: 0, dy: 0)
            if let st = f[l.id] {
                s.on = st.visible
                if let t = st.transform, let n = l.content.transform { s.dx = Int((t.x - n.x).rounded()); s.dy = Int((t.y - n.y).rounded()) }
                else if let r = st.artboard, let n = l.artboard?.rect { s.dx = Int((r.minX - n.minX).rounded()); s.dy = Int((r.minY - n.minY).rounded()) }
            }
            if let k = settings.firstIndex(where: { $0.0 == s }) { settings[k].1.append(number(i)) } else { settings.append((s, [number(i)])) }
        }
        let list = settings.map { s, frames -> PSDValue in
            let at = PSDDescriptor("Pnt ", [("Hrzn", .long(s.dx)), ("Vrtc", .long(s.dy))])
            return .object(PSDDescriptor("null", [("enab", .bool(s.on)), ("Ofst", .object(at)), ("FXRf", .object(PSDDescriptor("Pnt ", [("Hrzn", .double(Double(s.dx))), ("Vrtc", .double(Double(s.dy)))]))),
                                                  ("FrLs", .list(frames.map { .long($0) }))]))
        }
        return .init(key: "mlst", data: PSDDescriptor("null", [("LaID", .long(layerID)), ("LaSt", .list(list))]).blockData)
    }

    /// What the file won't have of the frames, for the save's report.
    static func notes(_ doc: PhotonDocument) -> [String] {
        guard let a = doc.animation else { return [] }
        let now = Dictionary(doc.layerStates.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        var looks: Set<UUID> = [], turned: Set<UUID> = []
        for f in a.frames { for s in f.layers {
            guard let n = now[s.id] else { continue }
            if s.visible, s.opacity != n.opacity || s.fill != n.fill || s.blend != n.blend || s.passThrough != n.passThrough || s.styles != n.styles || s.blendIf != n.blendIf || s.advancedBlending != n.advancedBlending { looks.insert(s.id) }
            if var t = s.transform, let m = n.transform { t.x = m.x; t.y = m.y; if t != m { turned.insert(s.id) } }
        } }
        func names(_ ids: Set<UUID>) -> String { doc.allLayers.filter { ids.contains($0.id) }.map(\.name).joined(separator: ", ") }
        var out: [String] = []
        if !looks.isEmpty { out.append("The animation's frames keep which layers show and where they are. Opacity, blending and styles that change from frame to frame (\(names(looks))) aren't saved in the PSD: every frame has the current one's.") }
        if !turned.isEmpty { out.append("Layers scaled, turned or warped differently in some frames (\(names(turned))) have the current frame's shape in all of them in the PSD.") }
        return out
    }

    // MARK: Reading

    static func descriptor(_ d: Data) -> PSDDescriptor? {
        var c = PSDCursor(d)
        guard let a = try? c.u32(), a == 0x6D61_6E69, let b = try? c.u32(), b == 0x4952_4652, let total = try? c.u32() else { return nil }      // 'mani' 'IRFR'
        let end = min(c.end, c.pos + Int(total))
        while c.pos + 12 <= end {
            guard let sig = try? c.u32(), sig == 0x3842_494D, let key = try? c.u32(), let n = try? c.u32(), let part = try? c.bytes(Int(n)) else { return nil }
            if key == 0x416E_4473 { return try? PSDDescriptor.read(block: part) }              // 'AnDs'
        }
        return nil
    }

    /// A layer record's 'mlst' settings.
    static func settings(_ rec: PSDLayerRecord) -> [PSDDescriptor]? {
        guard case .list(let l)? = PSDLayerComps.item("mlst", of: rec)?["LaSt"] else { return nil }
        return l.compactMap { if case .object(let o) = $0 { o } else { nil } }
    }

    private static func ints(_ v: PSDValue?) -> [Int] { if case .list(let l)? = v { return l.compactMap { $0.number.flatMap { Int(exactly: $0) } } }; return [] }

    /// The file's frames, on the document made from it.
    static func read(_ data: Data, layers: [UUID: [PSDDescriptor]], into doc: inout PhotonDocument) {
        guard let o = descriptor(data), case .list(let info)? = o["FrIn"] else { return }
        var frames: [Int: FrameAnimation.Frame] = [:], order: [Int] = []
        let now = doc.layerStates
        for case .object(let f) in info.prefix(10_000) {
            guard let id = f.number("FrID").flatMap({ Int(exactly: $0) }), frames[id] == nil else { continue }
            var how = FrameAnimation.Disposal.automatic
            if case .enumerated(_, let v)? = f["FrDs"] { how = v == "Disp" ? .dispose : v == "None" ? .doNotDispose : .automatic }
            frames[id] = .init(delay: FrameAnimation.valid(delay: (f.number("FrDl") ?? 0) / 100), disposal: how, layers: now.map { s in
                guard let settings = layers[s.id] else { return s }
                var s = s, on = s.visible, dx = 0.0, dy = 0.0
                for x in settings {                                              // one that leaves something out has it as the one before
                    if let e = x.bool("enab") { on = e }
                    if let p = x.object("Ofst") { dx = p.number("Hrzn") ?? 0; dy = p.number("Vrtc") ?? 0 }
                    guard ints(x["FrLs"]).contains(id) else { continue }
                    s.visible = on
                    guard abs(dx) < 1e6, abs(dy) < 1e6 else { break }
                    s.transform?.x += dx; s.transform?.y += dy
                    if let r = s.artboard { s.artboard = r.offsetBy(dx: dx, dy: dy) }
                    break
                }
                return s
            })
            order.append(id)
        }
        var set: PSDDescriptor?
        if case .list(let l)? = o["FSts"], case .object(let s)? = l.first { set = s }
        let listed = ints(set?["FsFr"]).filter { frames[$0] != nil }
        if !listed.isEmpty { order = listed }
        let list = order.compactMap { frames[$0] }
        // a file that never had an animation can still have one frame here, with nothing to it
        guard list.count > 1 else { return }
        let at = min(max(set?.number("AFrm").flatMap { Int(exactly: $0) } ?? 0, 0), list.count - 1)
        var a = FrameAnimation(frames: list, current: list[at].id)
        a.loops = min(max(set?.number("LCnt").flatMap { Int(exactly: $0) } ?? 1, 0), 9999)
        doc.animation = a
        // the layers are saved as the current frame has them
        try? doc.selectFrame(a.current)
    }
}
