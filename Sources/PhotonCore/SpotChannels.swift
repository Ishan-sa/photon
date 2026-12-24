import CoreGraphics
import CoreImage
import Foundation

// Spot channels: an ink of its own beside the picture's (a brand colour, varnish, foil), printed from
// its own plate. As in Photoshop it is an alpha channel whose Color Indicates is Spot Color: black is
// where the ink goes, so the tools, filters and adjustments that work on alpha channels work on it.
// Its Opacity is the ink's Solidity.
//
// The inks lie over the finished picture on the canvas and are kept in PSD and PSB files. The
// picture's own channels never hold them, so an exported RGB or CMYK file doesn't either: Merge
// Spot Channel puts them into the picture for good.

extension AlphaOptions {
    public var isSpot: Bool { indicates == .spot }
    /// What the channel holds (a selection) shows black: Selected Areas, and a spot channel's ink.
    var showsHeldBlack: Bool { indicates != .masked }
    /// A spot channel's options.
    public static func spot(_ color: RGB, solidity: Double = 0) -> AlphaOptions { AlphaOptions(color: color, opacity: solidity, indicates: .spot) }
}

extension PhotonDocument {
    /// Its spot channels, in order.
    public var spots: [NamedSelection] { savedSelections.filter { $0.shown.isSpot } }
}

public enum SpotChannels {
    /// "Spot Color 1", the first free number.
    public static func name(in doc: PhotonDocument) -> String {
        let taken = Set(doc.savedSelections.map(\.name))
        return (1...).lazy.map { "Spot Color \($0)" }.first { !taken.contains($0) }!
    }

    /// New Spot Channel: ink where `selection` is, or none.
    @discardableResult
    public static func add(_ selection: Mask? = nil, name: String? = nil, color: RGB = RGB(1, 0, 0), solidity: Double = 0, in doc: inout PhotonDocument) -> UUID {
        DocumentChannels.add(selection ?? Mask(base: 0), name: DocumentChannels.title(name) ?? Self.name(in: doc), options: .spot(color, solidity: solidity), in: &doc)
    }

    /// The picture (linear, a whole canvas at any scale) with `spots` printed over it. An ink of 0%
    /// Solidity lets the picture through, as printing inks do (the two multiply); one of 100% covers it.
    /// Paper is white, so ink shows on empty parts too. `live` is an edit under way on the channels `on`.
    public static func over(_ linear: CIImage, _ spots: [NamedSelection], in space: DocColorSpace, package: DocumentPackage,
                            live: ChannelLive? = nil, on ids: Set<UUID> = [], merged: Bool = false) -> CIImage {
        let ext = linear.extent
        guard !spots.isEmpty, ext.width >= 1, ext.height >= 1, !ext.isInfinite else { return linear }
        var out = linear
        for s in spots {
            guard let m = picture(s, ext, package: package, live: live, on: ids) else { continue }
            let c = (merged ? DocumentPixels.shown(s.shown.color, in: space) : s.shown.color).plain          // a Grayscale document shows its inks in colour
            let ink = CIVector(x: InkProfile.decode(c.r), y: InkProfile.decode(c.g), z: InkProfile.decode(c.b), w: s.shown.opacity)
            out = SpotKernels.color("spotOver").apply(extent: ext, arguments: [out, m, ink]) ?? out
        }
        return out
    }

