import CoreImage
import Foundation
import ImageIO

/// Makes the file the other program opens, and puts it in the library.
public enum ExternalEdit {
    /// What can be edited: of a RAW, only a copy with the adjustments.
    public static func choices(_ item: PhotoItem) -> [ExternalEditWhat] {
        item.isVideo ? [] : item.isRAW ? [.copyWithAdjustments] : ExternalEditWhat.allCases
    }

    public struct Prepared: Sendable, Equatable {
        /// What the other program opens.
        public var file: URL
        public var what: ExternalEditWhat
        /// The original's marks to save (it joined a stack); nil when nothing about it changed.
        public var original: LibraryMetadata?
        public var isNew: Bool { what != .original }
    }

    /// `<name>-Edit.tif` beside the original, or `-Edit-2`, `-Edit-3`… when that's taken.
    static func destination(for item: PhotoItem, options o: ExternalFileOptions, ext: String, index: Int = 0, total: Int = 1, taken: (URL) -> Bool = Sidecar.isNameTaken) -> URL {
        var naming = ExportOptions()
        naming.naming = o.naming
        let stem = o.naming.render(ExportNaming.facts(item, options: naming, index: index, total: total, size: o.naming.needsSize ? PhotoInfo.read(item.master).pixelSize ?? .zero : nil))
        let dir = item.master.deletingLastPathComponent()
        var u = dir.appendingPathComponent(stem + "." + ext), n = 2
        // a RAW's name alone would make the copy its JPEG partner
        while taken(u) || stem.caseInsensitiveCompare(item.displayName) == .orderedSame && n == 2 { u = dir.appendingPathComponent("\(stem)-\(n).\(ext)"); n += 1 }
        return u
    }

    /// Makes the copy (or checks that the original may be edited). `marks`: what the library shows for
    /// the photo. The new file gets the original's rating, flag, label and keywords, and with `stack`
    /// goes on top of it.
    public static func prepare(_ item: PhotoItem, settings e: EditSettings, marks: LibraryMetadata, what: ExternalEditWhat, options: ExternalFileOptions,
                               stack: Bool, index: Int = 0, total: Int = 1) throws -> Prepared {
        let o = options.checked
        if item.isVideo { throw ExternalEditError.video(item.master.lastPathComponent) }
        guard choices(item).contains(what) else { throw ExternalEditError.raw(item.master.lastPathComponent) }
        guard FileManager.default.fileExists(atPath: item.master.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.master.path]) }
        if what == .original { return Prepared(file: item.master, what: what) }
        let out = destination(for: item, options: o, ext: what == .copy ? item.master.pathExtension : o.format.fileExtension, index: index, total: total)
        do {
            if what == .copy {
                try SafeFiles.replacing(out) { try FileManager.default.copyItem(at: item.master, to: $0) }
                FileHygiene.dropAppleDouble(for: out)
                try FillStore.copyFills(of: e, from: item.id, to: out)
                if !e.isDefault { try Sidecar.save(e, snapshots: [], for: out) }           // it looks the same here
            } else {
                try FileHygiene.write(try render(item, settings: e, options: o), to: out)
            }
            let (orig, new) = Enhance.metadata(original: marks, stack: stack, stackID: UUID().uuidString)
            if !new.isEmpty { try Sidecar.saveMetadata(new, for: out) }
            return Prepared(file: out, what: what, original: stack ? orig : nil)
        } catch {
            for u in [out, Sidecar.url(for: out)] { try? FileManager.default.removeItem(at: u) }       // ours: the name was free
            throw error
        }
    }

    /// The same for photon-cli and MCP, which save the original's stack too.
    public static func prepareAndSave(_ item: PhotoItem, settings e: EditSettings, what: ExternalEditWhat, options: ExternalFileOptions, stack: Bool) throws -> Prepared {
        let p = try prepare(item, settings: e, marks: LibraryMetadataXMP.shown(for: item.id), what: what, options: options, stack: stack)
        if let s = p.original?.stack {
            try FileLock.hold(Sidecar.url(for: item.id)) {
                var m = LibraryMetadataXMP.shown(for: item.id)
                m.stack = s
                try Sidecar.saveMetadata(m, for: item.id)
            }
        }
        return p
    }

    // MARK: The file

    /// The photo with its edits, flat, as the options say.
    static func render(_ item: PhotoItem, settings e: EditSettings, options o: ExternalFileOptions) throws -> Data {
        var x = ExportOptions()
        x.format = o.format == .jpeg ? .jpeg : .tiff
        x.quality = o.quality; x.colorProfile = o.colorSpace; x.bitDepth = o.bits; x.resolution = o.resolution
        // the copy stays in the library beside the original, so it says everything the original does
        let made = try Exporter(options: x, privacy: .init(places: [])).make(ExportJob(item: item, settings: e)) { cg, meta in
            let cg = opaque(cg)
            switch o.format {
            case .jpeg: return ImageWriter.encode(cg, format: .jpeg, quality: o.quality, metadata: meta)
            case .tiff: return ImageWriter.encode(cg, format: .tiff, quality: 100, metadata: meta, tiffCompression: o.compression.tag)
            case .psd: return FlatPSD.data(cg, metadata: meta, resolution: o.resolution)
            }
        }
        guard let d = made.data, !d.isEmpty else { throw ExternalEditError.failed(made.result.error ?? "\(item.master.lastPathComponent) couldn't be written.") }
        return d
    }

    /// The same pixels without an alpha channel.
    static func opaque(_ cg: CGImage) -> CGImage {
        guard cg.bitsPerPixel == cg.bitsPerComponent * 4, [.premultipliedLast, .last].contains(cg.alphaInfo), let p = cg.dataProvider, let s = cg.colorSpace else { return cg }
        let info = CGBitmapInfo(rawValue: cg.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)
        return CGImage(width: cg.width, height: cg.height, bitsPerComponent: cg.bitsPerComponent, bitsPerPixel: cg.bitsPerPixel, bytesPerRow: cg.bytesPerRow, space: s, bitmapInfo: info,
                       provider: p, decode: nil, shouldInterpolate: false, intent: cg.renderingIntent) ?? cg
    }
}

