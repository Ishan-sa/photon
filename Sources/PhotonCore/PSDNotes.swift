import CoreGraphics
import Foundation

// Notes and counts in a PSD, both ways. Notes are the document block 'Anno' (Adobe's Photoshop File
// Formats Specification, "Annotations"): each has its icon's box, its open window's, a colour, the
// author and the text. Counts are image resource 1080, a descriptor with a list of groups (name,
// colour, marker and label size, shown or not) and each one's markers in order. Sound annotations
// from old files are left out.

enum PSDNotes {
    static let blockKey = "Anno"
    static let countsResource = 1080
    /// The icon's side and the open window's size, px.
    private static let icon = 18, window = (width: 240, height: 140)
    private static let most = 10_000

    // MARK: Notes

    static func block(_ doc: PhotonDocument) -> PSDFile.Block? {
        guard !doc.notes.isEmpty else { return nil }
        var b = PSDBytes()
        b.u16(2); b.u16(1); b.u32(UInt32(doc.notes.count))
        for n in doc.notes {
            var a = PSDBytes()
            a.key("txtA"); a.u8(0); a.u8(0); a.u16(1)                          // text; closed; no flags; one block after
            let x = Int(n.x.rounded()), y = Int(n.y.rounded())
            for v in [y, x, y + icon, x + icon] { a.i32(v) }
            for v in [y, x, y + window.height, x + window.width] { a.i32(v) }
            a.u16(0)                                                           // RGB
            for v in [n.color.r, n.color.g, n.color.b, 0] { a.u16(UInt16((min(max(v, 0), 1) * 65535).rounded())) }
            a.pascal(n.author, pad: 2); a.pascal("", pad: 2); a.pascal("", pad: 2)      // author, name, date
            var text = PSDBytes()
            text.u16(0xFEFF)
            for u in n.text.replacingOccurrences(of: "\n", with: "\r").utf16 { text.u16(u) }
            a.u32(UInt32(text.data.count + 12)); a.key("txtC")
            a.u32(UInt32(text.data.count)); a.bytes(text.data)
            b.u32(UInt32(a.data.count + 4)); b.bytes(a.data)
        }
        return PSDFile.Block(key: blockKey, data: b.data)
    }

    static func notes(_ d: Data) -> [DocNote] {
        var c = PSDCursor(d)
        guard (try? c.skip(4)) != nil, let n = try? c.u32() else { return [] }
        var out: [DocNote] = []
        for _ in 0..<min(Int(n), most) {
            guard let len = try? Int(c.u32()), len >= 4, let one = try? c.bytes(len - 4) else { break }
            if let note = try? note(one) { out.append(note) }
        }
        return out
    }

    private static func note(_ d: Data) throws -> DocNote? {
        var c = PSDCursor(d)
        guard try c.key() == "txtA" else { return nil }
        try c.skip(4)
        let y = try c.i32(), x = try c.i32()
        try c.skip(8 + 16)
        let space = try c.u16(), v = try (0..<4).map { _ in Double(try c.u16()) / 65535 }
        var out = DocNote(CGPoint(x: x, y: y))
        if space == 0 { out.color = RGB(v[0], v[1], v[2]) }
        out.author = try c.pascal(pad: 2)
        _ = try c.pascal(pad: 2); _ = try c.pascal(pad: 2)
        try c.skip(4)
        guard try c.key() == "txtC" else { return nil }
        let text = try c.bytes(Int(try c.u32()))
        // Unicode when it starts with the mark for it, else in the Mac's old encoding
        let s = text.starts(with: [0xFE, 0xFF]) ? String(data: text.dropFirst(2), encoding: .utf16BigEndian) : String(data: text, encoding: .macOSRoman)
        out.text = (s ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return out
    }

    // MARK: Counts

    static func counts(_ doc: PhotonDocument) -> [(id: Int, data: Data)] {
        guard !doc.counts.isEmpty else { return [] }
        let groups = doc.counts.map { g -> PSDValue in
            let c = [g.color.r, g.color.g, g.color.b].map { PSDValue.double((min(max($0, 0), 1) * 255).rounded()) }
            let markers = g.markers.map { PSDValue.object(PSDDescriptor("countObject", [("X   ", .double($0.x)), ("Y   ", .double($0.y))])) }
            return .object(PSDDescriptor("countGroup", [
                ("Rd  ", c[0]), ("Grn ", c[1]), ("Bl  ", c[2]), ("Nm  ", .text(g.name)),
                ("Rds ", .long(Int(g.markerSize.rounded()))), ("fontSize", .long(Int(g.labelSize.rounded()))), ("Vsbl", .bool(g.visible)),
                ("countObjectList", .list(markers)),
            ]))
        }
        return [(countsResource, PSDDescriptor("Cnt ", [("Vrsn", .long(1)), ("countGroupList", .list(groups))]).blockData)]
    }

    static func counts(_ d: Data) -> [CountGroup] {
        guard let o = try? PSDDescriptor.read(block: d), case .list(let list)? = o["countGroupList"] else { return [] }
        return list.prefix(most).compactMap { v -> CountGroup? in
            guard case .object(let g) = v else { return nil }
            var out = CountGroup(name: "Count Group")
            if case .text(let s)? = g["Nm  "], !s.isEmpty { out.name = s }
            func size(_ k: String, _ r: ClosedRange<Double>, _ d: Double) -> Double { min(max(g[k]?.number ?? d, r.lowerBound), r.upperBound) }
            out.color = RGB(size("Rd  ", 0...255, 51) / 255, size("Grn ", 0...255, 166) / 255, size("Bl  ", 0...255, 255) / 255)
            out.markerSize = size("Rds ", CountGroup.markerSizes, 2)
            out.labelSize = size("fontSize", CountGroup.labelSizes, 12)
            if case .bool(let b)? = g["Vsbl"] { out.visible = b }
            if case .list(let ms)? = g["countObjectList"] {
                out.markers = ms.prefix(most).compactMap {
                    guard case .object(let m) = $0, let x = m["X   "]?.number, let y = m["Y   "]?.number else { return nil }
                    return CountGroup.Marker(CGPoint(x: x, y: y))
                }
            }
            return out
        }
    }
}
