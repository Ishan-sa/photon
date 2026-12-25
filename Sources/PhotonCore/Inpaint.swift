import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Engines

/// Something that fills the white part of `mask` in `image` (both the same size, sRGB).
/// Content-Aware Fill, the local AI model and cloud services all implement this.
public protocol InpaintEngine: Sendable {
    var id: String { get }
    var name: String { get }
    /// Whether a text prompt does anything ("add a lamp"). Remove works without one.
    var acceptsPrompt: Bool { get }
    /// The square size the engine works best at; the area around the selection is scaled to it.
    var workingSize: Int { get }
    /// True if the engine needs exactly `workingSize` (most AI models); false = it can work on a
    /// smaller area at its own size, never scaled up.
    var needsExactSize: Bool { get }
    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage
}

public enum InpaintError: Error, LocalizedError {
    case emptySelection
    case engine(String)
    case badResult
    public var errorDescription: String? {
        switch self {
        case .emptySelection: "Paint over what you want to remove first."
        case .engine(let m): m
        case .badResult: "The fill came back in a form Photon couldn't use."
        }
    }
}

// MARK: - Fill patches (stored next to the photo)

/// A filled area on a Retouch layer: an RGBA image (alpha = the feathered selection) placed
/// at `x, y, w, h` (normalised, top-left origin) on the warped photo before crop.
public struct FillPatch: Codable, Equatable, Hashable, Sendable {
    public var file: String
    public var x, y, w, h: Double
    public var engine: String
    public var prompt: String?
    /// Clockwise quarter turns applied to the image since it was made (the photo was rotated).
    public var turns: Int = 0
    public init(file: String, x: Double, y: Double, w: Double, h: Double, engine: String, prompt: String? = nil) {
        self.file = file; self.x = x; self.y = y; self.w = w; self.h = h; self.engine = engine; self.prompt = prompt
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        x = try c.decode(Double.self, forKey: .x); y = try c.decode(Double.self, forKey: .y)
        w = try c.decode(Double.self, forKey: .w); h = try c.decode(Double.self, forKey: .h)
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? ""
        prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        turns = (try? c.decodeIfPresent(Int.self, forKey: .turns)) ?? 0
    }
}

/// Fill images live in a hidden folder beside the photo: `.<photo name>.photon/`.
public enum FillStore {
    public static func folder(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent("." + photo.lastPathComponent + ".photon", isDirectory: true)
    }

    private final class Box: NSObject, @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 32, keepCount: 16)
    nonisolated(unsafe) private static var folders: [String: URL] = [:]
    private static let lock = NSLock()

    /// Tells the renderer which photo's folder to read fills from (keyed by the photo's path).
    public static func register(_ photo: URL) {
        lock.lock(); folders[photo.path] = folder(for: photo); lock.unlock()
    }

    /// Stores a fill image: a PNG, or (a float image: Remove's linear fills) a half-float OpenEXR,
    /// which keeps the pipeline's extended-range linear numbers as they are.
    public static func save(_ cg: CGImage, for photo: URL) throws -> String {
        let dir = folder(for: photo)
        try FileHygiene.makeDirectory(dir)
        let float = cg.bitmapInfo.contains(.floatComponents)
        let name = UUID().uuidString + (float ? ".exr" : ".png")
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, (float ? UTType.exr : UTType.png).identifier as CFString, 1, nil) else {
            throw InpaintError.badResult
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw InpaintError.badResult }
        try FileHygiene.write(data as Data, to: dir.appendingPathComponent(name))
        register(photo)
        return name
    }

    /// A fill image of the given photo (never another photo's).
    static func image(_ file: String, photoPath: String) -> CIImage? {
        let key = "\(photoPath)/\(file)" as NSString
        if let hit = cache.object(forKey: key) { return hit.image }
        let dir = folder(for: URL(fileURLWithPath: photoPath))
        guard let img = CIImage(contentsOf: dir.appendingPathComponent(SafeFiles.plainName(file))) else { return nil }
        cache.setObject(Box(img), forKey: key)
        return img
    }

    /// Deletes fill images no setting refers to any more (call when no undo history needs them).
    public static func collectGarbage(for photo: URL, keeping used: Set<String>) {
        let dir = folder(for: photo)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for f in files where (f.hasSuffix(".png") || f.hasSuffix(".exr")) && !used.contains(f) {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
            FileHygiene.dropAppleDouble(for: dir.appendingPathComponent(f))
        }
        if ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
            try? fm.removeItem(at: dir)
        }
    }

    /// Copies the fill images `settings` use from one photo's folder to another's, for a photo made
    /// from this one that keeps its edits (Enhance). Ones that are gone are skipped.
    public static func copyFills(of settings: EditSettings, from photo: URL, to other: URL) throws {
        let from = folder(for: VirtualCopy.master(of: photo)), to = folder(for: other), fm = FileManager.default
        let names = Set(DocumentFactory.fills(of: settings).map(SafeFiles.plainName)).filter { fm.fileExists(atPath: from.appendingPathComponent($0).path) }
        guard !names.isEmpty else { return }
        try FileHygiene.makeDirectory(to)
        for n in names { try FileHygiene.write(Data(contentsOf: from.appendingPathComponent(n)), to: to.appendingPathComponent(n)) }
        register(other)
    }

    public static func discard(_ file: String, for photo: URL) {
        try? FileManager.default.removeItem(at: folder(for: photo).appendingPathComponent(SafeFiles.plainName(file)))
    }
}

