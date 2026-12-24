import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Pure pieces of Lightroom mode's view keys: the Loupe info overlay (I / ⌘I), the crop guide
// overlays (O / ⇧O), the ⌥-drag clipping preview, the Basic slider keys (. , = −), lights out (L)
// and the screen modes (⇧F).

// MARK: - Info overlay

/// What the Loupe info overlay shows about a photo (Lightroom's Info 1 / Info 2).
public struct PhotoInfo: Equatable, Sendable {
    public var fileName: String
    public var captureDate: Date?
    public var pixelSize: CGSize?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var iso: Int?
    public var focalLength: Double?
    public var lens: String?
    public var camera: String?
    /// EXIF Flash: whether it fired (nil: not recorded). For smart collections' Flash State.
    public var flashFired: Bool?
    /// Whether the photo has GPS coordinates. For smart collections' GPS Data.
    public var hasGPS = false
    /// Where its files say it was taken (its `.xmp` sidecar's first); one set in Photon is in its
    /// library metadata.
    public var location: GPSLocation? { didSet { hasGPS = location != nil } }
    /// Title, caption, creator and copyright in its files, when they've been asked for (the Metadata panel).
    public var texts = PhotoTexts()
    /// What a clip is (nil for a photo).
    public var video: VideoInfo?

    public init(fileName: String, captureDate: Date? = nil, pixelSize: CGSize? = nil, exposureTime: Double? = nil,
                fNumber: Double? = nil, iso: Int? = nil, focalLength: Double? = nil, lens: String? = nil, camera: String? = nil) {
        self.fileName = fileName; self.captureDate = captureDate; self.pixelSize = pixelSize; self.exposureTime = exposureTime
        self.fNumber = fNumber; self.iso = iso; self.focalLength = focalLength; self.lens = lens; self.camera = camera
    }

