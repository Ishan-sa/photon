import CoreGraphics
import CoreImage
import Foundation

// Edit ▸ Sky Replacement…: puts another sky behind what stands in front of the old one.
//
// Output To ▸ New Layers makes a group like Photoshop's, everything in it editable afterwards:
//
//   Sky Replacement Group
//     Foreground Color      Curves, masked to the foreground: a little of the new sky's colour
//     Edge Lighting         the same light, only along the edge
//     Foreground Lighting   the new sky's light on the foreground, in the Lighting Mode
//     Sky Temperature       Color Balance, clipped to the sky (when Temperature isn't 0)
//     Sky Brightness        Brightness/Contrast, clipped to the sky (when Brightness isn't 0)
//     Sky                   the sky picture as a smart object, its mask unlinked so it can be moved
//     Foreground Edges      the colours along the edge with the old sky taken out (SkyMatte.swift)
//
// Photoshop has no Foreground Edges layer; it's here because without it the old sky's
// brightness shows as a rim round branches and roof lines. Output To ▸ Duplicate Layer makes one
// pixel layer of it all.

public enum SkyLightingMode: String, Codable, CaseIterable, Sendable {
    case multiply, screen
    public var label: String { self == .multiply ? "Multiply" : "Screen" }
    var blend: BlendMode { self == .multiply ? .multiply : .screen }
}

public enum SkyOutput: String, Codable, CaseIterable, Sendable {
    case newLayers, duplicateLayer
    public var label: String { self == .newLayers ? "New Layers" : "Duplicate Layer" }
}

/// A stroke of the Sky Brush: canvas-normalised, like every brush stroke.
public struct SkyStroke: Codable, Equatable, Hashable, Sendable {
    public var stroke: BrushStroke
    /// Adds sky; false takes it away (⌥).
    public var add: Bool
    /// Overlay: only where the picture looks like it does under the stroke's start, so painting
    /// over a branch leaves the branch. Off (Normal): everything under the brush.
    public var overlay: Bool
    public init(stroke: BrushStroke, add: Bool = true, overlay: Bool = true) { self.stroke = stroke; self.add = add; self.overlay = overlay }
}

/// The Sky Replacement dialog.
public struct SkySettings: Codable, Equatable, Hashable, Sendable {
    /// `SkyItem.id`.
    public var sky = "preset:fair-weather"
    /// −100…100: the edge moves into the foreground (+) or back into the sky (−).
    public var shiftEdge: Double = 0
    /// 0…100: how soft it is.
    public var fadeEdge: Double = 0
    // Sky Adjustments
    public var brightness: Double = 0        // −100…100
    public var temperature: Double = 0       // −100…100
    public var scale: Double = 100           // 10…400 %; 100 = fits the sky
    public var flip = false
    /// The Sky Move tool, as fractions of the canvas width.
    public var moveX: Double = 0
    public var moveY: Double = 0
    // Foreground Adjustments
    public var lightingMode: SkyLightingMode = .multiply
    public var foregroundLighting: Double = 30   // 0…100
    public var edgeLighting: Double = 25         // 0…100
    public var colorAdjustment: Double = 35      // 0…100
    public var output: SkyOutput = .newLayers

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        sky = v(.sky, sky); shiftEdge = v(.shiftEdge, 0); fadeEdge = v(.fadeEdge, 0); brightness = v(.brightness, 0); temperature = v(.temperature, 0)
        scale = v(.scale, 100); flip = v(.flip, false); moveX = v(.moveX, 0); moveY = v(.moveY, 0)
        lightingMode = v(.lightingMode, .multiply); foregroundLighting = v(.foregroundLighting, 30); edgeLighting = v(.edgeLighting, 25)
        colorAdjustment = v(.colorAdjustment, 35); output = v(.output, .newLayers)
    }

    public var clamped: SkySettings {
        func c(_ v: Double, _ lo: Double, _ hi: Double, _ d: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : d }
        var s = self
        s.shiftEdge = c(shiftEdge, -100, 100, 0); s.fadeEdge = c(fadeEdge, 0, 100, 0); s.brightness = c(brightness, -100, 100, 0)
        s.temperature = c(temperature, -100, 100, 0); s.scale = c(scale, 10, 400, 100); s.moveX = c(moveX, -5, 5, 0); s.moveY = c(moveY, -5, 5, 0)
        s.foregroundLighting = c(foregroundLighting, 0, 100, 0); s.edgeLighting = c(edgeLighting, 0, 100, 0); s.colorAdjustment = c(colorAdjustment, 0, 100, 0)
        return s
    }
}

