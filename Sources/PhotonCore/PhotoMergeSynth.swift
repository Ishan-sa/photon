import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Test sets for Photo Merge made from an ordinary photo (there are no real brackets to test on):
///
/// - `bracket`: the photo as scene-linear light with its highlights stretched to about four stops
///   over white (a real HDR scene), shot at the given EVs with clipping, shot noise, a small
///   handheld shift and turn per frame, and a red ball that moves between frames (for deghosting).
///   Each frame goes through the base curve to an sRGB JPEG with EXIF (shutter, f/8, ISO 100,
///   capture time), as a camera would write it.
/// - `panorama`: a rotating pinhole camera looking at the photo as if it were the view of a wide
///   (`totalFOV`°) lens: frames turn about the camera's centre (exactly a rotation, as on a
///   panorama head), with a little pitch and roll jitter, overlap, and ±0.15 EV of auto exposure
///   drift. EXIF carries the focal length (35 mm equivalent).
public enum PhotoMergeSynth {
    public struct Bracket: Sendable {
        public var urls: [URL]
        /// Frame → scene (top-left pixels at the frame size) per frame.
        public var transforms: [Matrix3]
        /// The ball's centre in scene pixels, per frame, and its radius.
        public var ball: [(Double, Double)]
        public var ballRadius: Double
        public var evs: [Double]
        /// The scene as the reference (middle) frame sees it, linear, before clipping: what a deghosted merge should be.
        public var truth: CIImage?
    }

    /// What moves through a bracket: a ball of one linear colour, by a share of the width per frame.
    public struct Mover: Sendable {
        public var color: SIMD3<Float>, radius: Double, step: Double
        public init(color: SIMD3<Float> = [0.30, 0.03, 0.02], radius: Double = 0.06, step: Double = 0.2) { self.color = color; self.radius = radius; self.step = step }
    }