extension Retouch {
    /// Places the fill patches (after the strokes).
    func applyFills(to img: CIImage, photoPath: String?) -> CIImage {
        guard let photoPath else { return img }
        var out = img
        let ext = img.extent
        for f in fills {
            guard var patch = FillStore.image(f.file, photoPath: photoPath) else { continue }
            if f.turns % 4 != 0 { patch = Pipeline.turn(patch, f.turns) }
            let r = CGRect(x: ext.minX + CGFloat(f.x) * ext.width, y: ext.minY + (1 - CGFloat(f.y + f.h)) * ext.height,
                           width: CGFloat(f.w) * ext.width, height: CGFloat(f.h) * ext.height)
            let placed = patch
                .transformed(by: CGAffineTransform(scaleX: r.width / patch.extent.width, y: r.height / patch.extent.height))
                .transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
            out = placed.composited(over: out).cropped(to: ext)
        }
        return out
    }
}

// MARK: - Running a removal

/// The numbers a Remove fill works in and comes back in.
public enum RemovePrecision: Sendable, Equatable {
    /// 8-bit sRGB in and out: an 8-bit sRGB document (exactly as Remove always worked).
    case legacy
    /// A document at its colour space and depth (16 bits, or a wider profile): floats in its
    /// profile, the patch at its precision (`DocumentPackage.addAsset(image:format:)` stores it).
    case document(DocPixelFormat)
    /// Photos mode: the develop pipeline's linear floats (extended range: wide-gamut colours and
    /// highlights above white survive); the patch is half-float linear (an EXR beside the photo).
    case linear
}

public enum Remover {
    nonisolated(unsafe) static let ctx = CIContext(options: [.cacheIntermediates: false])

    /// Fills the area painted by `strokes` on `composite` (the photo as it looks under the new
    /// fill, before crop) and returns the patch image plus where it goes. Photos work on the
    /// pipeline's linear floats (`RemovePrecision.linear`).
    public static func run(engine: InpaintEngine, composite: CIImage, strokes: [BrushStroke], prompt: String?,
                           photo: URL, precision: RemovePrecision = .linear) async throws -> FillPatch {
        let (patch, box) = try await fill(engine: engine, composite: composite, strokes: strokes, prompt: prompt, precision: precision)
        let file = try FillStore.save(patch, for: photo)
        return FillPatch(file: file, x: box.minX, y: box.minY, w: box.width, h: box.height, engine: engine.id, prompt: prompt)
    }

    /// Where a removal works: the selection's box with context around it (top-left canvas px),
    /// the engine's scale and size, and how far the patch's edge is feathered.
    struct Geometry {
        let W: CGFloat, H: CGFloat
        let box: CGRect, ciBox: CGRect
        let k: CGFloat
        let outW: Int, outH: Int
        let dilate: Double, sigma: Double
        /// How far (engine px) the engine's hole reaches past the hard selection.
        let reach: Double

        init(engine: InpaintEngine, extent ext: CGRect, strokes: [BrushStroke]) throws {
            let W = ext.width, H = ext.height
            // the selection's bounding box, with context around it for the engine to look at
            var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
            for s in strokes {
                let r = CGFloat(s.size) * W / 2
                for p in s.points {
                    minX = min(minX, CGFloat(p.x) * W - r); maxX = max(maxX, CGFloat(p.x) * W + r)
                    minY = min(minY, CGFloat(p.y) * H - r); maxY = max(maxY, CGFloat(p.y) * H + r)
                }
            }
            guard minX.isFinite else { throw InpaintError.emptySelection }
            try self.init(engine: engine, extent: ext, selection: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }

        /// For a selection inside `s` (canvas px, top-left origin).
        init(engine: InpaintEngine, extent ext: CGRect, selection s: CGRect) throws {
            W = ext.width; H = ext.height
            let minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
            let selW = maxX - minX, selH = maxY - minY
            var side = max(selW, selH) * 2.2
            side = max(side, CGFloat(min(engine.workingSize, Int(min(W, H)))))
            side = min(side, max(W, H))
            let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
            var b = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)   // top-left space
            b = b.intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
            guard b.width >= 8, b.height >= 8 else { throw InpaintError.emptySelection }
            box = b
            // crop (CI is y-up) and scale to the engine's size
            ciBox = CGRect(x: ext.minX + b.minX, y: ext.minY + H - b.maxY, width: b.width, height: b.height)
            var k = CGFloat(engine.workingSize) / max(b.width, b.height)
            if !engine.needsExactSize { k = min(k, 1) }
            self.k = k
            outW = max(8, Int((b.width * k).rounded())); outH = max(8, Int((b.height * k).rounded()))
            // The patch's edge is feathered outward (dilate + blur below); the engine's hole must cover
            // everything that feather reaches, or the rim shows original pixels, shrunk and blown up.
            dilate = max(2, Double(b.width) * 0.004); sigma = max(1.5, Double(b.width) * 0.004)
            reach = (dilate + 2.5 * sigma) * Double(k) + 2
        }