public enum SkyReplacementError: Error, LocalizedError, Equatable {
    case noSky, unreadable(String)
    public var errorDescription: String? {
        switch self {
        case .noSky: "Photon couldn't find a sky in this picture. Paint it in with the Sky Brush."
        case .unreadable(let n): "The sky “\(n)” couldn't be read."
        }
    }
}

/// The picture being worked on: its matte, Sky Brush strokes included, and what is measured from it.
public final class SkyScene: @unchecked Sendable {
    public let canvas: DocCanvas
    /// What the sky is replaced in: everything visible up to the active layer.
    public let picture: CIImage
    /// The matte as found (all foreground when no sky was).
    public let found: SkyMatte
    public let hasSky: Bool
    /// The matte with the brush strokes in it.
    public private(set) var matte: SkyMatte
    public private(set) var strokes: [SkyStroke] = []

    init(canvas: DocCanvas, picture: CIImage, matte: SkyMatte?, size: (Int, Int)) {
        self.canvas = canvas; self.picture = picture
        hasSky = matte != nil
        found = matte ?? SkyMatte(width: size.0, height: size.1, sky: [UInt8](repeating: 0, count: size.0 * size.1), color: [0.8, 0.84, 0.9], bottom: 0.5, coverage: 0,
                                  edges: [Float16](repeating: 0, count: size.0 * size.1 * 4))
        self.matte = found
    }

    /// Reads the document up to layer `active` and finds its sky, at full size or ≤ `maxEdge`.
    public static func read(_ doc: PhotonDocument, active: UUID?, renderer: DocumentRenderer, maxEdge: CGFloat = .infinity,
                            progress: (@Sendable (Double) -> Void)? = nil) -> SkyScene {
        let picture = ContentAwareDocument.composite(doc, upTo: active, renderer: renderer)
        let k = min(1, maxEdge / max(doc.size.width, doc.size.height))
        let size = (max(1, Int((doc.size.width * k).rounded())), max(1, Int((doc.size.height * k).rounded())))
        return SkyScene(canvas: doc.canvas, picture: picture, matte: SkyMatte.find(in: picture, maxEdge: maxEdge, progress: progress), size: size)
    }

    // MARK: The Sky Brush

    /// Redoes the matte from the found one with these strokes (adding one to the end only works on it).
    public func paint(_ list: [SkyStroke]) {
        if list.count == strokes.count + 1, Array(list.dropLast()) == strokes { apply(list.last!) } else if list != strokes {
            matte = found
            for s in list { apply(s) }
        }
        strokes = list
    }

