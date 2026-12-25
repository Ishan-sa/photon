import CoreGraphics
import CoreImage
import Foundation

// The Channels panel's Split Channels and Merge Channels.
//
// - Split: every channel of a flattened document becomes a Grayscale document of its own, named after
//   the original and the channel. The numbers stay as they are (red 200 is grey 200), whatever the
//   profile: the new documents have the working grey one.
// - Merge: three flattened Grayscale documents of one size become the red, green and blue of a new RGB
//   document, in the working RGB profile, again number for number. Splitting a document and merging
//   its channels gives its own numbers back, at 16 bits too.
//
// A Background nobody has painted on since it was made is read from its stored bitmap: the renderer
// works in half floats, which are coarser than 16-bit integers.

public enum ChannelDocuments {
    public enum Failure: LocalizedError, Equatable {
        case notFlat(String), oneChannel, notGray(String), sizes, failed
        public var errorDescription: String? {
            switch self {
            case .notFlat(let what): "\(what) needs a flattened document: only a Background layer. Layer ▸ Flatten Image makes one."
            case .oneChannel: "The document has only one channel, so there is nothing to split."
            case .notGray(let name): "“\(name)” isn't a flattened Grayscale document, so it can't be merged as a channel."
            case .sizes: "Merge Channels needs documents of the same size in pixels."
            case .failed: "Couldn't read the document's pixels."
            }
        }
    }

    /// Only a Background, showing: what Photoshop calls flattened.
    public static func isFlat(_ doc: PhotonDocument) -> Bool { doc.layers.count == 1 && doc.layers[0].isBackground && doc.layers[0].visible }

    /// A channel of its own to be: the colour channels (Gray in a Grayscale document), then the alphas.
    public struct Part: Equatable, Sendable {
        public var name: String
        /// Which of the picture's numbers; nil for an alpha channel.
        var color: Int?
        var alpha: UUID?
    }

    public static func parts(of doc: PhotonDocument) -> [Part] {
        let colors = doc.canvas.isGray ? ["Gray"] : doc.canvas.isCMYK ? ["Cyan", "Magenta", "Yellow", "Black"] : doc.canvas.isLab ? ["Lightness", "a", "b"] : ["Red", "Green", "Blue"]
        return colors.enumerated().map { Part(name: $1, color: $0) } + doc.savedSelections.map { Part(name: $0.name, alpha: $0.id) }
    }

    public static func canSplit(_ doc: PhotonDocument) -> Bool { isFlat(doc) && parts(of: doc).count > 1 }

    /// "Kitchen_Red", one name per part, all different.
    public static func names(_ parts: [Part], of title: String) -> [String] {
        var used: Set<String> = []
        return parts.map { p in
            let base = "\(title)_\(p.name)"
            let name = (1...).lazy.map { $0 == 1 ? base : "\(base) \($0)" }.first { !used.contains($0.lowercased()) }!
            used.insert(name.lowercased())
            return name
        }
    }

    /// Split Channels: a Grayscale document for each of `parts(of:)`, each in a package from `package`.
    public static func split(_ doc: PhotonDocument, renderer: DocumentRenderer, into package: (Int) throws -> DocumentPackage) throws -> [(doc: PhotonDocument, package: DocumentPackage)] {
        guard isFlat(doc) else { throw Failure.notFlat("Split Channels") }
        guard !doc.canvas.isFloat else { throw FloatDocumentError.command("Split Channels") }
        let parts = parts(of: doc), c = doc.canvas
        guard parts.count > 1 else { throw Failure.oneChannel }
        let canvas = DocCanvas(width: c.width, height: c.height, ppi: c.ppi, colorSpace: .workingGray, bitDepth: c.bitDepth)
        let px = try Pixels(doc, renderer)
        return try parts.enumerated().map { n, part in
            let to = try package(n)
            let image: CGImage?
            if let i = part.color {
                image = make(canvas) { (y: Int, x: Int, _: Int) in px[x, y, i] }
            } else {
                guard let s = part.alpha.flatMap({ doc.alpha($0) }) else { throw ChannelError.missing }
                let v = DocumentChannels.values(s, in: doc, package: renderer.package), step: UInt16 = c.bitDepth == 16 ? 257 : 1
                image = v.pixels.withUnsafeBufferPointer { b in
                    nonisolated(unsafe) let from = b
                    return make(canvas) { (y: Int, x: Int, _: Int) in UInt16(from[y * v.width + x]) * step }
                }
            }
            return (try document(canvas, image, into: to), to)
        }
    }