        /// `i` cropped to the box, at the engine's size, origin (0, 0).
        func prep(_ i: CIImage) -> CIImage {
            i.cropped(to: ciBox)
                .transformed(by: CGAffineTransform(translationX: -ciBox.minX, y: -ciBox.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(outW) / box.width, y: CGFloat(outH) / box.height))
                .cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
        }

        /// `i` cropped to the box at full size, origin (0, 0).
        func crop(_ i: CIImage) -> CIImage {
            i.keepingInk { $0.cropped(to: ciBox).transformed(by: CGAffineTransform(translationX: -ciBox.minX, y: -ciBox.minY)) }
        }

        var normalised: CGRect { CGRect(x: box.minX / W, y: box.minY / H, width: box.width / W, height: box.height / H) }
    }

    /// The fill image (RGBA, alpha = the feathered selection) and where it goes (normalised,
    /// top-left origin), without storing it anywhere. Documents keep it in their package.
    /// `precision` says what numbers it works in (`RemovePrecision`): `.legacy` is 8-bit sRGB.
    public static func fill(engine: InpaintEngine, composite: CIImage, strokes: [BrushStroke],
                            prompt: String?, precision: RemovePrecision = .legacy) async throws -> (CGImage, CGRect) {
        let g = try Geometry(engine: engine, extent: composite.extent, strokes: strokes)
        let sel = Mask(base: 0, items: strokes.map { MaskItem(.add, .stroke($0)) })
        let hardSel = Mask(base: 0, items: strokes.map { var s = $0; s.hardness = 1; s.opacity = 1; s.flow = 1; return MaskItem(.add, .stroke(s)) })
        return try await fill(engine: engine, composite: composite, geometry: g, hard: MaskRenderer.render(hardSel, base: composite, subject: nil),
                              soft: MaskRenderer.render(sel, base: composite, subject: nil), prompt: prompt, precision: precision)
    }

    /// The same for a selection given as pictures: `hard` is what goes, `soft` its edge (both the size of the
    /// composite), `avoid` what the built-in engine may not copy from.
    static func fill(engine: InpaintEngine, composite: CIImage, geometry g: Geometry, hard selImage: CIImage, soft: CIImage, avoid: CIImage? = nil,
                     prompt: String?, precision: RemovePrecision) async throws -> (CGImage, CGRect) {
        let featherSel = soft
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: g.dilate])
            .applyingGaussianBlur(sigma: g.sigma)
            .cropped(to: g.ciBox)
            .transformed(by: CGAffineTransform(translationX: -g.ciBox.minX, y: -g.ciBox.minY))
        if precision != .legacy {
            let patch = try await PreciseRemove.fill(engine: engine, composite: composite, selection: selImage, feather: featherSel,
                                                     prompt: prompt, geometry: g, avoid: avoid, precision: precision)
            return (patch, g.normalised)
        }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let maskSmall = g.prep(selImage).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(3, g.reach)])
            .cropped(to: CGRect(x: 0, y: 0, width: g.outW, height: g.outH))
        guard let cgImage = ctx.createCGImage(g.prep(composite), from: CGRect(x: 0, y: 0, width: g.outW, height: g.outH), format: .RGBA8, colorSpace: srgb),
              let cgMask = ctx.createCGImage(maskSmall, from: CGRect(x: 0, y: 0, width: g.outW, height: g.outH), format: .RGBA8, colorSpace: nil)
        else { throw InpaintError.badResult }

        let filled = try await engine.inpaint(image: cgImage, mask: cgMask, prompt: prompt)

        // back to full size, alpha = the feathered selection
        var result = CIImage(cgImage: filled)
        result = result.transformed(by: CGAffineTransform(scaleX: g.box.width / result.extent.width, y: g.box.height / result.extent.height))
        let rgba = result.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: result.extent),
            kCIInputMaskImageKey: featherSel,
        ]).cropped(to: CGRect(x: 0, y: 0, width: g.box.width, height: g.box.height))
        guard let patch = ctx.createCGImage(rgba, from: rgba.extent, format: .RGBA8, colorSpace: srgb) else { throw InpaintError.badResult }
        return (patch, g.normalised)
    }
}