    private func apply(_ s: SkyStroke) {
        let w = matte.width, h = matte.height
        guard let first = s.stroke.points.first else { return }
        let r = s.stroke.size * Double(w) / 2 + 3
        let xs = s.stroke.points.map { $0.x * Double(w) }, ys = s.stroke.points.map { $0.y * Double(h) }
        let x0 = max(0, Int(xs.min()! - r)), x1 = min(w, Int(xs.max()! + r) + 1), y0 = max(0, Int(ys.min()! - r)), y1 = min(h, Int(ys.max()! + r) + 1)
        guard x1 > x0, y1 > y0 else { return }
        let bw = x1 - x0, bh = y1 - y0
        let box = CGRect(x: x0, y: h - y1, width: bw, height: bh)
        let ext = CGRect(x: 0, y: 0, width: w, height: h)
        // the stroke, and the picture under it
        let grey = MaskRenderer.vector([MaskItem(.add, .stroke(s.stroke))], extent: ext)
        var a = [Float](repeating: 0, count: bw * bh * 4), px = a
        AIMasks.ctx.render(grey, toBitmap: &a, rowBytes: bw * 16, bounds: box, format: .RGBAf, colorSpace: nil)
        let k = CGFloat(w) / picture.extent.width
        let small = k < 1 ? picture.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]) : picture
        AIMasks.ctx.render(small, toBitmap: &px, rowBytes: bw * 16, bounds: box, format: .RGBAf, colorSpace: PixelAdjust.linear)
        func lab(_ i: Int) -> SIMD3<Float> { Lab.from(SIMD3(max(px[i * 4], 0), max(px[i * 4 + 1], 0), max(px[i * 4 + 2], 0))) }
        // Overlay: the colour where the stroke starts
        var ref = SIMD3<Float>(), n: Float = 0
        let cx = min(max(Int(first.x * Double(w)) - x0, 0), bw - 1), cy = min(max(Int(first.y * Double(h)) - y0, 0), bh - 1), rr = max(1, Int(r * 0.12))
        for y in max(0, cy - rr)...min(bh - 1, cy + rr) { for x in max(0, cx - rr)...min(bw - 1, cx + rr) { ref += lab(y * bw + x); n += 1 } }
        ref /= n
        for y in 0..<bh { for x in 0..<bw {
            let i = y * bw + x
            var k = min(max(a[i * 4], 0), 1)
            guard k > 0.002 else { continue }
            if s.overlay {
                var d = lab(i) - ref
                d.x *= 0.7                                                     // skies shade off in lightness more than in hue
                k *= 1 - aiSmooth(9, 26, (d * d).sum().squareRoot())
            }
            let j = (y0 + y) * w + x0 + x
            let t = Float(matte.sky[j]) / 255
            let v = s.add ? t + (1 - t) * k : t * (1 - k)
            matte.sky[j] = UInt8(min(max(v, 0), 1) * 255 + 0.5)
            // where the brush put the edge, what's in front is the picture itself
            if matte.edges != nil, abs(v - t) > 0.02 { for c in 0..<4 { matte.edges![j * 4 + c] = 0 } }
        } }
    }

    // MARK: The mask with Shift Edge and Fade Edge

    /// The sky mask (grey, extent (0, 0, matte size)).
    public func mask(_ s: SkySettings) -> CIImage {
        let ext = CGRect(x: 0, y: 0, width: matte.width, height: matte.height)
        let edge = CGFloat(max(matte.width, matte.height))
        var m = matte.image
        // ±100 % moves the edge by 0.4 % of the picture's long side
        let d = CGFloat(abs(s.shiftEdge) / 100) * edge * 0.004
        if d >= 0.1 {
            let r = d.rounded(.down), f = d - r
            let name = s.shiftEdge > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum"
            func moved(_ r: CGFloat) -> CIImage { r < 1 ? m : m.clampedToExtent().applyingFilter(name, parameters: [kCIInputRadiusKey: r]).cropped(to: ext) }
            let a = moved(r)
            m = f < 0.05 ? a : DocKernels.mix(a, moved(r + 1), mask: nil, opacity: Double(f), extent: ext)
        }
        // 100 % blurs it over about 1 % of the long side
        let sigma = Double(s.fadeEdge / 100) * Double(edge) * 0.006
        if sigma >= 0.2 { m = m.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: ext) }
        return m
    }
}

/// Everything a set of settings needs from disk or the GPU, made once and used in the document.
public struct SkyParts: Sendable {
    /// Mask and asset file names in the package.
    var skyAsset: String
    var skyName: String
    var skySize: CGSize
    var skyMask: String
    var frontMask: String
    var edgeMask: String?
    var edgeAsset: String?
    var light: String?
    var lightSize: (Int, Int) = (0, 0)
    var curves: Curves?
    /// What the masks were made from, so moving or tinting the sky doesn't make them again.
    var maskKey = 0
}

public enum SkyReplacement {
    // MARK: Placing the sky

    /// Where the sky picture (`size` px) goes: wide enough for the canvas and with its horizon at
    /// the bottom of the old sky, then the Scale, Flip and Sky Move settings.
    public static func transform(_ size: CGSize, bottom: Double, _ s: SkySettings, canvas: DocCanvas) -> LayerTransform {
        let W = Double(canvas.width), H = Double(canvas.height)
        let reach = min(max(bottom + 0.02, 0.15), 1) * H               // how far down it has to go
        let fit = max(W * 1.04 / Double(size.width), reach / Double(size.height))
        let k = fit * s.scale / 100
        let h = Double(size.height) * k
        // the horizon stays put as it scales; a sky too short for the space starts at the top
        var y = reach - h / 2
        if y - h / 2 > 0 { y = h / 2 }
        return LayerTransform(x: W / 2 + s.moveX * W, y: y + s.moveY * W, scaleX: s.flip ? -k : k, scaleY: k)
    }