    public typealias Source = (doc: PhotonDocument, renderer: DocumentRenderer, name: String)

    /// Merge Channels ▸ RGB Color: `red`, `green` and `blue`'s greys as the channels of one document.
    public static func merge(red: Source, green: Source, blue: Source, into package: DocumentPackage) throws -> PhotonDocument {
        let all = [red, green, blue], first = red.doc.canvas
        for s in all where !canMerge(s.doc) { throw Failure.notGray(s.name) }
        guard all.allSatisfy({ $0.doc.canvas.width == first.width && $0.doc.canvas.height == first.height }) else { throw Failure.sizes }
        let bits = all.map(\.doc.canvas.bitDepth).max()!
        let canvas = DocCanvas(width: first.width, height: first.height, ppi: first.ppi, colorSpace: .workingRGB, bitDepth: bits)
        let px = try all.map { try Pixels($0.doc, $0.renderer) }
        let step = px.map { UInt16($0.bits < bits ? 257 : 1) }
        return try document(canvas, make(canvas) { y, x, c in px[c][x, y, 0] * step[c] }, into: package)
    }

    /// Merge Channels ▸ CMYK Color: four greys as the inks of one document (black is all of an ink), in
    /// the working CMYK profile.
    public static func merge(cyan: Source, magenta: Source, yellow: Source, black: Source, into package: DocumentPackage) throws -> PhotonDocument {
        let all = [cyan, magenta, yellow, black], first = cyan.doc.canvas
        for s in all where !canMerge(s.doc) { throw Failure.notGray(s.name) }
        guard all.allSatisfy({ $0.doc.canvas.width == first.width && $0.doc.canvas.height == first.height }) else { throw Failure.sizes }
        let bits = all.map(\.doc.canvas.bitDepth).max()!, w = first.width
        let canvas = DocCanvas(width: w, height: first.height, ppi: first.ppi, colorSpace: .workingCMYK, bitDepth: bits)
        let px = try all.map { try Pixels($0.doc, $0.renderer) }
        guard let b = InkBitmap.make(w, first.height, bits: bits, ink: { i, c in 65535 - Int(px[c][i % w, i / w, 0]) * (px[c].bits == 8 ? 257 : 1) }) else { throw Failure.failed }
        var bg = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(ink: b), name: DocumentFactory.backgroundName, canvas: canvas)
        bg.isBackground = true
        return PhotonDocument(canvas: canvas, layers: [bg])
    }

    /// Merge Channels ▸ Lab Color: three greys as Lightness, a and b.
    public static func merge(lightness: Source, a: Source, b: Source, into package: DocumentPackage) throws -> PhotonDocument {
        let all = [lightness, a, b], first = lightness.doc.canvas
        for s in all where !canMerge(s.doc) { throw Failure.notGray(s.name) }
        guard all.allSatisfy({ $0.doc.canvas.width == first.width && $0.doc.canvas.height == first.height }) else { throw Failure.sizes }
        let bits = all.map(\.doc.canvas.bitDepth).max()!, w = first.width
        let canvas = DocCanvas(width: w, height: first.height, ppi: first.ppi, colorSpace: .lab, bitDepth: bits)
        let px = try all.map { try Pixels($0.doc, $0.renderer) }
        guard let made = InkBitmap.make(w, first.height, bits: bits, ink: { i, c in 65535 - Int(px[c][i % w, i / w, 0]) * (px[c].bits == 8 ? 257 : 1) }, lab: true) else { throw Failure.failed }
        var bg = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(ink: made), name: DocumentFactory.backgroundName, canvas: canvas)
        bg.isBackground = true
        return PhotonDocument(canvas: canvas, layers: [bg])
    }

    public static func canMerge(_ doc: PhotonDocument) -> Bool { doc.canvas.isGray && isFlat(doc) }

    // MARK: Pixels

    private static func document(_ canvas: DocCanvas, _ image: CGImage?, into package: DocumentPackage) throws -> PhotonDocument {
        guard let image else { throw Failure.failed }
        var bg = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(image: image, format: canvas.pixelFormat), name: DocumentFactory.backgroundName, canvas: canvas)
        bg.isBackground = true
        return PhotonDocument(canvas: canvas, layers: [bg])
    }

    /// An opaque bitmap in the canvas's format from its numbers, asked for by row, column and channel.
    private static func make(_ canvas: DocCanvas, _ value: (Int, Int, Int) -> UInt16) -> CGImage? {
        let w = canvas.width, h = canvas.height, bits = canvas.bitDepth, gray = canvas.isGray, row = w * 4 * bits / 8
        let buf = MappedBytes()
        buf.resize(to: row * h)
        guard let base = buf.base else { return nil }
        func fill<T: FixedWidthInteger>(_: T.Type) {
            DocumentPixels.rows(h, width: w) { y in
                let p = UnsafeMutableRawPointer(base).advanced(by: y * row).assumingMemoryBound(to: T.self)
                for x in 0..<w {
                    let q = p + x * 4, v = T(truncatingIfNeeded: value(y, x, 0))
                    q[0] = v
                    q[1] = gray ? v : T(truncatingIfNeeded: value(y, x, 1))
                    q[2] = gray ? v : T(truncatingIfNeeded: value(y, x, 2))
                    q[3] = T.max
                }
            }
        }
        bits == 16 ? fill(UInt16.self) : fill(UInt8.self)
        guard let provider = CGDataProvider(data: buf.data() as CFData) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: row, space: canvas.colorSpace.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A flattened document's numbers, at its depth.
    struct Pixels: @unchecked Sendable {
        let bits: Int
        private let ctx: CGContext?, base: UnsafeMutableRawPointer, row: Int
        /// A CMYK document's C, M, Y, K, 65535 = all the ink.
        private let inks: [UInt16]

        init(_ doc: PhotonDocument, _ renderer: DocumentRenderer) throws {
            let c = doc.canvas, rect = CGRect(x: 0, y: 0, width: c.width, height: c.height)
            bits = c.bitDepth
            if c.hasPlanes {
                let l = doc.layers[0]
                var own: InkBitmap?
                if case .paint(let p) = l.content, let id = p.bitmapAssetID, p.items.isEmpty, l == Self.plain(l, p, c) { own = renderer.package.inkBitmap(id) }
                if let o = own, o.cmy.width != c.width || o.cmy.height != c.height { own = nil }
                guard let v = (own ?? renderer.ink(doc).bitmap(bits: bits))?.cmyk(bits: 16, alpha: false, onWhite: true) else { throw Failure.failed }
                inks = v; ctx = nil; row = c.width; base = UnsafeMutableRawPointer(bitPattern: 1)!
                return
            }
            inks = []
            var image = Self.stored(doc, renderer.package)
            if image == nil {
                let white = CIImage(color: .white).cropped(to: rect)
                image = DocumentPixels.cgImage(renderer.render(doc, scale: 1).composited(over: white).cropped(to: rect), c.pixelFormat)
            }
            // drawn in its own space, nothing is matched and the numbers stay
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
            guard let image, let ctx = CGContext(data: nil, width: c.width, height: c.height, bitsPerComponent: bits, bytesPerRow: 0,
                                                 space: image.colorSpace ?? c.colorSpace.cgSpace, bitmapInfo: info), let data = ctx.data else { throw Failure.failed }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: rect)
            self.ctx = ctx; base = data; row = ctx.bytesPerRow
        }

        /// The Background's own bitmap, when that is all it is.
        private static func stored(_ doc: PhotonDocument, _ package: DocumentPackage) -> CGImage? {
            let l = doc.layers[0], c = doc.canvas
            guard case .paint(let p) = l.content, let id = p.bitmapAssetID, p.items.isEmpty, p.width == c.width, p.height == c.height,
                  l == plain(l, p, c), let cg = package.bitmap(id), cg.width == c.width, cg.height == c.height, cg.bitsPerComponent == c.bitDepth,
                  let cs = cg.colorSpace, cs.model == .rgb, DocColorSpace.matching(cs) == c.colorSpace else { return nil }
            return cg
        }

        /// The layer with nothing done to it.
        private static func plain(_ l: DocLayer, _ p: PaintContent, _ c: DocCanvas) -> DocLayer {
            var o = DocumentLayerOps.bitmapLayer(asset: p.bitmapAssetID ?? "", name: l.name, canvas: c)
            o.id = l.id; o.isBackground = true; o.locks = l.locks; o.colorLabel = l.colorLabel
            return o
        }

        subscript(x: Int, y: Int, c: Int) -> UInt16 {
            if ctx == nil {                                      // as a grey: white is no ink
                let v = 65535 - inks[(y * row + x) * 4 + c]
                return bits == 16 ? v : UInt16((Int(v) + 128) / 257)
            }
            let p = base + y * row
            return bits == 16 ? p.assumingMemoryBound(to: UInt16.self)[x * 4 + c] : UInt16(p.assumingMemoryBound(to: UInt8.self)[x * 4 + c])
        }
    }
}