    public static func bracket(from source: URL, to dir: URL, name: String = "bracket", evs: [Double] = [-2, 0, 2],
                               maxEdge: CGFloat? = 2048, shift: Bool = true, movingObject: Bool = true, mover: Mover = Mover(),
                               noise: Float = 0.003, seed: UInt64 = 1, startSecond: Int = 0) throws -> Bracket {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = try MergeSource(url: source)
        let L = src.linear(maxDimension: maxEdge)
        let ext = L.extent
        let W = Double(ext.width), H = Double(ext.height)
        var state = seed
        func rnd() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) * 2 - 1 }
        let mid = evs.count / 2
        var urls: [URL] = [], transforms: [Matrix3] = [], balls: [(Double, Double)] = []
        let r = mover.radius * W
        var truth: CIImage?
        for (k, ev) in evs.enumerated() {
            // scene: stretched highlights plus the ball where it is in this frame
            let bx = W * (evs.count == 3 || mover.step != 0.2 ? 0.5 + mover.step * Double(k - mid) : 0.3 + 0.2 * Double(k)), by = H * 0.6
            balls.append((bx, by))
            let ballOn: Float = movingObject ? 1 : 0
            var scene = kernels.scene.apply(extent: ext, arguments: [L, CIVector(x: bx, y: H - by), Float(r), ballOn, CIVector(x: CGFloat(mover.color.x), y: CGFloat(mover.color.y), z: CGFloat(mover.color.z))]) ?? L
            if k == mid { truth = scene }
            // handheld: frame → scene
            var T = Matrix3.identity
            if shift && k != mid {
                let a = rnd() * 0.7 * .pi / 180, tx = rnd() * 0.012 * W, ty = rnd() * 0.012 * H
                let c = cos(a), s = sin(a)
                T = Matrix3.translate(W / 2 + tx, H / 2 + ty) * Matrix3([c, -s, 0, s, c, 0, 0, 0, 1]) * Matrix3.translate(-W / 2, -H / 2)
            }
            transforms.append(T)
            if !T.isApproximatelyIdentity() { scene = HDRMerge.warp(scene.clampedToExtent().cropped(to: ext), T.inverse(), size: ext.size) }
            let shot = kernels.shoot.apply(extent: ext, arguments: [scene, Float(exp2(ev)), noise, Float(k * 7919 + Int(seed))]) ?? scene
            let exposure = 1.0 / 60 * exp2(ev)
            let t = startSecond + k
            let date = String(format: "2026:12:21 10:%02d:%02d", t / 60, t % 60)
            let url = dir.appendingPathComponent(String(format: "%@-%d.jpg", name, k + 1))
            try writeJPEG(shot, to: url, exif: [
                kCGImagePropertyExifExposureTime: exposure, kCGImagePropertyExifFNumber: 8.0,
                kCGImagePropertyExifISOSpeedRatings: [100], kCGImagePropertyExifDateTimeOriginal: date,
                kCGImagePropertyExifFocalLength: 24.0, kCGImagePropertyExifFocalLenIn35mmFilm: 24,
            ], model: "Bracket")
            urls.append(url)
        }
        return Bracket(urls: urls, transforms: transforms, ball: balls, ballRadius: r, evs: evs, truth: truth)
    }

    public struct Panorama: Sendable {
        public var urls: [URL]
        /// Each frame's rotation (row-major 3 × 3, camera → world) and the frames' focal length in pixels.
        public var rotations: [[Double]]
        public var focal: Double
        public var gainsEV: [Double]
    }

    public static func panorama(from source: URL, to dir: URL, name: String = "pano", frames: Int = 6, totalFOV: Double = 110,
                                frameFOV: Double = 32, frameSize: CGSize = CGSize(width: 1200, height: 1600), rows: Int = 1,
                                exposureDrift: Double = 0.15, seed: UInt64 = 3) throws -> Panorama {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = try MergeSource(url: source)
        let L = src.linear(maxDimension: nil)
        let W = Double(L.extent.width), H = Double(L.extent.height)
        let Fv = (W / 2) / tan(totalFOV / 2 * .pi / 180)
        let fw = Double(frameSize.width), fh = Double(frameSize.height)
        let f = (fw / 2) / tan(frameFOV / 2 * .pi / 180)
        var state = seed
        func rnd() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) * 2 - 1 }
        let Kv = Matrix3([Fv, 0, W / 2, 0, Fv, H / 2, 0, 0, 1])
        let Kf = Matrix3([f, 0, fw / 2, 0, f, fh / 2, 0, 0, 1])
        // yaw across the view, leaving a margin so every frame stays inside the photo
        let vfov = 2 * atan((H / 2) / Fv) * 180 / .pi
        let perRow = max(1, frames / rows)
        let span = totalFOV - frameFOV - 4
        let frameVFOV = 2 * atan((fh / 2) / f) * 180 / .pi
        var urls: [URL] = [], rots: [[Double]] = [], gains: [Double] = []
        for k in 0..<frames {
            let col = k % perRow, row = k / perRow
            let yaw = (perRow == 1 ? 0 : -span / 2 + span * Double(col) / Double(perRow - 1)) + rnd() * 0.5
            let pitchSpan = max(0, vfov - frameVFOV - 4)
            let pitch = (rows == 1 ? 0 : -pitchSpan / 2 + pitchSpan * Double(row) / Double(rows - 1)) + rnd() * 0.8
            let roll = rnd() * 1.0
            let R = rotation(yaw: yaw, pitch: pitch, roll: roll)
            rots.append(R.m)
            // frame pixel → source pixel: Kv R Kf⁻¹ ; warp wants source → frame
            let Hsf = Kv * R * Kf.inverse()
            let img = HDRMerge.warp(L, Hsf.inverse(), size: frameSize)
            let ev = rnd() * exposureDrift
            gains.append(ev)
            let shot = kernels.shoot.apply(extent: img.extent, arguments: [img, Float(exp2(ev)), Float(0.002), Float(k * 104729 + Int(seed))]) ?? img
            let url = dir.appendingPathComponent(String(format: "%@-%d.jpg", name, k + 1))
            try writeJPEG(shot, to: url, exif: [
                kCGImagePropertyExifExposureTime: 1.0 / 125 * exp2(ev), kCGImagePropertyExifFNumber: 8.0,
                kCGImagePropertyExifISOSpeedRatings: [100], kCGImagePropertyExifDateTimeOriginal: String(format: "2026:12:21 11:00:%02d", k),
                kCGImagePropertyExifFocalLenIn35mmFilm: Int((f / max(fw, fh) * 36).rounded()),
            ], model: "Panorama")
            urls.append(url)
        }
        return Panorama(urls: urls, rotations: rots, focal: f, gainsEV: gains)
    }

    /// A made-up photo with plenty to match (tests, or a test set without a photo): a sky-to-ground
    /// gradient, a bright "window", and a few hundred rectangles and discs of many sizes and colours.
    public static func writeScene(to url: URL, width w: Int, height h: Int, seed: UInt64 = 11) throws {
        var state = seed
        func rnd() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let t = Double(y) / Double(h)
                let i = (y * w + x) * 4
                px[i] = UInt8(90 + 80 * (1 - t)); px[i + 1] = UInt8(110 + 60 * (1 - t)); px[i + 2] = UInt8(150 + 60 * (1 - t)); px[i + 3] = 255
            }
        }
        let shapes = max(60, w * h / 2500)
        for k in 0..<shapes {
            let size = (0.01 + 0.06 * pow(rnd(), 2)) * Double(max(w, h))
            let cx = rnd() * Double(w), cy = rnd() * Double(h)
            let col = (UInt8(rnd() * 230 + 10), UInt8(rnd() * 230 + 10), UInt8(rnd() * 230 + 10))
            let disc = k % 3 == 0
            let x0 = max(0, Int(cx - size)), x1 = min(w - 1, Int(cx + size)), y0 = max(0, Int(cy - size * 0.7)), y1 = min(h - 1, Int(cy + size * 0.7))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    if disc { let dx = (Double(x) - cx) / size, dy = (Double(y) - cy) / (size * 0.7); if dx * dx + dy * dy > 1 { continue } }
                    let i = (y * w + x) * 4
                    px[i] = col.0; px[i + 1] = col.1; px[i + 2] = col.2
                }
            }
        }
        // fine texture everywhere (value noise at two scales), so every patch is distinctive
        func hash(_ x: Int, _ y: Int, _ s: Int) -> Double {
            var v = UInt64(truncatingIfNeeded: x &* 73856093 ^ y &* 19349663 ^ s &* 83492791) &+ seed
            v ^= v >> 33; v = v &* 0xff51afd7ed558ccd; v ^= v >> 33
            return Double(v % 1000) / 1000
        }
        func noise(_ x: Int, _ y: Int, _ cell: Int, _ s: Int) -> Double {
            let gx = x / cell, gy = y / cell
            let fx = Double(x % cell) / Double(cell), fy = Double(y % cell) / Double(cell)
            let a = hash(gx, gy, s), b = hash(gx + 1, gy, s), c = hash(gx, gy + 1, s), d = hash(gx + 1, gy + 1, s)
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
        let cell = max(3, max(w, h) / 300)
        for y in 0..<h {
            for x in 0..<w {
                let n = (noise(x, y, cell, 1) - 0.5) * 36 + (noise(x, y, cell * 5, 2) - 0.5) * 30
                let i = (y * w + x) * 4
                for c in 0..<3 { px[i + c] = UInt8(clamping: Int((Double(px[i + c]) + n).rounded())) }
            }
        }
        // a window of light (clips in the brighter frames of a bracket)
        let wx0 = w * 6 / 10, wx1 = w * 8 / 10, wy0 = h / 10, wy1 = h * 3 / 10
        for y in wy0..<wy1 { for x in wx0..<wx1 where (x - wx0) % max(8, w / 40) > 2 { let i = (y * w + x) * 4; px[i] = 252; px[i + 1] = 250; px[i + 2] = 240 } }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        guard let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PhotoMergeError.unreadable(url.lastPathComponent)
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PhotoMergeError.unreadable(url.lastPathComponent) }
    }

    /// Camera → world rotation: yaw about the vertical (y, down), then pitch about x, then roll about z (degrees).
    public static func rotation(yaw: Double, pitch: Double, roll: Double) -> Matrix3 {
        let y = yaw * .pi / 180, p = pitch * .pi / 180, r = roll * .pi / 180
        let Ry = Matrix3([cos(y), 0, sin(y), 0, 1, 0, -sin(y), 0, cos(y)])
        let Rx = Matrix3([1, 0, 0, 0, cos(p), -sin(p), 0, sin(p), cos(p)])
        let Rz = Matrix3([cos(r), -sin(r), 0, sin(r), cos(r), 0, 0, 0, 1])
        return Ry * Rx * Rz
    }

    static func writeJPEG(_ img: CIImage, to url: URL, exif: [CFString: Any], model: String) throws {
        let ctx = PhotoMerge.context
        guard let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PhotoMergeError.unreadable(url.lastPathComponent)
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Photon Synth", kCGImagePropertyTIFFModel: model],
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PhotoMergeError.unreadable(url.lastPathComponent) }
    }

    struct Kernels { let scene: CIColorKernel; let shoot: CIColorKernel }
    static let kernels: Kernels = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        \(BaseCurve.metalFunction)
        // highlights stretched to ~4 stops over white, plus a red ball (centre in y-up pixels)
        [[stitchable]] float4 synthScene(coreimage::sample_t s, float2 c, float r, float ballOn, float3 color, coreimage::destination d) {
            float3 v = max(s.rgb, float3(0.0));
            float Y = dot(v, float3(0.2126, 0.7152, 0.0722));
            float t = smoothstep(0.35, 1.0, Y);
            v *= 1.0 + 15.0 * t * t;
            if (ballOn > 0.5) {
                float dd = distance(d.coord(), c);
                float a = 1.0 - smoothstep(r - 1.5, r + 1.5, dd);
                v = mix(v, color, a);
            }
            return float4(v, 1.0);
        }
        static float hash(float2 p, float seed) {
            return fract(sin(dot(p, float2(12.9898, 78.233)) + seed * 0.618) * 43758.5453);
        }
        // exposure, clipping at white, shot noise, then the camera's curve
        [[stitchable]] float4 synthShoot(coreimage::sample_t s, float gain, float noise, float seed, coreimage::destination d) {
            float3 v = s.rgb * gain;
            float2 p = d.coord();
            float3 n = float3(hash(p, seed), hash(p + 17.0, seed), hash(p + 41.0, seed)) * 2.0 - 1.0;
            v += n * noise * sqrt(max(v, float3(0.0)) + 0.01);
            v = clamp(v, 0.0, 1.0);
            return float4(baseCurve(v.r), baseCurve(v.g), baseCurve(v.b), 1.0);
        }
        """
        let ks = try! CIKernel.kernels(withMetalString: src)
        return Kernels(scene: ks.first { $0.name == "synthScene" } as! CIColorKernel,
                       shoot: ks.first { $0.name == "synthShoot" } as! CIColorKernel)
    }()
}