    // MARK: The new sky's light

    /// The new sky as the canvas shows it, small (its colours in front of the camera).
    static func smallSky(_ sky: CIImage, _ t: LayerTransform, size: CGSize, canvas: DocCanvas, edge: CGFloat = 192) -> CIImage {
        let W = CGFloat(canvas.width), H = CGFloat(canvas.height), k = min(1, edge / max(W, H))
        let ext = CGRect(x: 0, y: 0, width: (W * k).rounded(), height: (H * k).rounded())
        // sky px (y up) → canvas (y up), at k
        let c = CGAffineTransform(translationX: -sky.extent.midX, y: -sky.extent.midY)
            .concatenating(CGAffineTransform(scaleX: CGFloat(t.scaleX) * size.width / sky.extent.width * k, y: CGFloat(t.scaleY) * size.height / sky.extent.height * k))
            .concatenating(CGAffineTransform(translationX: CGFloat(t.x) * k, y: (H - CGFloat(t.y)) * k))
        return sky.transformed(by: c).clampedToExtent().cropped(to: ext)
    }

    struct Light {
        /// Mean of the new sky over the old one's place, and of the old sky (linear).
        var new: SIMD3<Float>, old: SIMD3<Float>
        var ratio: Float
        /// The field to paint with: `w`×`h` RGB, encoded sRGB numbers.
        var w: Int, h: Int, field: [SIMD3<Float>]
    }

