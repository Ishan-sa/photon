import CoreGraphics
import Foundation

// Layer comps in a PSD. Photoshop keeps the list in image resource 1065 (a descriptor: each comp's
// name, comment, id and which of visibility = 1, position = 2 and appearance = 4 it covers) and what
// each layer does in them in that layer's metadata block 'shmd' under 'cmls': a list of settings, each
// with the comps it's for; one that leaves something out has it as the setting before it. A layer's
// place is how far it is from where it's saved. Visibility and position go both ways; a comp's
// appearance isn't written, and one that has it comes in without.

enum PSDLayerComps {
    static let resourceID = 1065

    static func number(_ i: Int) -> Int { i + 1 }

    static func resource(_ doc: PhotonDocument) -> Data? {
        guard !doc.comps.isEmpty else { return nil }
        let list = doc.comps.enumerated().map { i, c -> PSDValue in
            var items: [(String, PSDValue)] = [("Nm  ", .text(c.name))]
            if !c.comment.isEmpty { items.append(("comment", .text(c.comment))) }
            items += [("compID", .long(number(i))), ("capturedInfo", .long(c.parts.intersection([.visibility, .position]).rawValue))]
            return .object(PSDDescriptor("Comp", items))
        }
        var items: [(String, PSDValue)] = [("list", .list(list))]
        if let i = doc.comps.firstIndex(where: { $0.id == doc.currentComp }) { items.append(("lastAppliedComp", .long(number(i)))) }
        return PSDDescriptor("CompList", items).blockData
    }

    /// The layer's 'shmd' block, when the document has comps.
    static func block(_ l: DocLayer, layerID: Int, in doc: PhotonDocument) -> PSDFile.Block? {
        guard !doc.comps.isEmpty else { return nil }
        let settings = doc.comps.enumerated().map { i, c -> PSDValue in
            let s = c.layers.first { $0.id == l.id }
            var dx = 0.0, dy = 0.0
            if c.position, let s {
                if let t = s.transform, let n = l.content.transform { dx = t.x - n.x; dy = t.y - n.y }
                else if let r = s.artboard, let n = l.artboard?.rect { dx = r.minX - n.minX; dy = r.minY - n.minY }
            }
            return .object(PSDDescriptor("null", [
                ("enab", .bool(c.visibility ? s?.visible ?? false : l.visible)),
                ("Ofst", .object(PSDDescriptor("Pnt ", [("Hrzn", .long(Int(dx.rounded()))), ("Vrtc", .long(Int(dy.rounded())))]))),
                ("compList", .list([.long(number(i))])),
            ]))
        }
        let data = PSDDescriptor("null", [("LyrI", .long(layerID)), ("layerSettings", .list(settings))]).blockData
        var b = PSDBytes()
        b.u32(1)
        b.bytes(Array("8BIMcmls".utf8)); b.u8(0); b.zeros(3)
        let pad = (4 - data.count % 4) % 4
        b.u32(UInt32(data.count + pad))
        b.bytes(Array(data)); b.zeros(pad)
        return PSDFile.Block(key: "shmd", data: b.data)
    }

    /// A layer record's 'cmls' settings.
    static func settings(_ rec: PSDLayerRecord) -> [PSDDescriptor]? {
        guard let d = rec.block("shmd") else { return nil }
        var c = PSDCursor(d)
        guard let n = try? c.u32() else { return nil }
        for _ in 0..<min(n, 64) {
            guard (try? c.u32()) != nil, let key = try? c.u32(), (try? c.u32()) != nil, let len = try? c.u32(), (try? c.need(Int(len))) != nil else { return nil }
            defer { c.pos += Int(len) }
            guard key == 0x636D_6C73 else { continue }                       // 'cmls'
            guard let o = try? PSDDescriptor.read(block: d.subdata(in: c.pos..<(c.pos + Int(len)))), case .list(let l)? = o["layerSettings"] else { return nil }
            return l.compactMap { if case .object(let o) = $0 { o } else { nil } }
        }
        return nil
    }

    /// The file's comps, on the document made from it. `layers`: each layer's settings. Returns how
    /// many had an appearance that was left behind.
    static func read(_ data: Data, layers: [UUID: [PSDDescriptor]], into doc: inout PhotonDocument) -> Int {
        guard let o = try? PSDDescriptor.read(block: data), case .list(let list)? = o["list"] else { return 0 }
        var ids: [Int: UUID] = [:], lost = 0
        for case .object(let c) in list {
            guard let id = c.number("compID").flatMap({ Int(exactly: $0) }) else { continue }
            var name = "", comment = ""
            if case .text(let s)? = c["Nm  "] { name = s }
            if case .text(let s)? = c["comment"] { comment = s }
            let parts = LayerComp.Parts(rawValue: Int(exactly: c.number("capturedInfo") ?? 0) ?? 0)
            if parts.contains(.appearance) { lost += 1 }
            var comp = LayerComp(name: name.isEmpty ? doc.nextCompName : name, comment: comment, of: doc)
            comp.parts = parts.intersection([.visibility, .position])
            for i in comp.layers.indices {
                guard let settings = layers[comp.layers[i].id] else { continue }
                var on = comp.layers[i].visible, dx = 0.0, dy = 0.0
                for s in settings {
                    if let e = s.bool("enab") { on = e }
                    if let p = s.object("Ofst") { dx = p.number("Hrzn") ?? 0; dy = p.number("Vrtc") ?? 0 }
                    guard case .list(let l)? = s["compList"], l.contains(where: { $0.number == Double(id) }) else { continue }
                    comp.layers[i].visible = on
                    guard abs(dx) < 1e6, abs(dy) < 1e6 else { break }
                    comp.layers[i].transform?.x += dx; comp.layers[i].transform?.y += dy
                    if let r = comp.layers[i].artboard { comp.layers[i].artboard = r.offsetBy(dx: dx, dy: dy) }
                    break
                }
            }
            ids[id] = comp.id
            doc.comps.append(comp)
        }
        doc.appliedComp = o.number("lastAppliedComp").flatMap { Int(exactly: $0) }.flatMap { ids[$0] }
        return lost
    }
}