/// A PSD with no layers: Photoshop opens it as its Background.
enum FlatPSD {
    static func data(_ cg: CGImage, metadata: [CFString: Any], resolution: Double) -> Data? {
        let w = cg.width, h = cg.height, wide = cg.bitsPerComponent == 16
        guard w <= PSDFile.maxSide, h <= PSDFile.maxSide, [8, 16].contains(cg.bitsPerComponent), cg.bitsPerPixel == cg.bitsPerComponent * 4,
              let px = cg.dataProvider?.data as Data?, px.count >= cg.bytesPerRow * (h - 1) + w * cg.bitsPerPixel / 8 else { return nil }
        let little = cg.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little
        var planes = (0..<3).map { _ in PSDChannelBuilder(rows: h) }
        let sample = wide ? 2 : 1
        var row = [UInt8](repeating: 0, count: w * sample)
        px.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            for c in 0..<3 {
                for y in 0..<h {
                    var p = base + (y * cg.bytesPerRow + c * sample), x = 0
                    if wide {
                        let hi = little ? 1 : 0
                        while x < w { row[2 &* x] = p[hi]; row[2 &* x &+ 1] = p[1 &- hi]; p += 8; x &+= 1 }
                    } else {
                        while x < w { row[x] = p.pointee; p += 4; x &+= 1 }
                    }
                    row.withUnsafeBufferPointer { planes[c].append($0) }
                }
            }
        }
        var f = PSDFile(width: w, height: h)
        f.depth = wide ? 16 : 8
        var res = PSDBytes(), version = PSDBytes()
        let fixed = UInt32(resolution * 65536)
        res.u32(fixed); res.u16(1); res.u16(1); res.u32(fixed); res.u16(1); res.u16(1)
        version.u32(1); version.u8(1); version.unicode("Photon"); version.unicode("Photon"); version.u32(1)
        f.resources = [(0x03ED, res.data), (0x0421, version.data)]
        if let icc = cg.colorSpace?.copyICCData() as Data? { f.resources.append((0x040F, icc)) }
        f.resources.append((0x0422, ImageWriter.exifBlock(metadata) ?? PSDExport.exifResolution(resolution)))
        if let xmp = ImageWriter.xmpPacket(metadata, size: CGSize(width: w, height: h)) { f.resources.append((0x0424, xmp)) }
        let out = MappedBytes()
        out.reserve(2 + planes.reduce(0) { $0 + $1.counts.count * 2 + $1.packed.count })
        out.u16(1)
        for p in planes { out.counts(p.counts, wide: false) }
        for p in planes { out.append(p.packed) }
        f.composite = out.data()
        guard f.composite.count < PSDFile.maxBytes else { return nil }
        return f.write()
    }
}