    /// What Foreground Lighting paints: the new sky's soft light and shade across the picture,
    /// measured against the old sky's.
    static func light(_ scene: SkyScene, sky: CIImage, transform t: LayerTransform, size: CGSize, _ s: SkySettings) -> Light {
        let small = smallSky(sky, t, size: size, canvas: scene.canvas)
        let w = Int(small.extent.width), h = Int(small.extent.height)
        var px = [Float](repeating: 0, count: w * h * 4)
        AIMasks.ctx.render(small, toBitmap: &px, rowBytes: w * 16, bounds: small.extent, format: .RGBAf, colorSpace: PixelAdjust.linear)
        // the part of it that shows
        let bottom = max(1, min(h, Int((scene.matte.bottom * Double(h)).rounded())))
        var mean = SIMD3<Float>(), n: Float = 0
        var top = [SIMD3<Float>](repeating: .zero, count: w)
        for y in 0..<bottom { for x in 0..<w {
            let i = (y * w + x) * 4, c = SIMD3(max(px[i], 0), max(px[i + 1], 0), max(px[i + 2], 0))
            mean += c; n += 1; top[x] += c
        } }
        mean /= max(n, 1)
        let c = scene.matte.color
        let old = SIMD3(PixelAdjust.decode(c.x), PixelAdjust.decode(c.y), PixelAdjust.decode(c.z))
        func lum(_ v: SIMD3<Float>) -> Float { 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z }
        // brighter and darker sides: each column's light, spread wide, across the whole picture
        var col = top.map { lum($0) / Float(bottom) / max(lum(mean), 1e-4) }
        let r = max(1, w / 5)
        for _ in 0..<3 {
            var o = col
            for x in 0..<w { var a: Float = 0, m: Float = 0; for q in max(0, x - r)...min(w - 1, x + r) { a += col[q]; m += 1 }; o[x] = a / m }
            col = o
        }
        let sky = SkySettings.gain(s)
        let ratio = lum(mean) * sky / max(lum(old), 0.02)
        let hue = mean / max(lum(mean), 1e-4)
        let warm = SIMD3<Float>(1 + Float(s.temperature) / 400, 1, 1 - Float(s.temperature) / 400)
        var field = [SIMD3<Float>](repeating: .one, count: w * h)
        for y in 0..<h { for x in 0..<w {
            // strongest near the sky, easing towards the ground
            let depth = Float(y) / Float(max(h - 1, 1)), ease = 1 - 0.35 * max(0, depth - Float(scene.matte.bottom))
            let side = col[x]
            let tint = SIMD3<Float>.one + (hue * warm - .one) * 0.35
            var v: SIMD3<Float>
            if s.lightingMode == .multiply {
                // a darker sky darkens; an equally bright one still shades the side away from the light
                let k = min(max(powf(min(ratio, 1), 0.55) * powf(side, 0.7), 0.25), 1.15)
                v = tint * (1 - (1 - k) * ease)
                v = v.clamped(lowerBound: .zero, upperBound: .one)
            } else {
                let k = min(max(0.1 + 0.16 * powf(max(ratio, 0.05), 0.5) * side, 0.03), 0.4) * ease
                v = (hue * warm).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 2.2)) * k
            }
            field[y * w + x] = SIMD3(PixelAdjust.encode(v.x), PixelAdjust.encode(v.y), PixelAdjust.encode(v.z)).clamped(lowerBound: .zero, upperBound: .one)
        } }
        return Light(new: mean, old: old, ratio: ratio, w: w, h: h, field: field)
    }

    /// Foreground Color: a curve per channel that leans the middle tones towards the new sky's
    /// colour and away from the old one's, black and white kept.
    static func curves(_ l: Light, _ s: SkySettings) -> Curves? {
        let k = Float(s.colorAdjustment / 100)
        guard k > 0 else { return nil }
        func hue(_ v: SIMD3<Float>) -> SIMD3<Float> { let y = max(0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z, 1e-4); return v / y }
        let warm = SIMD3<Float>(1 + Float(s.temperature) / 300, 1, 1 - Float(s.temperature) / 300)
        var g = hue(l.new) * warm / hue(l.old)
        g = g.clamped(lowerBound: SIMD3(repeating: 0.4), upperBound: SIMD3(repeating: 2.5))
        // in the encoded numbers, a third of the way at most; the overall brightness unchanged
        var p = SIMD3(powf(g.x, 0.3 * k / 2.2 * 1.6), powf(g.y, 0.3 * k / 2.2 * 1.6), powf(g.z, 0.3 * k / 2.2 * 1.6))
        p /= 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z
        func curve(_ m: Float) -> [CurvePoint] {
            [CurvePoint(0, 0), CurvePoint(64, Double(64 * m).rounded()), CurvePoint(128, Double(128 * m).rounded()),
             CurvePoint(192, Double(192 + 192 * (m - 1) * 0.6).rounded()), CurvePoint(255, 255)]
        }
        var c = Curves()
        c.red = curve(p.x); c.green = curve(p.y); c.blue = curve(p.z)
        return c
    }

    // MARK: Making the parts

    /// Makes the masks and bitmaps for `s` in the package. `skyFile`: the sky's picture.
    public static func parts(_ scene: SkyScene, _ s: SkySettings, skyFile: URL, skyName: String, package: DocumentPackage, reuse old: SkyParts? = nil,
                             edgesChanged: Bool = true) throws -> SkyParts {
        guard let sky = CIImage(contentsOf: skyFile, options: [.applyOrientationProperty: true]), sky.extent.width > 1, !sky.extent.isInfinite else {
            throw SkyReplacementError.unreadable(skyName)
        }
        var p = old ?? SkyParts(skyAsset: "", skyName: "", skySize: .zero, skyMask: "", frontMask: "")
        if p.skyName != skyFile.path || !FileManager.default.fileExists(atPath: package.assetURL(p.skyAsset).path) {
            p.skyAsset = try package.addAsset(copying: skyFile)
            p.skyName = skyFile.path
            p.skySize = sky.extent.size
        }
        let f = scene.canvas.pixelFormat
        var h = Hasher()
        h.combine(s.shiftEdge); h.combine(s.fadeEdge); h.combine(scene.strokes); h.combine(scene.matte.width); h.combine(s.edgeLighting > 0)
        let key = h.finalize()
        if p.maskKey != key || p.skyMask.isEmpty {
            p.maskKey = key
            let m = scene.mask(s)
            let ext = m.extent
            func save(_ i: CIImage) throws -> String { try DocumentSelection.freeze(i.cropped(to: ext), into: package) }
            p.skyMask = try save(m)
            p.frontMask = try save(kernel("skyFront").apply(extent: ext, arguments: [m]) ?? m)
            p.edgeMask = nil
            if s.edgeLighting > 0 {
                // a rim about 1 % of the picture wide, inside the foreground
                let edge = Double(max(ext.width, ext.height))
                let soft = m.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, edge * 0.003)]).applyingGaussianBlur(sigma: edge * 0.004).cropped(to: ext)
                p.edgeMask = try save(kernel("skyRim").apply(extent: ext, arguments: [soft, m]) ?? soft)
            }
        }
        if edgesChanged || p.edgeAsset == nil, let cg = scene.matte.edgeImage {
            p.edgeAsset = try package.addAsset(image: cg, format: f)
        }
        let l = light(scene, sky: sky, transform: transform(p.skySize, bottom: scene.matte.bottom, s, canvas: scene.canvas), size: p.skySize, s)
        p.curves = curves(l, s)
        p.light = nil
        if s.foregroundLighting > 0 || s.edgeLighting > 0 {
            var im = CAImage(width: l.w, height: l.h)
            for i in 0..<(l.w * l.h) {
                let c = f.space == .sRGB ? l.field[i] : { let n = DocumentPixels.documentNumbers(RGB(Double($0.x), Double($0.y), Double($0.z)), in: f.space); return SIMD3(Float(n.r), Float(n.g), Float(n.b)) }(l.field[i])
                im.rgb[i * 3] = c.x; im.rgb[i * 3 + 1] = c.y; im.rgb[i * 3 + 2] = c.z
            }
            // 16 bits whatever the document's depth: it is enlarged a lot, and mustn't band
            if let cg = im.cgImage(format: DocPixelFormat(space: f.space, bits: 16)) {
                p.light = try package.addAsset(image: cg, format: DocPixelFormat(space: f.space, bits: 16))
                p.lightSize = (l.w, l.h)
            }
        }
        return p
    }

    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    // the foreground's mask: full wherever any of it shows, so light reaches right to the edge
    [[stitchable]] float4 skyFront(coreimage::sample_t m) { float v = clamp((1.0 - m.r) * 2.5, 0.0, 1.0); return float4(v, v, v, 1.0); }
    [[stitchable]] float4 skyRim(coreimage::sample_t soft, coreimage::sample_t m) { float v = clamp(soft.r * 1.1, 0.0, 1.0) * clamp((1.0 - m.r) * 2.5, 0.0, 1.0); return float4(v, v, v, 1.0); }
    """
    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()
    static func kernel(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        let k = try! CIKernel.kernels(withMetalString: "// photon sky mask kernel: \(name)\n" + source).first { $0.name == name } as! CIColorKernel
        compiled[name] = k
        return k
    }

    // MARK: The group

    public static let groupName = "Sky Replacement Group"

    /// The group of layers (not yet in a document).
    public static func group(_ p: SkyParts, scene: SkyScene, _ s: SkySettings) -> DocLayer {
        let canvas = scene.canvas
        func mask(_ id: String) -> LayerMask { LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]), linked: false) }
        var kids: [DocLayer] = []
        if let e = p.edgeAsset { kids.append(DocumentLayerOps.bitmapLayer(asset: e, name: "Foreground Edges", canvas: canvas)) }

        var sky = DocLayer(.image(ImageContent(assetID: p.skyAsset, originalName: URL(fileURLWithPath: p.skyName).lastPathComponent, pixelWidth: Int(p.skySize.width.rounded()),
                                               pixelHeight: Int(p.skySize.height.rounded()), transform: transform(p.skySize, bottom: scene.matte.bottom, s, canvas: canvas))), name: "Sky")
        sky.mask = mask(p.skyMask)
        kids.append(sky)
        if s.brightness != 0 {
            var b = BrightnessContrast(); b.brightness = s.brightness
            var l = DocLayer(.adjustment(.brightnessContrast(b)), name: "Sky Brightness"); l.clipped = true
            kids.append(l)
        }
        if s.temperature != 0 {
            var c = ColorBalance(); let t = (s.temperature * 0.6).rounded()
            c.midtones = [t, 0, -t]; c.highlights = [(t * 0.4).rounded(), 0, (-t * 0.4).rounded()]; c.shadows = [(t * 0.4).rounded(), 0, (-t * 0.4).rounded()]
            var l = DocLayer(.adjustment(.colorBalance(c)), name: "Sky Temperature"); l.clipped = true
            kids.append(l)
        }
        func lighting(_ name: String, _ m: String, _ amount: Double) {
            guard amount > 0, let a = p.light, p.lightSize.0 > 0 else { return }
            var t = LayerTransform.centred(in: canvas)
            t.scaleX = Double(canvas.width) / Double(p.lightSize.0); t.scaleY = Double(canvas.height) / Double(p.lightSize.1)
            var l = DocLayer(.paint(PaintContent(width: p.lightSize.0, height: p.lightSize.1, transform: t, bitmapAssetID: a)), name: name)
            l.blend = s.lightingMode.blend
            l.opacity = amount / 100
            l.mask = mask(m)
            kids.append(l)
        }
        lighting("Foreground Lighting", p.frontMask, s.foregroundLighting)
        if let e = p.edgeMask { lighting("Edge Lighting", e, s.edgeLighting) }
        if let c = p.curves {
            var l = DocLayer(.adjustment(.curves(c)), name: "Foreground Color")
            l.mask = mask(p.frontMask)
            kids.append(l)
        }
        var g = GroupContent(children: kids)
        g.collapsed = false
        return DocLayer(.group(g), name: groupName)
    }

    /// Puts the result above `active`. New Layers: the group. Duplicate Layer: one pixel layer
    /// holding the picture with its new sky, named as a copy of the layer. Returns the new layer.
    @discardableResult
    public static func place(_ p: SkyParts, scene: SkyScene, _ s: SkySettings, active: UUID?, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        var g = group(p, scene: scene, s)
        g.name = doc.uniqueName(groupName)
        let before = doc
        insert(g, active: active, in: &doc)
        guard s.output == .duplicateLayer else { return g.id }
        let ids = ContentAwareDocument.visibleIDs(upTo: g.id, in: doc).union(DocumentLayerOps.withDescendants([g.id], in: doc))
        let asset = try DocumentLayerOps.renderAsset(doc, ids: ids, renderer: renderer)
        doc = before
        let name = active.flatMap { before.layer($0)?.name } ?? "Sky"
        let l = DocumentLayerOps.bitmapLayer(asset: asset, name: DocumentLayerOps.copyName(name, in: before), canvas: doc.canvas)
        insert(l, active: active, in: &doc)
        return l.id
    }

    /// Above the active layer; above a group that's active, not in it (the last Sky Replacement Group is one).
    public static func insert(_ l: DocLayer, active: UUID?, in doc: inout PhotonDocument) {
        if let a = active, doc.layer(a)?.isGroup == true { doc.insert(l, above: a) } else { DocumentLayerOps.insertNew(l, active: active, in: &doc) }
    }

    /// The whole command at full size (agents, the app's OK): finds the sky, makes the parts and
    /// places them. `file`: a sky picture that isn't in the library. Throws `noSky` when there is none and no strokes say where it is.
    @discardableResult
    public static func run(_ s: SkySettings, file: URL? = nil, strokes: [SkyStroke] = [], active: UUID?, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                           library: SkyLibrary = .shared, progress: (@Sendable (Double) -> Void)? = nil) throws -> (layer: UUID, scene: SkyScene) {
        let s = s.clamped
        let picture: URL
        if let file { picture = file } else {
            guard let item = library.find(s.sky) else { throw SkyLibraryError.missing(s.sky) }
            picture = try library.file(for: item)
        }
        let scene = SkyScene.read(doc, active: active, renderer: renderer, progress: progress)
        scene.paint(strokes)
        guard scene.hasSky || !strokes.isEmpty else { throw SkyReplacementError.noSky }
        let p = try parts(scene, s, skyFile: picture, skyName: picture.lastPathComponent, package: renderer.package)
        return (try place(p, scene: scene, s, active: active, in: &doc, renderer: renderer), scene)
    }
}

extension SkySettings {
    /// How much brighter the Brightness slider makes the sky, roughly, in linear light.
    static func gain(_ s: SkySettings) -> Float { Float(pow(2, s.brightness / 100 * 0.9)) }
}
