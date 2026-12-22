import CoreGraphics
import Foundation

// The smaller things a PSD carries besides layers and pixels, both ways: layer locks ('lspf'),
// colour labels ('lclr'), guides (image resource 1032), saved paths (2000…2997) and the Work Path
// (1025). Layouts from Adobe's Photoshop File Formats Specification ("Image Resource IDs",
// "Additional Layer Information").

enum PSDExtras {
    // MARK: Layer locks and colour labels

    /// 'lspf' and 'lclr' for a layer (none when it has neither).
    static func blocks(_ l: DocLayer) -> [PSDFile.Block] {
        var out: [PSDFile.Block] = []
        if l.locks.any {
            var v: UInt32 = 0
            if l.locks.transparency { v |= 1 }
            if l.locks.pixels { v |= 2 }
            if l.locks.position { v |= 4 }
            if l.locks.all { v |= 0x8000_0007 }               // every lock, and the Lock All bit
            var b = PSDBytes(); b.u32(v)
            out.append(PSDFile.Block(key: "lspf", data: b.data))
        }
        if l.colorLabel != .none, let i = LayerColorLabel.allCases.firstIndex(of: l.colorLabel) {
            var b = PSDBytes(); b.u16(UInt16(i)); b.zeros(6)
            out.append(PSDFile.Block(key: "lclr", data: b.data))
        }
        return out
    }

    static func read(_ rec: PSDLayerRecord, into l: inout DocLayer) {
        if let d = rec.block("lspf") {
            var c = PSDCursor(d)
            let v = (try? c.u32()) ?? 0
            if v & 0x8000_0000 != 0 { l.locks.all = true } else {
                l.locks.transparency = v & 1 != 0; l.locks.pixels = v & 2 != 0; l.locks.position = v & 4 != 0
            }
        } else if rec.flags & 1 != 0, !l.isGroup {
            l.locks.transparency = true
        }
        if let d = rec.block("lclr") {
            var c = PSDCursor(d)
            if let i = try? c.u16(), Int(i) < LayerColorLabel.allCases.count { l.colorLabel = LayerColorLabel.allCases[Int(i)] }
        }
    }

    // MARK: Guides

    static let guidesResource = 0x0408

    static func guides(_ doc: PhotonDocument) -> [(id: Int, data: Data)] {
        guard !doc.guides.isEmpty else { return [] }
        var b = PSDBytes()
        b.u32(1); b.u32(576); b.u32(576); b.u32(UInt32(doc.guides.count))
        for g in doc.guides { b.i32(Int((g.position * 32).rounded())); b.u8(g.vertical ? 0 : 1) }
        return [(guidesResource, b.data)]
    }

    static func guides(_ d: Data) -> [DocGuide] {
        var c = PSDCursor(d)
        guard (try? c.skip(12)) != nil, let n = try? c.u32() else { return [] }
        var out: [DocGuide] = []
        for _ in 0..<min(Int(n), 10_000) {
            guard let p = try? c.i32(), let dir = try? c.u8() else { break }
            out.append(DocGuide(vertical: dir == 0, position: Double(p) / 32))
        }
        return out
    }

    // MARK: Paths

    static let workPathResource = 0x0401
    static let firstPathResource = 2000, lastPathResource = 2997

    /// The Work Path and the saved paths, whose names are their resources' names.
    static func paths(_ doc: PhotonDocument) -> [(id: Int, name: String, data: Data)] {
        let w = doc.canvas.width, h = doc.canvas.height
        var out: [(id: Int, name: String, data: Data)] = []
        if let p = doc.workPath, !p.isEmpty { out.append((workPathResource, "", PSDVectorPath.records(p, width: w, height: h))) }
        for (i, p) in doc.paths.prefix(lastPathResource - firstPathResource + 1).enumerated() where !p.path.isEmpty {
            out.append((firstPathResource + i, p.name, PSDVectorPath.records(p.path, width: w, height: h)))
        }
        return out
    }

    static func readPaths(_ f: PSDFile, into doc: inout PhotonDocument) {
        for r in f.resources {
            if r.id == workPathResource {
                let p = PSDVectorPath.read(r.data, width: f.width, height: f.height)
                if !p.isEmpty { doc.workPath = p }
            } else if (firstPathResource...lastPathResource).contains(r.id) {
                let p = PSDVectorPath.read(r.data, width: f.width, height: f.height)
                let name = f.resourceNames[r.id] ?? ""
                if !p.isEmpty { doc.paths.append(NamedPath(name: name.isEmpty ? "Path \(doc.paths.count + 1)" : name, path: p)) }
            }
        }
    }

    // MARK: Colours

    /// The document's own numbers for a value's colours (Photoshop's descriptors hold those), and back.
    static func numbers<T: Codable>(_ v: T, _ space: DocColorSpace) -> T {
        space == .sRGB ? v : (try? DocumentColorProfile.recolour(v) { DocumentPixels.documentNumbers($0, in: space) }) ?? v
    }
    static func colours<T: Codable>(_ v: T, _ space: DocColorSpace) -> T {
        space == .sRGB ? v : (try? DocumentColorProfile.recolour(v) { DocumentPixels.compositorColor($0, from: space) }) ?? v
    }
}
