import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// File ▸ Automate ▸ Merge to HDR Pro: a bracket as one document, 32 Bits/Channel with all of its light, or 8 or 16 toned by HDR Toning.
/// The merging is Photo Merge's (`HDRMerge`); what comes out is a document instead of a DNG.
public struct HDRPro: Codable, Equatable, Sendable {
    /// Attempt to Automatically Align Source Images.
    public var align = true
    public var removeGhosts = false
    /// Remove Ghosts: the photo whose moving things stay (the green frame), in the photos' order; nil: the middle exposure.
    public var base: Int?
    /// Mode.
    public var bits = 32
    /// Below 32 bits.
    public var toning = HDRToning()
    /// Set White Point Preview at 32 bits, stops: how the document is shown, not what's in it.
    public var whitePoint = 0.0
    public init() {}

    /// The merged light, as bright as the middle exposure (1 = where that one's white is).
    public struct Light: @unchecked Sendable {
        public let image: CIImage
        /// Each photo's exposure next to the middle one's, stops, in the photos' order.
        public let exposures: [Double]
        /// The photo the others are aligned onto and Remove Ghosts goes by.
        public let base: Int
        public let middle: Int
        /// Brightest over darkest, stops.
        public let range: Double
        let space: DocColorSpace
        let ppi: Double?
    }

    /// `edge`: the long edge of a preview; nil: full size.
    public func light(_ photos: [URL], edge: CGFloat? = nil, cancelled: () -> Bool = { false }) throws -> Light {
        try light(photos.map(MergeSource.asShown), edge: edge, cancelled: cancelled)
    }

    public func light(_ sources: [MergeSource], edge: CGFloat? = nil, cancelled: () -> Bool = { false }) throws -> Light {
        var o = HDRMergeOptions()
        o.autoAlign = align
        o.deghost = removeGhosts ? .medium : .none
        let r = try HDRMerge.merge(sources, options: o, maxDimension: edge, reference: removeGhosts ? base : nil, cancelled: cancelled)
        let mid = sources[r.middleIndex], g = r.frames[r.middleIndex].gain
        let p = mid.properties
        let space = (mid.isRAW ? nil : CGImageSourceCreateWithURL(mid.url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil)?.colorSpace })
            .flatMap { $0.copyICCData() as Data? }.flatMap(DocColorSpace.matching(icc:)).flatMap { $0.isRGB ? $0 : nil }
        return Light(image: r.image, exposures: r.frames.map { $0.gain > 0 ? log2(g / $0.gain) : 0 }, base: r.referenceIndex, middle: r.middleIndex, range: r.evRange,
                     space: space ?? .workingRGB, ppi: (p[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue)
    }

    /// The merged document: one Background.
    public func document(_ photos: [URL], into package: DocumentPackage, cancelled: () -> Bool = { false }) throws -> (document: PhotonDocument, light: Light) {
        let l = try light(photos, cancelled: cancelled)
        guard let p = try FloatFiles.pixels(of: l.image) else { throw PhotoMergeError.cantAlign("the photos have no part in common.") }
        if cancelled() { throw PhotoMergeError.cancelled }
        let once = CIImage(cgImage: p.image)
        if bits == 32 {
            guard var d = try FloatFiles.document(of: once, space: l.space, ppi: l.ppi, into: package) else { throw PixelAdjustError.failed("Couldn't make the document.") }
            if whitePoint != 0 { d.canvas.floatPreview = FloatPreview(exposure: whitePoint) }
            return (d, l)
        }
        let c = DocCanvas(width: p.image.width, height: p.image.height, ppi: l.ppi.flatMap { $0 >= 1 && $0 <= 10_000 ? $0 : nil } ?? 72, colorSpace: l.space, bitDepth: DocCanvas.validDepth(bits))
        guard let cg = DocumentColorProfile.convertedBitmap(toning.apply(to: once), c.pixelFormat, dither: true, gray: false) else {
            throw PixelAdjustError.failed("Couldn't tone the picture.")
        }
        var bg = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(image: cg, format: c.pixelFormat), name: DocumentFactory.backgroundName, canvas: c)
        DocumentFactory.lockAsBackground(&bg)
        return (PhotonDocument(canvas: c, layers: [bg]), l)
    }
}

extension HDRToning.Measure {
    /// How many of the picture's pixels have each brightness, in `bins` equal steps over `range` (stops from white); the fullest is 1.
    public func histogram(_ range: ClosedRange<Double>, bins: Int) -> [Double] {
        var n = [Double](repeating: 0, count: max(1, bins))
        let k = Double(n.count) / (range.upperBound - range.lowerBound)
        for s in stops { n[min(max(Int((Double(s) - range.lowerBound) * k), 0), n.count - 1)] += 1 }
        let top = n.max() ?? 0
        return top > 0 ? n.map { $0 / top } : n
    }
}

// MARK: - Presets

