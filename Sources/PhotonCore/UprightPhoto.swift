import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Upright on a photo: finds its lines, and works out the settings' correction.
extension Upright {
    /// The photo for the crop's Auto to level: turned, and corrected by Upright already (what's left to level).
    public static func toLevel(_ src: SourceImage, _ e: EditSettings) -> CIImage {
        var t = TransformParams()
        t.upright = e.transform.upright
        return Pipeline.warp(Pipeline.turn(src.image(light: LightParams(), maxDimension: 900), e.quarterTurns), t)
    }

    // MARK: On a photo

    /// The long side lines are looked for at.
    static let detectEdge: CGFloat = 1400

    /// The focal length in pixels of a photo this size, from its EXIF (as a 35 mm equivalent).
    static func focal(_ p: [CFString: Any], width W: Double, height H: Double) -> Double? {
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        guard let mm = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue, (8...400).contains(mm) else { return nil }
        return mm / 43.267 * hypot(W, H)
    }

    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let scenes = SceneCache()

    /// The photo's lines, as Transform sees it: turned, its lens corrected, nothing else. Kept for the
    /// last few photos, so trying the modes one after another looks once.
    public static func scene(_ src: SourceImage, _ e: EditSettings) -> Scene {
        let key = "\(src.url.path)|\(e.quarterTurns)|\(e.lens.distortion)|\(e.lens.profile)|\(SidecarTracker.stamp(src.url).map { "\($0.seconds).\($0.nanos)" } ?? "")"
        if let hit = scenes[key] { return hit }
        var lens = LensParams()
        lens.profile = e.lens.profile; lens.distortion = e.lens.distortion
        var img = Pipeline.turn(src.image(light: LightParams(), maxDimension: detectEdge, lensProfile: lens.profile), e.quarterTurns)
        img = Lens.apply(img, lens)
        let full = e.workingSize(src.size)
        let s = scene(img, focal: focal(src.properties, width: Double(img.extent.width), height: Double(img.extent.height)))
        let k = Double(full.width) / s.width
        let out = Scene(segments: s.segments.map { LineSegment(x1: $0.x1 * k, y1: $0.y1 * k, x2: $0.x2 * k, y2: $0.y2 * k) },
                        width: Double(full.width), height: Double(full.height), focal: s.focal.map { $0 * k })
        scenes[key] = out
        return out
    }

    /// The lines of an image (its extent's corner at 0,0).
    static func scene(_ img: CIImage, focal: Double?) -> Scene {
        let w = Int(img.extent.width.rounded(.down)), h = Int(img.extent.height.rounded(.down))
        guard w > 16, h > 16 else { return Scene(segments: [], width: Double(max(1, w)), height: Double(max(1, h))) }
        var px = [Float](repeating: 0, count: w * h * 4)
        let r = CGRect(x: img.extent.minX, y: img.extent.minY, width: CGFloat(w), height: CGFloat(h))
        // gamma-encoded, as an eye sees contrast, and not rounded to 8 bits: two white walls differ by a level or two
        context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: r, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var grey = [Float](repeating: 0, count: w * h)
        px.withUnsafeBufferPointer { p in
            grey.withUnsafeMutableBufferPointer { g in
                for i in 0..<(w * h) { g[i] = 255 * min(1, max(0, 0.2126 * p[i * 4] + 0.7152 * p[i * 4 + 1] + 0.0722 * p[i * 4 + 2])) }
            }
        }
        return Scene(segments: LineDetector.edges(grey: grey, width: w, height: h), width: Double(w), height: Double(h), focal: focal)
    }

    /// The settings with this Upright mode's correction worked out for the photo: from its lines, or
    /// from the guides. `noLines` is set (and nothing changes in the picture) when there's nothing to go by.
    public static func solved(_ mode: UprightMode, _ e: EditSettings, _ src: SourceImage) -> UprightCorrection {
        var u = UprightCorrection(mode: mode)
        guard mode != .off else { return u }
        u.distortion = e.lens.distortion; u.profile = e.lens.profile
        let m: Matrix3?
        if mode == .guided {
            m = guided(e.guides, src, turns: e.quarterTurns)
            u.matrix = m?.m ?? Matrix3.identity.m           // fewer than two guides: nothing yet
        } else {
            m = matrix(mode, scene(src, e))
            u.matrix = m?.m ?? Matrix3.identity.m
            u.noLines = m == nil
        }
        return u
    }

    /// Guided's correction for guides on this photo (cheap: no lines are looked for).
    static func guided(_ guides: [Guide], _ src: SourceImage, turns: Int) -> Matrix3? {
        let W = turns % 2 == 0 ? src.size.width : src.size.height, H = turns % 2 == 0 ? src.size.height : src.size.width
        return guided(guides, width: Double(W), height: Double(H), focal: focal(src.properties, width: Double(W), height: Double(H)))
    }

    /// Choosing a mode, as Lightroom's buttons do it: the crop and the Transform sliders start over, so as
    /// much of the photo as possible shows (⌥ keeps them); Constrain Crop stays as it is.
    public static func choose(_ mode: UprightMode, _ e: EditSettings, _ src: SourceImage, keepingCrop: Bool = false) -> EditSettings {
        var e = e
        if !keepingCrop {
            let constrain = e.transform.constrainCrop
            e.transform = TransformParams()
            e.transform.constrainCrop = constrain
            let ratio = e.crop.ratio
            e.crop = CropRect()
            e.crop.ratio = ratio
        }
        e.transform.upright = solved(mode, e, src)
        return e
    }

    /// What the correction did, in numbers: degrees it turned the photo's middle clockwise, and the share
    /// of the photo Constrain Crop leaves. Nil when there's none.
    public static func turned(_ e: EditSettings, width W: Double, height H: Double) -> (rotation: Double, kept: Double)? {
        guard !e.transform.upright.isIdentity, let m = e.transform.upright.matrix.map({ Matrix3($0) }) else { return nil }
        let a = m.apply(0, -0.001), b = m.apply(0, 0.001)
        return (atan2(-(b.x - a.x), b.y - a.y) * 180 / .pi, keptShare(m, width: W, height: H))
    }

    /// The settings ready to draw: a mode pasted or synced from another photo gets its own correction.
    public static func resolved(_ e: EditSettings, _ src: SourceImage) -> EditSettings {
        guard e.transform.upright.isPending else { return e }
        var e = e
        e.transform.upright = solved(e.transform.upright.mode, e, src)
        return e
    }

    /// Whether Update has something to do: the lens corrections changed since the lines were found.
    public static func needsUpdate(_ e: EditSettings) -> Bool {
        let u = e.transform.upright
        return u.mode.isAutomatic && (u.matrix == nil || u.distortion != e.lens.distortion || u.profile != e.lens.profile)
    }
}

private final class SceneCache: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(String, Upright.Scene)] = []
    subscript(key: String) -> Upright.Scene? {
        get { lock.withLock { kept.first { $0.0 == key }?.1 } }
        set { lock.withLock { kept.removeAll { $0.0 == key }; if let v = newValue { kept.append((key, v)) }; if kept.count > 6 { kept.removeFirst() } } }
    }
}
