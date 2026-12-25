import CoreGraphics
import Foundation

// Alpha channels in a PSD, both ways. Their pixels follow the colours in the merged image (after its
// transparency, when it has any: the layer count is then negative). What else a channel has is in
// image resources, one entry per extra channel in the same order: names as Pascal strings (1006)
// and in Unicode (1045), Channel Options (1007, and 1077 for later versions: colour, opacity, what
// the colour shows) and ids (1053). The merged transparency takes the first entry, called
// "Transparency"; since not every writer gives it one, reading counts the entries from the end.
//
// The pixels are the channel as Photoshop shows it: with Selected Areas black is selected.

enum PSDChannels {
    static let names = 1006, options = 1007, unicodeNames = 1045, ids = 1053, laterOptions = 1077
    static let transparency = "Transparency"
    /// Photoshop's most channels in a document.
    static let most = 56

    /// The alpha channels that fit beside `colors` colour channels (and the merged transparency).
    static func fitting(_ doc: PhotonDocument, colors: Int) -> ArraySlice<NamedSelection> { doc.savedSelections.prefix(most - colors - 1) }

    // MARK: Writing

    static func resources(_ alphas: ArraySlice<NamedSelection>, merged: Bool) -> [(id: Int, data: Data)] {
        guard !alphas.isEmpty else { return [] }
        var short = PSDBytes(), long = PSDBytes(), old = PSDBytes(), new = PSDBytes(), id = PSDBytes()
        new.u32(1)
        func add(_ name: String, _ o: AlphaOptions, _ n: Int) {
            short.pascal(name, pad: 1)
            long.unicode(name, nullTerminated: true)
            func info(_ b: inout PSDBytes) {
                if o.color.ink != nil { PSDAdjustments.put(o.color, &b) } else {
                    b.u16(0)                                                   // RGB
                    for v in [o.color.r, o.color.g, o.color.b, 0] { b.u16(UInt16((min(max(v, 0), 1) * 65535).rounded())) }
                }
                b.u16(UInt16((min(max(o.opacity, 0), 1) * 100).rounded()))
                b.u8(o.isSpot ? 2 : o.indicates == .selected ? 0 : 1)
            }
            info(&old); old.u8(0)
            info(&new)
            id.u32(UInt32(n))
        }
        if merged { add(transparency, AlphaOptions(), 0) }
        for (i, a) in alphas.enumerated() { add(a.name, a.shown, 3 + i) }
        return [(names, short.data), (unicodeNames, long.data), (options, old.data), (laterOptions, new.data), (ids, id.data)]
    }

    /// An alpha channel's rows, packed (16-bit files take the 16-bit values, or 8-bit ones × 257).
    static func plane(_ v: SelectionBitmap, bits: Int, plain: Bool = false) -> PSDChannelBuilder {
        var b = PSDChannelBuilder(rows: v.height, plain: plain)
        if bits == 16, let deep = v.deep {
            for y in 0..<v.height { b.append(deep[(y * v.width)..<((y + 1) * v.width)].flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] }) }
            return b
        }
        if bits == 32 {
            var scratch = [UInt8](repeating: 0, count: v.width * 4)
            for y in 0..<v.height {
                let r = (y * v.width)..<((y + 1) * v.width)
                FloatPSD.append(v.deep.map { d in d[r].map { Float($0) / 65535 } } ?? v.pixels[r].map { Float($0) / 255 }, v.width, plain: true, &scratch, to: &b)
            }
            return b
        }
        v.pixels.withUnsafeBufferPointer { p in
            for y in 0..<v.height {
                let row = UnsafeBufferPointer(rebasing: p[(y * v.width)..<((y + 1) * v.width)])
                if bits == 16 { b.append(row.flatMap { [$0, $0] }) } else { b.append(row) }
            }
        }
        return b
    }

    // MARK: Reading

    /// The alpha channels the file has after its colours, stored in `package`.
    static func read(_ f: PSDFile, into package: DocumentPackage) throws -> [NamedSelection] {
        let first = f.colorCount + (f.mergedTransparency ? 1 : 0)
        guard f.channels > first else { return [] }
        let planes: [SelectionBitmap]
        if f.depth >= 16 { planes = (try f.decodeComposite16() ?? []).dropFirst(first).map { SelectionBitmap(width: f.width, height: f.height, deep: $0) } }
        else { planes = (try f.decodeComposite() ?? []).dropFirst(first).map { SelectionBitmap(width: f.width, height: f.height, pixels: $0) } }
        guard !planes.isEmpty else { return [] }
        let n = planes.count
        let names = names(f), options = options(f)
        return try (0..<n).map { i in
            let name = entry(i, of: n, in: names).flatMap { $0.isEmpty ? nil : $0 } ?? "Alpha \(i + 1)"
            let o = entry(i, of: n, in: options) ?? AlphaOptions()
            let v = o.showsHeldBlack ? planes[i].inverted : planes[i]
            var s = NamedSelection(name: name, mask: try DocumentChannels.mask(v, into: package))
            s.shown = o
            return s
        }
    }

    private static func entry<T>(_ i: Int, of n: Int, in list: [T]) -> T? {
        let k = max(list.count - n, 0) + i
        return list.indices.contains(k) ? list[k] : nil
    }

    private static func names(_ f: PSDFile) -> [String] {
        var out: [String] = []
        if let d = f.resource(unicodeNames) {
            var c = PSDCursor(d)
            while c.remaining >= 4, out.count < most, let s = try? c.unicode() { out.append(s) }
        }
        if out.isEmpty, let d = f.resource(names) {
            var c = PSDCursor(d)
            while c.remaining > 0, out.count < most, let s = try? c.pascal(pad: 1) { out.append(s) }
        }
        return out
    }

    private static func options(_ f: PSDFile) -> [AlphaOptions] {
        var out: [AlphaOptions] = []
        func list(_ c: inout PSDCursor, pad: Int) {
            while c.remaining >= 13, out.count < most {
                guard let space = try? c.u16(), let v = try? (0..<4).map({ _ in Double(try c.u16()) / 65535 }),
                      let opacity = try? c.u16(), let kind = try? c.u8() else { return }
                try? c.skip(min(pad, c.remaining))
                // an ink book's colour is only a number in that book: it stays Photoshop's red
                let color = PSDAdjustments.color(space: space, v) ?? (space == 8 ? RGB(1 - v[0], 1 - v[0], 1 - v[0]) : RGB(1, 0, 0))
                out.append(AlphaOptions(color: color, opacity: Double(opacity) / 100, indicates: kind == 0 ? .selected : kind == 2 ? .spot : .masked))
            }
        }
        if let d = f.resource(laterOptions) {
            var c = PSDCursor(d)
            if (try? c.u32()) == 1 { list(&c, pad: 0) }
        }
        if out.isEmpty, let d = f.resource(options) {
            var c = PSDCursor(d)
            list(&c, pad: 1)
        }
        return out
    }
}
