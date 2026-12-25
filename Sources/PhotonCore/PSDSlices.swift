import CoreGraphics
import Foundation

// Photoshop's slices image resource (ID 1050, 0x041A), as Adobe's Photoshop File Format
// Specification lays it out. Photoshop writes version 6:
//
//   version (4) = 6
//   bounding rectangle of all the slices: top, left, bottom, right (4 each)
//   name of the group of slices (Unicode string)
//   number of slices (4), then per slice:
//     ID (4), group ID (4), origin (4: 0 auto generated, 1 layer generated, 2 user generated)
//     associated layer ID (4, only when origin = 1)
//     name (Unicode string), type (4: 0 no image, 1 image)
//     left, top, right, bottom (4 each)
//     URL, target, message, alt tag (Unicode strings)
//     cell text is HTML (1), cell text (Unicode string)
//     horizontal alignment (4), vertical alignment (4)
//     alpha, red, green, blue of the slice's background colour (1 each)
//     optionally a descriptor (version 16, then the descriptor) with more of the slice's options
//
// Versions 7 and 8 are a descriptor version (16) and one descriptor holding "bounds" and a
// "slices" list instead; they're read too. Slice 0 is always the auto slice over the whole
// canvas; auto slices aren't kept in the document (Slices.swift works them out), so reading drops
// every slice whose origin isn't 1 or 2.

enum PSDSlices {
    static let resourceID = 0x041A

    /// The resource for `doc`'s user slices (with the whole-canvas auto slice first, as Photoshop
    /// writes it even when there are no user slices). `group` is the slice group's name
    /// (Photoshop uses the document's name); `layerIDs` the layers' `lyid`s, for layer-based slices.
    static func resource(_ doc: PhotonDocument, layerIDs: [UUID: Int] = [:], group: String = "") -> Data {
        var b = PSDBytes()
        let W = doc.canvas.width, H = doc.canvas.height
        b.u32(6)
        b.i32(0); b.i32(0); b.i32(H); b.i32(W)
        b.unicode(group)
        b.u32(UInt32(1 + doc.slices.count))
        func entry(id: Int, origin: Int, layer: Int? = nil, name: String, type: Int, rect: (l: Int, t: Int, r: Int, b: Int),
                   url: String = "", target: String = "", message: String = "", alt: String = "") {
            b.u32(UInt32(id)); b.u32(0); b.u32(UInt32(origin))
            if let layer { b.u32(UInt32(layer)) }
            b.unicode(name)
            b.u32(UInt32(type))
            b.i32(rect.l); b.i32(rect.t); b.i32(rect.r); b.i32(rect.b)
            b.unicode(url); b.unicode(target); b.unicode(message); b.unicode(alt)
            b.u8(0); b.unicode("")          // cell text isn't HTML; no cell text
            b.u32(0); b.u32(0)              // horizontal / vertical alignment: default
            b.u8(0); b.u8(0); b.u8(0); b.u8(0)   // background: None
        }
        entry(id: 0, origin: 0, name: "", type: 1, rect: (0, 0, W, H))
        for (i, s) in doc.slices.enumerated() {
            let layer = s.layer.flatMap { layerIDs[$0] }          // without its layer in the file it's a user slice
            entry(id: i + 1, origin: layer == nil ? 2 : 1, layer: layer, name: s.name ?? "", type: s.kind == .image ? 1 : 0,
                  rect: (s.x, s.y, s.x + s.width, s.y + s.height), url: s.url, target: s.target, message: s.message, alt: s.altText)
        }
        return b.data
    }

    /// The user and layer-based slices in a slices resource. Unknown versions give none. `layers` are
    /// the document's layers by `lyid`; a layer-based slice whose layer isn't there is a user slice.
    static func read(_ data: Data, layers: [UInt32: UUID] = [:]) -> [DocSlice] {
        var c = PSDCursor(data)
        guard let version = try? c.u32() else { return [] }
        switch version {
        case 6: return (try? readV6(&c, layers)) ?? []
        case 7, 8:
            guard let d = try? PSDDescriptor.read(block: data.subdata(in: (data.startIndex + 4)..<data.endIndex)) else { return [] }
            return readDescriptor(d, layers)
        default: return []
        }
    }

    private static func readV6(_ c: inout PSDCursor, _ layers: [UInt32: UUID]) throws -> [DocSlice] {
        _ = try c.i32(); _ = try c.i32(); _ = try c.i32(); _ = try c.i32()
        _ = try c.unicode()
        let n = Int(try c.u32())
        guard n < 100_000 else { throw PSDError.truncated }
        var out: [DocSlice] = []
        for _ in 0..<n {
            _ = try c.u32(); _ = try c.u32()
            let origin = Int(try c.u32())
            let layer = origin == 1 ? layers[try c.u32()] : nil
            let name = try c.unicode()
            let type = Int(try c.u32())
            let l = try c.i32(), t = try c.i32(), r = try c.i32(), btm = try c.i32()
            let url = try c.unicode(), target = try c.unicode(), message = try c.unicode(), alt = try c.unicode()
            _ = try c.u8(); _ = try c.unicode()
            _ = try c.u32(); _ = try c.u32()
            _ = try c.u32()     // alpha, red, green, blue
            // an optional descriptor (version 16) follows some slices
            if c.remaining >= 4 {
                let mark = c.pos
                if (try? c.u32()) == 16, (try? PSDDescriptor.read(&c)) != nil {} else { c.pos = mark }
            }
            guard origin == 1 || origin == 2, r > l, btm > t else { continue }
            var s = DocSlice(rect: CGRect(x: l, y: t, width: r - l, height: btm - t), name: name.isEmpty ? nil : name)
            s.kind = type == 0 ? .noImage : .image
            s.url = url; s.target = target; s.message = message; s.altText = alt; s.layer = layer
            out.append(s)
        }
        return out
    }

    private static func readDescriptor(_ d: PSDDescriptor, _ layers: [UInt32: UUID]) -> [DocSlice] {
        guard case .list(let items)? = d["slices"] else { return [] }
        var out: [DocSlice] = []
        for case .object(let o) in items {
            var origin = ""
            if case .enumerated(_, let v)? = o["origin"] { origin = v }
            guard origin == "userGenerated" || origin == "layerGenerated" else { continue }
            guard let b = o.object("bounds"), let l = b.number("Left"), let t = b.number("Top "),
                  let r = b.number("Rght"), let btm = b.number("Btom"), r > l, btm > t else { continue }
            func text(_ k: String) -> String { if case .text(let s)? = o[k] { return s.replacingOccurrences(of: "\0", with: "") }; return "" }
            let name = text("Nm  ")
            var s = DocSlice(rect: CGRect(x: l, y: t, width: r - l, height: btm - t), name: name.isEmpty ? nil : name)
            if case .enumerated(_, let v)? = o["Type"], v == "noImage" { s.kind = .noImage }
            s.url = text("url "); s.target = text("null"); s.message = text("Msge"); s.altText = text("altTag")
            if origin == "layerGenerated", let id = o.number("layerID"), id >= 0, id < 4e9 { s.layer = layers[UInt32(id)] }
            out.append(s)
        }
        return out
    }
}