    /// A channel as shown (black = ink) over the picture's extent.
    private static func picture(_ s: NamedSelection, _ ext: CGRect, package: DocumentPackage, live: ChannelLive? = nil, on ids: Set<UUID> = []) -> CIImage? {
        // nothing on it, nothing to draw
        if live == nil || !ids.contains(s.id), s.mask == Mask(base: 0) { return nil }
        let w = Int(ext.width.rounded(.up)), h = Int(ext.height.rounded(.up))
        var i = DocumentChannels.picture(s, width: w, height: h, package: package)
        if let live, ids.contains(s.id) { i = DocumentChannels.edited(i, live, of: s.id, width: w, height: h, package: package) ?? i }
        i = i.clampedToExtent()
        if CGFloat(w) != ext.width || CGFloat(h) != ext.height { i = i.transformed(by: CGAffineTransform(scaleX: ext.width / CGFloat(w), y: ext.height / CGFloat(h))) }
        return i.transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY)).cropped(to: ext)
    }

    /// The whole picture as the canvas shows it with every spot channel on (linear).
    public static func proof(_ doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat = 1) -> CIImage {
        over(renderer.render(doc, scale: scale), doc.spots, in: doc.canvas.colorSpace, package: renderer.package)
    }

    /// Merge Spot Channel: the inks go into the picture's own channels and the layers become one
    /// Background. Where there is no spot ink the picture's numbers stay exactly as they are.
    public static func merge(_ ids: Set<UUID>, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let spots = doc.spots.filter { ids.contains($0.id) }
        guard !spots.isEmpty else { throw ChannelError.missing }
        var d = doc
        try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        let c = d.canvas, ext = CGRect(x: 0, y: 0, width: c.width, height: c.height), package = renderer.package
        let base = renderer.render(d, scale: 1)
        let asset: String
        if let profile = c.colorSpace.ink {
            var p = base.ink(as: profile).map { $0.cropped(to: ext) }
            for s in spots {
                guard let m = picture(s, ext, package: package) else { continue }
                if profile.isLab {
                    // the look with the ink on it, only where there is some
                    let new = InkPicture(light: over(p.light, [s], in: c.colorSpace, package: package), profile: profile).cmy
                    let made = SpotKernels.color("spotPick").apply(extent: ext, arguments: [p.cmy, new, m]) ?? p.cmy
                    p = InkPicture(cmy: made, k: made, profile: profile)
                } else {
                    let i = profile.ink(DocumentPixels.documentNumbers(s.shown.color, in: c.colorSpace)), solid = s.shown.opacity
                    func plane(_ j: CIImage, _ v: (Double, Double, Double)) -> CIImage {
                        SpotKernels.color("spotOver").apply(extent: ext, arguments: [j, m, CIVector(x: 1 - v.0, y: 1 - v.1, z: 1 - v.2, w: solid)]) ?? j
                    }
                    p = InkPicture(cmy: plane(p.cmy, (i.c, i.m, i.y)), k: plane(p.k, (i.k, i.k, i.k)), profile: profile)
                }
            }
            guard let b = p.bitmap(bits: c.bitDepth) else { throw ChannelError.failed("Couldn't merge the spot channel.") }
            asset = try package.addAsset(ink: b)
        } else {
            let img = over(base, spots, in: c.colorSpace, package: package, merged: true).cropped(to: ext)
            guard let cg = renderer.cgImage(img, format: c.pixelFormat) else { throw ChannelError.failed("Couldn't merge the spot channel.") }
            asset = try package.addAsset(image: cg, format: c.pixelFormat)
        }
        var bg = DocumentLayerOps.bitmapLayer(asset: asset, name: DocumentFactory.backgroundName, canvas: c)
        bg.isBackground = true
        d.layers = [bg]
        d.savedSelections.removeAll { s in spots.contains { $0.id == s.id } }
        doc = d
    }
}

enum SpotKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    // `m`: the channel as shown, black = all the ink. `ink`: its colour, and its Solidity.
    [[stitchable]] float4 spotOver(coreimage::sample_t u, coreimage::sample_t m, float4 ink) {
        float c = 1.0 - clamp(m.r, 0.0, 1.0);
        if (c <= 0.0) { return u; }
        float3 below = u.rgb + (1.0 - u.a);
        return float4(mix(u.rgb, mix(below * ink.rgb, ink.rgb, ink.a), c), mix(u.a, 1.0, c));
    }
    [[stitchable]] float4 spotPick(coreimage::sample_t u, coreimage::sample_t v, coreimage::sample_t m) { return m.r >= 1.0 ? u : v; }
    """
    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()
    static func color(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        guard let k = (try? CIKernel.kernels(withMetalString: "// photon spot kernel: \(name)\n" + source))?.first(where: { $0.name == name }) as? CIColorKernel else {
            fatalError("Spot kernel \(name) failed to compile")
        }
        compiled[name] = k
        return k
    }
}