/// A saved set of HDR Toning's settings. HDR Toning and Merge to HDR Pro share them, as in Photoshop.
public struct HDRToningPreset: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var toning: HDRToning
    public var id: String { name.lowercased() }
    public init(name: String, toning: HDRToning) { self.name = name; self.toning = toning }

    private static func made(_ n: String, _ edit: (inout HDRToning) -> Void) -> HDRToningPreset {
        var t = HDRToning()
        edit(&t)
        return HDRToningPreset(name: n, toning: t)
    }
    /// What comes with Photon. Photoshop's own are Adobe's, so these are Photon's, with names of their own.
    public static let builtIn: [HDRToningPreset] = [
        made("Default") { _ in },
        made("Natural") { $0.radius = 120; $0.strength = 0.6; $0.detail = 10; $0.vibrance = 10; $0.saturation = 5; $0.smoothEdges = true },
        made("Interior with Windows") { $0.radius = 200; $0.strength = 0.8; $0.detail = 15; $0.shadow = 25; $0.highlight = -40; $0.vibrance = 10; $0.saturation = 0; $0.smoothEdges = true },
        made("Crisp Detail") { $0.radius = 60; $0.strength = 0.8; $0.detail = 120 },
        made("Soft Light") { $0.radius = 250; $0.strength = 1.2; $0.detail = -15; $0.gamma = 1.1; $0.smoothEdges = true },
        made("Painted Look") { $0.radius = 90; $0.strength = 2.5; $0.detail = 220; $0.vibrance = 40; $0.saturation = 35 },
        made("Black and White") { $0.radius = 80; $0.detail = 70; $0.saturation = -100; $0.vibrance = 0 },
    ]
}

/// The saved toning presets, in one file beside Photon's other ones.
public struct HDRToningPresetStore: Sendable {
    public let file: URL
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("HDR Toning Presets.json") }
    public init(file: URL = HDRToningPresetStore.defaultFile) { self.file = file }

    public enum Failure: LocalizedError, Equatable {
        case noName, builtIn(String), notFound(String)
        public var errorDescription: String? {
            switch self {
            case .noName: "Give the preset a name."
            case .builtIn(let n): "“\(n)” comes with Photon and stays as it is; use another name."
            case .notFound(let n): "There's no HDR Toning preset “\(n)”."
            }
        }
    }
    private struct Document: Codable { var presets: [HDRToningPreset] = [] }

    /// The ones saved here, by name.
    public func saved() -> [HDRToningPreset] {
        guard let d = try? Data(contentsOf: file), let all = try? JSONDecoder().decode(Document.self, from: d) else { return [] }
        return all.presets.map { HDRToningPreset(name: $0.name, toning: $0.toning.clamped) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    public func all() -> [HDRToningPreset] { HDRToningPreset.builtIn + saved() }
    public func find(_ name: String) throws -> HDRToningPreset {
        let k = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let p = all().first(where: { $0.id == k }) else { throw Failure.notFound(name) }
        return p
    }
    /// Saves it, over one of the same name.
    public func save(_ p: HDRToningPreset) throws {
        let n = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw Failure.noName }
        guard !HDRToningPreset.builtIn.contains(where: { $0.id == n.lowercased() }) else { throw Failure.builtIn(n) }
        try change { $0.removeAll { $0.id == n.lowercased() }; $0.append(HDRToningPreset(name: n, toning: p.toning.clamped)) }
    }
    public func delete(_ name: String) throws {
        let p = try find(name)
        guard saved().contains(where: { $0.id == p.id }) else { throw Failure.builtIn(p.name) }
        try change { $0.removeAll { $0.id == p.id } }
    }
    @discardableResult
    func change<T>(_ edit: (inout [HDRToningPreset]) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var d = Document(presets: saved())
            let r = try edit(&d.presets)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(d), to: file, replacing: Document.self)
            return r
        }
    }
}

extension HDRPro {
    /// A small picture of a photo for the dialog's strip, turned as the library shows it.
    public static func thumbnail(_ url: URL, edge: CGFloat) -> CGImage? {
        guard let i = SourceImage.thumbnail(url, maxPixel: edge) else { return nil }
        let t = Pipeline.turn(i, Sidecar.peek(for: url)?.quarterTurns ?? 0)
        return MergePixels.context.createCGImage(t, from: t.extent)
    }

    /// The dialog's preview: the merged light worked out once, small, then shown with each change of the settings.
    public struct Proxy: @unchecked Sendable {
        public let light: Light
        public let measure: HDRToning.Measure
        let picture: CIImage
        /// Full-size px per px of the picture.
        let size: CGFloat

        public init(_ light: Light, full: CGSize) {
            self.light = light
            picture = MergePixels(light.image).ciImage()
            measure = HDRToning.Measure(picture)
            size = max(1, max(full.width, full.height) / max(picture.extent.width, picture.extent.height, 1))
        }

        public func shown(_ o: HDRPro) -> CGImage? {
            let i = o.bits == 32 ? ToneKernels.cut(FloatPreview(exposure: o.whitePoint).shown(picture)) : o.toning.apply(to: picture, measure, size: size)
            return MergePixels.context.createCGImage(i, from: picture.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        }
    }
}
