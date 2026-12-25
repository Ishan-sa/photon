import CoreGraphics
import Foundation

// The colour modes without layers in a PSD, both ways: Bitmap (0, one bit a pixel, 1 is black), Indexed
// (2, one byte a pixel, its 256 colours in the colour mode data) and Multichannel (7, only channels).
// Duotone (8) is written as a Grayscale file with its inks in the colour mode data (Duotone.swift).

enum PSDSpecial {
    /// How many of an Indexed file's colours are used, and the one that stands for transparent.
    static let colorCount = 1046, transparentIndex = 1047

    // MARK: Writing

    static func file(_ doc: PhotonDocument, renderer: DocumentRenderer, large: Bool) throws -> (PSDFile, PSDExport.Report) {
        var doc = doc
        try SpecialModes.settle(&doc, renderer: renderer)
        let c = doc.canvas, w = c.width, h = c.height
        var f = PSDFile(width: w, height: h)
        f.large = large
        f.resources = PSDExport.resources(doc) + PSDExtras.guides(doc) + PSDNotes.counts(doc)
        for p in PSDExtras.paths(doc) {
            f.resources.append((p.id, p.data))
            if !p.name.isEmpty { f.resourceNames[p.id] = p.name }
        }
        if let notes = PSDNotes.block(doc) { f.globalBlocks.append(notes) }
        var planes: [PSDChannelBuilder] = []
        func plane(_ width: Int, _ row: (Int) -> [UInt8]) -> PSDChannelBuilder {
            var b = PSDChannelBuilder(rows: h)
            for y in 0..<h { row(y).withUnsafeBufferPointer { b.append($0) } }
            return b
        }
        if c.isBitmap {
            f.colorMode = 0; f.depth = 1
            let px = try FlatPixels(doc, renderer), bytes = (w + 7) / 8
            planes = [plane(bytes) { y in
                var r = [UInt8](repeating: 0, count: bytes)
                for x in 0..<w where px.rgba[(y * w + x) * 4] < 128 { r[x >> 3] |= 0x80 >> UInt8(x & 7) }
                return r
            }]
        } else if let t = c.colorTable {
            f.colorMode = 2
            let px = try FlatPixels(doc, renderer, clear: t.transparent), index = t.map(px, dither: .none, amount: 0)
            // transparent pixels are one more colour of the table
            let clear = t.transparent ? min(t.colors.count, 255) : nil
            planes = [plane(w) { y in (0..<w).map { x in px.isOpaque(y * w + x) ? index[y * w + x] : UInt8(clear ?? 0) } }]
            var all = Array(t.colors.prefix(clear ?? 256)) + (clear != nil ? [PaletteColor(255, 255, 255)] : [])
            let used = all.count
            all += Array(repeating: PaletteColor(0, 0, 0), count: 256 - used)
            f.modeData = Data(all.map(\.r) + all.map(\.g) + all.map(\.b))
            f.resources.append((colorCount, Data([UInt8(used >> 8), UInt8(used & 255)])))
            if let clear { f.resources.append((transparentIndex, Data([0, UInt8(clear)]))) }
        } else {
            f.colorMode = 7
            guard !doc.savedSelections.isEmpty else { throw SpecialModeError.option("The document has no channels.") }
        }
        if !c.isBitmap {
            let alphas = PSDChannels.fitting(doc, colors: f.colorCount)
            for a in alphas { planes.append(PSDChannels.plane(DocumentChannels.values(a, in: doc, package: renderer.package), bits: 8)) }
            f.resources += PSDChannels.resources(alphas, merged: false)
        }
        var out = PSDBytes()
        out.u16(1)
        for p in planes { for n in p.counts { if large { out.u32(n) } else { out.u16(UInt16(n)) } } }
        var data = out.data
        for p in planes { data.append(p.packed.data()) }
        f.composite = data
        f.channels = planes.count
        var r = PSDExport.Report()
        r.width = w; r.height = h
        return (f, r)
    }

    // MARK: Reading

    /// The document in a Bitmap, Indexed or Multichannel file; nil when it isn't one that can be read here.
    static func read(_ file: PSDFile, into package: DocumentPackage) throws -> PSDImport.Result? {
        guard file.depth == (file.colorMode == 0 ? 1 : 8), let planes = try file.decodeComposite(), !planes.isEmpty else { return nil }
        let w = file.width, h = file.height
        var ppi = 72.0
        if let r = file.resource(0x03ED) {
            var c = PSDCursor(r)
            if let fixed = try? c.u32(), let unit = try? c.u16(), fixed > 0 { ppi = Double(fixed) / 65536 * (unit == 2 ? 2.54 : 1) }
        }
        let own = file.resource(0x040F).flatMap(DocColorSpace.matching(icc:))
        let gray = file.colorMode != 2
        let space = own.flatMap { gray ? ($0.isGray ? $0 : nil) : ($0.isRGB ? $0 : nil) } ?? (gray ? .workingGray : .sRGB)
        var doc = PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: ppi, colorSpace: space, bitDepth: 8), layers: [])
        let renderer = DocumentRenderer(package: package)
        switch file.colorMode {
        case 0:
            doc.canvas.special = .bitmap
            var px = FlatPixels(width: w, height: h, rgba: [UInt8](repeating: 255, count: w * h * 4))
            for i in 0..<px.count { let v = planes[0][i]; px.set(i, v, v, v) }
            try SpecialModes.put(px, in: &doc, renderer: renderer)
        case 2:
            guard file.modeData.count >= 768 else { return nil }
            let m = [UInt8](file.modeData)
            func number(_ id: Int) -> Int? { file.resource(id).flatMap { $0.count >= 2 ? Int($0[$0.startIndex]) << 8 | Int($0[$0.startIndex + 1]) : nil } }
            let used = min(max(number(colorCount) ?? 256, 1), 256), clear = number(transparentIndex).flatMap { (0..<256).contains($0) ? $0 : nil }
            let all = (0..<256).map { PaletteColor(m[$0], m[256 + $0], m[512 + $0]) }
            var px = FlatPixels(width: w, height: h, rgba: [UInt8](repeating: 0, count: w * h * 4))
            for i in 0..<px.count { let k = Int(planes[0][i]); if k != clear { px.set(i, all[k].r, all[k].g, all[k].b) } }
            let colors = (0..<used).filter { $0 != clear }.map { all[$0] }
            doc.canvas.special = .indexed(ColorTable(colors.isEmpty ? [PaletteColor(0, 0, 0)] : colors, transparent: clear != nil))
            try SpecialModes.put(px, in: &doc, renderer: renderer)
        default:
            doc.canvas.special = .multichannel
            doc.layers = [Multichannel.paper(doc.canvas)]
        }
        if file.colorMode != 0 { doc.savedSelections = try PSDChannels.read(file, into: package) }
        doc.fileInfo = file.resource(PSDExport.xmpResource).flatMap(FileInfo.init(packet:)).flatMap { $0.isEmpty ? nil : $0 }
        if let g = file.resource(PSDExtras.guidesResource) { doc.guides = PSDExtras.guides(g) }
        PSDExtras.readPaths(file, into: &doc)
        if let n = file.globalBlocks.first(where: { $0.key == PSDNotes.blockKey }) { doc.notes = PSDNotes.notes(n.data) }
        if let c = file.resource(PSDNotes.countsResource) { doc.counts = PSDNotes.counts(c) }
        if let s = file.resource(PSDSlices.resourceID) { doc.slices = PSDSlices.read(s) }
        return PSDImport.Result(document: doc, warnings: [])
    }
}