    /// Reads the EXIF/TIFF of a photo (no pixels decoded).
    public static func read(_ url: URL) -> PhotoInfo {
        var info = PhotoInfo(fileName: url.lastPathComponent)
        if PhotoScanner.isVideo(url) {
            let v = VideoInfo.read(url)
            info.video = v
            info.captureDate = v.captureDate; info.camera = v.camera
            info.pixelSize = v.isPlayable ? v.size : nil
            info.location = PhotoLocation.inSidecar(url) ?? v.location
            info.hasGPS = info.location != nil
            return info
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return info }
        if let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
            let o = p[kCGImagePropertyOrientation] as? Int ?? 1
            info.pixelSize = o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        info.exposureTime = exif[kCGImagePropertyExifExposureTime] as? Double
        info.fNumber = exif[kCGImagePropertyExifFNumber] as? Double
        info.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        info.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
        info.lens = (exif[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespaces)
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        info.camera = model.isEmpty ? (make.isEmpty ? nil : make) : (model.lowercased().hasPrefix(make.lowercased()) || make.isEmpty ? model : "\(make) \(model)")
        info.flashFired = (exif[kCGImagePropertyExifFlash] as? Int).map { $0 & 1 == 1 }
        info.location = PhotoLocation.inSidecar(url) ?? PhotoLocation.embedded(src, p)
        if let s = (exif[kCGImagePropertyExifDateTimeOriginal] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String {
            info.captureDate = exifDate(s)
        }
        return info
    }

    /// "2024:05:01 18:30:12" (EXIF's local time).
    public static func exifDate(_ s: String) -> Date? {
        // one formatter, made again only when the time zone changes: making a DateFormatter costs
        // far more than parsing with one, and sorting 5,000 photos by capture time parses 5,000 dates
        exifDateLock.lock()
        defer { exifDateLock.unlock() }
        let zone = TimeZone.current
        if exifDateFormatter?.timeZone != zone {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            exifDateFormatter = f
        }
        return exifDateFormatter?.date(from: s.trimmingCharacters(in: .whitespaces))
    }
    nonisolated(unsafe) private static var exifDateFormatter: DateFormatter?
    private static let exifDateLock = NSLock()

    /// 1/250 sec, 0.5 sec, 2 sec (Lightroom's style).
    public static func shutter(_ t: Double) -> String {
        guard t > 0 else { return "" }
        if t >= 0.5 { return "\(t.formatted(.number.precision(.fractionLength(0...1)))) sec" }
        return "1/\(Int((1 / t).rounded())) sec"
    }

    /// The exposure line: "1/250 sec at f/4.0, ISO 100".
    public var exposureLine: String? {
        var parts: [String] = []
        if let t = exposureTime { parts.append(Self.shutter(t)) }
        if let f = fNumber { parts.append((parts.isEmpty ? "" : "at ") + "f/" + f.formatted(.number.precision(.fractionLength(1)))) }
        var line = parts.joined(separator: " ")
        if let iso { line += (line.isEmpty ? "" : ", ") + "ISO \(iso)" }
        return line.isEmpty ? nil : line
    }

    /// The lens line: "35 mm (RF35mm F1.8 MACRO IS STM)".
    public var lensLine: String? {
        let mm = focalLength.map { "\(Int($0.rounded())) mm" }
        switch (mm, lens) {
        case let (m?, l?): return "\(m) (\(l))"
        case let (m?, nil): return m
        case let (nil, l?): return l
        default: return nil
        }
    }

    /// Info 1: name; date and time; size (cropped size when given).
    public func info1(date: DateFormatter? = nil, croppedSize: CGSize? = nil) -> [String] {
        var lines = [fileName]
        if let d = captureDate {
            let f = date ?? { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
            lines.append(f.string(from: d))
        }
        if let s = croppedSize ?? pixelSize { lines.append("\(Int(s.width.rounded())) × \(Int(s.height.rounded()))") }
        return lines
    }

    /// Info 2: name; exposure; lens (and camera).
    public func info2() -> [String] {
        var lines = [fileName]
        if let e = exposureLine { lines.append(e) }
        if let l = lensLine { lines.append(l) }
        if let c = camera { lines.append(c) }
        return lines
    }
}

/// The Loupe info overlay: I cycles Info 1 → Info 2 → off; ⌘I shows or hides the last one used.
public enum InfoOverlay: Int, CaseIterable, Sendable {
    case off, info1, info2

    public var cycled: InfoOverlay { InfoOverlay(rawValue: (rawValue + 1) % 3)! }
}

// MARK: - Lights out, screen modes

/// L: lights on → dim → off (everything but the photo goes 80% dark, then black).
public enum LightsOut: Int, CaseIterable, Sendable {
    case on, dim, off

    public var cycled: LightsOut { LightsOut(rawValue: (rawValue + 1) % 3)! }
    /// How dark the cover over the rest of the window is.
    public var coverOpacity: Double { [0, 0.8, 1][rawValue] }
}

/// ⇧F: Lightroom's screen modes, in its order.
public enum ScreenMode: Int, CaseIterable, Sendable {
    /// The window as it was.
    case normal
    /// Full screen (macOS full screen, menu bar on hover).
    case fullScreen
    /// Full screen with every panel hidden.
    case fullScreenHidePanels

    public var cycled: ScreenMode { ScreenMode(rawValue: (rawValue + 1) % 3)! }
}

// MARK: - Crop guides

/// O cycles the crop overlay's guides, ⇧O turns the ones that have an orientation.
public enum CropGuide: String, CaseIterable, Sendable {
    case thirds, grid, diagonal, triangle, goldenRatio, goldenSpiral

    public var label: String {
        switch self {
        case .thirds: "Thirds"
        case .grid: "Grid"
        case .diagonal: "Diagonal"
        case .triangle: "Triangle"
        case .goldenRatio: "Golden Ratio"
        case .goldenSpiral: "Golden Spiral"
        }
    }

    public var cycled: CropGuide { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
    /// How many orientations ⇧O steps through.
    public var orientations: Int {
        switch self {
        case .triangle: 2
        case .goldenSpiral: 4
        default: 1
        }
    }

    /// The guide's lines in the crop box's unit square (top-left origin). `orientation` counts ⇧O presses.
    public func lines(orientation: Int = 0) -> [(CGPoint, CGPoint)] {
        func l(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (CGPoint, CGPoint) { (CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)) }
        let o = ((orientation % orientations) + orientations) % orientations
        switch self {
        case .thirds:
            return [l(1.0 / 3, 0, 1.0 / 3, 1), l(2.0 / 3, 0, 2.0 / 3, 1), l(0, 1.0 / 3, 1, 1.0 / 3), l(0, 2.0 / 3, 1, 2.0 / 3)]
        case .grid:
            return (1..<8).flatMap { i -> [(CGPoint, CGPoint)] in let t = Double(i) / 8; return [l(t, 0, t, 1), l(0, t, 1, t)] }
        case .diagonal:
            return [l(0, 0, 1, 1), l(1, 0, 0, 1)]
        case .triangle:
            // the long diagonal and the two perpendiculars to it from the other corners (unit square approximation)
            return o == 0 ? [l(0, 0, 1, 1), l(1, 0, 0.5, 0.5), l(0, 1, 0.5, 0.5)]
                          : [l(1, 0, 0, 1), l(0, 0, 0.5, 0.5), l(1, 1, 0.5, 0.5)]
        case .goldenRatio:
            let a = 0.382, b = 0.618
            return [l(a, 0, a, 1), l(b, 0, b, 1), l(0, a, 1, a), l(0, b, 1, b)]
        case .goldenSpiral:
            // the golden rectangles' dividing lines; the spiral itself is `spiral(orientation:)`
            var out: [(CGPoint, CGPoint)] = []
            var r = CGRect(x: 0, y: 0, width: 1, height: 1)
            let phi = 0.618
            for i in 0..<6 {
                switch i % 4 {
                case 0: let x = r.minX + r.width * phi; out.append(l(x, r.minY, x, r.maxY)); r = CGRect(x: x, y: r.minY, width: r.maxX - x, height: r.height)
                case 1: let y = r.minY + r.height * phi; out.append(l(r.minX, y, r.maxX, y)); r = CGRect(x: r.minX, y: y, width: r.width, height: r.maxY - y)
                case 2: let x = r.maxX - r.width * phi; out.append(l(x, r.minY, x, r.maxY)); r = CGRect(x: r.minX, y: r.minY, width: x - r.minX, height: r.height)
                default: let y = r.maxY - r.height * phi; out.append(l(r.minX, y, r.maxX, y)); r = CGRect(x: r.minX, y: r.minY, width: r.width, height: y - r.minY)
                }
            }
            return out.map { Self.orient($0, o) }
        }
    }

    /// Flips the guide for ⇧O: 1 mirrors left-right, 2 top-bottom, 3 both.
    static func orient(_ seg: (CGPoint, CGPoint), _ o: Int) -> (CGPoint, CGPoint) {
        func f(_ p: CGPoint) -> CGPoint {
            CGPoint(x: o & 1 == 1 ? 1 - p.x : p.x, y: o & 2 == 2 ? 1 - p.y : p.y)
        }
        return (f(seg.0), f(seg.1))
    }
}

/// Crop keys on a crop rectangle in normalised output coordinates.
public enum CropKeys {
    /// A crop of the given aspect, as large as fits in the photo, centred where the crop was.
    public static func applyRatio(_ c: CropRect, ratio: CropRatio, imageSize: CGSize) -> CropRect {
        var out = c
        out.ratio = ratio
        guard let r = ratio.value(imageAspect: Double(imageSize.width / imageSize.height)) else { return out }
        return fitted(out, aspect: r, imageSize: imageSize)
    }

    /// The same for any width / height.
    public static func fitted(_ c: CropRect, aspect r: Double, imageSize: CGSize) -> CropRect {
        var out = c
        let k = Double(imageSize.width) / (r * Double(imageSize.height))   // h = w * k
        var w = 1.0, h = k
        if h > 1 { h = 1; w = 1 / k }
        let cx = c.x + c.w / 2, cy = c.y + c.h / 2
        out.w = w; out.h = h
        out.x = min(max(cx - w / 2, 0), 1 - w)
        out.y = min(max(cy - h / 2, 0), 1 - h)
        return out
    }

    /// X: the crop turns between landscape and portrait about its centre, keeping its area and the
    /// aspect it had, shrunk to fit the photo. `imageSize` is the output size the crop is on.
    public static func swapOrientation(_ c: CropRect, imageSize: CGSize) -> CropRect {
        guard imageSize.width > 0, imageSize.height > 0, c.w > 0, c.h > 0 else { return c }
        let wPx = c.w * imageSize.width, hPx = c.h * imageSize.height
        // swapped pixel size, scaled down to fit inside the photo
        var nw = hPx, nh = wPx
        let fit = min(1, imageSize.width / nw, imageSize.height / nh)
        nw *= fit; nh *= fit
        let cx = (c.x + c.w / 2) * imageSize.width, cy = (c.y + c.h / 2) * imageSize.height
        var x = cx - nw / 2, y = cy - nh / 2
        x = min(max(0, x), imageSize.width - nw)
        y = min(max(0, y), imageSize.height - nh)
        var out = c
        out.x = x / imageSize.width; out.y = y / imageSize.height
        out.w = nw / imageSize.width; out.h = nh / imageSize.height
        return out
    }
}

// MARK: - Clipping preview (⌥-drag)

/// Lightroom's threshold views while ⌥-dragging a slider: Exposure and Whites show black with only
/// the clipped highlights lit (per channel); Blacks shows white with only the crushed shadows dark;
/// sharpening Masking shows the edge mask in grey.
public enum ClippingPreview: String, Sendable {
    case highlights, shadows, mask

    public static func apply(_ img: CIImage, _ kind: ClippingPreview) -> CIImage {
        let ext = img.extent
        guard !ext.isEmpty else { return img }
        switch kind {
        case .highlights:
            return Kernels.color("clipPreviewHighlights").apply(extent: ext, arguments: [img])?.cropped(to: ext) ?? img
        case .shadows:
            return Kernels.color("clipPreviewShadows").apply(extent: ext, arguments: [img])?.cropped(to: ext) ?? img
        case .mask:
            // the edges the masking keeps: a grey edge map of the photo
            let grey = img.applyingFilter("CIPhotoEffectMono")
            return grey.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 4]).cropped(to: ext)
        }
    }

    enum Kernels {
        static let source = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;

        // each channel at 1.0 or above lights up in its own colour; the rest is black
        [[stitchable]] float4 clipPreviewHighlights(coreimage::sample_t s) {
            if (s.a <= 0.0) return float4(0.0, 0.0, 0.0, 1.0);
            float3 c = s.rgb / s.a;
            return float4(step(float3(0.9999), c), 1.0);
        }

        // each channel at 0.002 or below goes dark in its own colour; the rest is white
        [[stitchable]] float4 clipPreviewShadows(coreimage::sample_t s) {
            if (s.a <= 0.0) return float4(1.0);
            float3 c = s.rgb / s.a;
            return float4(1.0 - step(c, float3(0.002)), 1.0);
        }
        """

        nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
        private static let lock = NSLock()

        static func color(_ name: String) -> CIColorKernel {
            lock.lock(); defer { lock.unlock() }
            if let k = compiled[name] { return k }
            do {
                let ks = try CIKernel.kernels(withMetalString: "// photon clip preview kernel: \(name)\n" + source)
                guard let k = ks.first(where: { $0.name == name }) as? CIColorKernel else { fatalError("No kernel named \(name)") }
                compiled[name] = k
                return k
            } catch {
                fatalError("Clip preview kernels failed to compile: \(error)")
            }
        }
    }
}

// MARK: - Basic slider keys

/// The sliders . and , step through (Lightroom's Basic panel, top to bottom) and how far = and −
/// move them (⇧ for the larger step).
public enum BasicSliderKeys {
    public static let order: [(title: String, key: WritableKeyPath<EditSettings, Double>)] = [
        ("Exposure", \.light.exposure), ("Contrast", \.light.contrast), ("Highlights", \.light.highlights),
        ("Shadows", \.light.shadows), ("Whites", \.light.whites), ("Blacks", \.light.blacks),
        ("Texture", \.light.texture), ("Clarity", \.light.clarity), ("Dehaze", \.light.dehaze),
        ("Vibrance", \.light.vibrance), ("Saturation", \.light.saturation),
    ]

    /// The next (+1) or previous (−1) slider, wrapping; with none selected, the first (or last).
    public static func step(_ current: WritableKeyPath<EditSettings, Double>?, by d: Int) -> WritableKeyPath<EditSettings, Double> {
        let keys = order.map(\.key)
        guard let c = current, let i = keys.firstIndex(of: c) else { return d >= 0 ? keys[0] : keys[keys.count - 1] }
        return keys[((i + d) % keys.count + keys.count) % keys.count]
    }

    public static func title(_ key: WritableKeyPath<EditSettings, Double>) -> String? { order.first { $0.key == key }?.title }

    /// = / − increments: Exposure 0.1 EV (⇧ 0.33), the rest 5 (⇧ 20), clamped to the slider's range.
    public static func adjusted(_ value: Double, key: WritableKeyPath<EditSettings, Double>, up: Bool, large: Bool) -> Double {
        let exposure = key == \EditSettings.light.exposure
        let step = exposure ? (large ? 1.0 / 3 : 0.1) : (large ? 20 : 5)
        let range: ClosedRange<Double> = exposure ? -5...5 : -100...100
        let v = value + (up ? step : -step)
        let rounded = exposure ? (v * 100).rounded() / 100 : v.rounded()
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}
