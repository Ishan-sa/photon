import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

// The pictures of sampled brush tips. Each is named after what's in it ("tip-<hash>.png"), so a
// stroke, a preset and a document that carry the same tip share it, wherever they read it from: the
// Brush Tips folder in Application Support, or the assets of the document that was painted with it.

/// A sampled tip: how strongly it paints at each pixel, 0…65535 (white = paint), rows top first.
public final class BrushTipImage: Sendable {
    public let width: Int, height: Int
    public let pixels: [UInt16]
    /// It came with 16 bits a pixel (and is kept with them).
    public let deep: Bool
    public let id: String
    /// Longest side Photoshop allows.
    public static let maxSide = 5000

    public init?(width: Int, height: Int, pixels: [UInt16], deep: Bool = false) {
        guard width > 0, height > 0, width <= Self.maxSide * 2, height <= Self.maxSide * 2, pixels.count == width * height else { return nil }
        self.width = width; self.height = height; self.pixels = pixels; self.deep = deep
        var h = SHA256()
        withUnsafeBytes(of: (UInt32(width).bigEndian, UInt32(height).bigEndian, deep)) { h.update(bufferPointer: $0) }
        pixels.withUnsafeBytes { h.update(bufferPointer: $0) }
        id = "tip-" + h.finalize().prefix(12).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    public convenience init?(width: Int, height: Int, bytes: [UInt8]) {
        self.init(width: width, height: height, pixels: bytes.map { UInt16($0) * 257 })
    }

    /// A picture's darkness (as Define Brush Preset reads it: black paints, white doesn't, and
    /// see-through is white). `coverage`: the picture is a tip already, white = paint.
    public convenience init?(_ cg: CGImage, coverage: Bool = false) {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        let deep = cg.bitsPerComponent > 8
        var px = [UInt16](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 2, space: LayerRaster.gray,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else { return false }
            c.setFillColor(gray: coverage ? 0 : 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.interpolationQuality = .none
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        if !coverage { for i in px.indices { px[i] = 65535 - px[i] } }
        self.init(width: w, height: h, pixels: px, deep: deep)
    }

    /// The tip as a grey picture, white = paint.
    public var image: CGImage? {
        let bits = deep ? 16 : 8
        let data: Data = deep ? pixels.withUnsafeBytes { Data($0) } : Data(pixels.map { UInt8($0 >> 8) })
        guard let p = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits, bytesPerRow: width * bits / 8, space: LayerRaster.gray,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)),
                       provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Without its empty margins; nil when nothing in it paints.
    public var trimmed: BrushTipImage? {
        var x0 = width, x1 = -1, y0 = height, y1 = -1
        for y in 0..<height { for x in 0..<width where pixels[y * width + x] > 128 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0, y1 >= y0 else { return nil }
        if x0 == 0, y0 == 0, x1 == width - 1, y1 == height - 1 { return self }
        let w = x1 - x0 + 1
        return BrushTipImage(width: w, height: y1 - y0 + 1, pixels: (y0...y1).flatMap { pixels[($0 * width + x0)..<($0 * width + x0 + w)] }, deep: deep)
    }

    /// No side longer than `side`.
    func fitted(_ side: Int) -> BrushTipImage? {
        guard max(width, height) > side, let img = image else { return self }
        let k = Double(side) / Double(max(width, height))
        let w = max(Int(Double(width) * k), 1), h = max(Int(Double(height) * k), 1)
        guard let c = LayerRaster.grayContext(w, h) else { return nil }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage().flatMap { BrushTipImage($0, coverage: true) }
    }

    /// Half, a quarter… of its size, for dabs smaller than the picture.
    struct Level: Sendable { var w: Int, h: Int, px: [UInt16] }
    private let kept = Kept()
    private final class Kept: @unchecked Sendable { let lock = NSLock(); var levels: [Level] = [] }

    /// The level nearest above `side` px on its longer side.
    func level(for side: Double) -> Level {
        kept.lock.lock(); defer { kept.lock.unlock() }
        if kept.levels.isEmpty { kept.levels = [Level(w: width, h: height, px: pixels)] }
        var i = 0, s = Double(max(width, height))
        while s / 2 >= side, s >= 4 {
            s /= 2; i += 1
            if i == kept.levels.count { kept.levels.append(Self.half(kept.levels[i - 1])) }
        }
        return kept.levels[i]
    }

    private static func half(_ l: Level) -> Level {
        let w = max((l.w + 1) / 2, 1), h = max((l.h + 1) / 2, 1)
        var out = [UInt16](repeating: 0, count: w * h)
        l.px.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    let a = y * 2 * l.w, b = min(y * 2 + 1, l.h - 1) * l.w
                    for x in 0..<w {
                        let x0 = x * 2, x1 = min(x0 + 1, l.w - 1)
                        let top = UInt32(s[a + x0]) + UInt32(s[a + x1]), low = UInt32(s[b + x0]) + UInt32(s[b + x1])
                        d[y * w + x] = UInt16((top + low + 2) / 4)
                    }
                }
            }
        }
        return Level(w: w, h: h, px: out)
    }
}

/// Where tips are looked up.
public enum BrushTips {
    nonisolated(unsafe) private static var known: [String: BrushTipImage] = [:]
    nonisolated(unsafe) private static var order: [String] = []
    nonisolated(unsafe) private static var folders: [URL] = []
    private static let lock = NSLock()

    /// The user's tips.
    public static var folder: URL { DocumentPackage.supportDirectory.appendingPathComponent("Brush Tips", isDirectory: true) }

    /// Makes a tip known until Photon quits.
    @discardableResult
    public static func add(_ t: BrushTipImage) -> String {
        lock.lock(); defer { lock.unlock() }
        remember(t)
        return t.id
    }

    private static func remember(_ t: BrushTipImage) {
        guard known.updateValue(t, forKey: t.id) == nil else { return }
        order.append(t.id)
        while order.count > 256 { known[order.removeFirst()] = nil }
    }

    /// A document's assets, where its strokes' tips are.
    static func look(in dir: URL) {
        lock.lock(); defer { lock.unlock() }
        guard folders.last != dir else { return }
        folders.removeAll { $0 == dir }
        folders.append(dir)
        if folders.count > 64 { folders.removeFirst() }
    }

    static func isTip(_ id: String) -> Bool { id.hasPrefix("tip-") && id.hasSuffix(".png") && SafeFiles.plainName(id) == id }

    public static func image(_ id: String) -> BrushTipImage? {
        guard isTip(id) else { return nil }
        if let t = BuiltInBrushTip.find(id) { return t }
        lock.lock(); defer { lock.unlock() }
        if let t = known[id] { return t }
        for d in [folder] + folders.reversed() {
            guard let t = read(d.appendingPathComponent(id)), t.id == id else { continue }
            remember(t)
            return t
        }
        return nil
    }

    private static func read(_ u: URL) -> BrushTipImage? { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap(read) }
    /// One in a presets file.
    static func read(_ png: Data) -> BrushTipImage? { CGImageSourceCreateWithData(png as CFData, nil).flatMap(read) }

    private static func read(_ s: CGImageSource) -> BrushTipImage? {
        guard let cg = CGImageSourceCreateImageAtIndex(s, 0, nil),
              cg.width <= BrushTipImage.maxSide * 2, cg.height <= BrushTipImage.maxSide * 2 else { return nil }
        // the stored numbers, not a conversion of them
        let w = cg.width, h = cg.height, deep = cg.bitsPerComponent == 16
        guard cg.bitsPerPixel == cg.bitsPerComponent, let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= cg.bytesPerRow * (h - 1) + w * cg.bitsPerPixel / 8 else { return BrushTipImage(cg, coverage: true) }
        var px = [UInt16](repeating: 0, count: w * h)
        let little = cg.bitmapInfo.contains(.byteOrder16Little)
        for y in 0..<h {
            let r = p + y * cg.bytesPerRow
            for x in 0..<w {
                px[y * w + x] = deep ? (little ? UInt16(r[2 * x]) | UInt16(r[2 * x + 1]) << 8 : UInt16(r[2 * x]) << 8 | UInt16(r[2 * x + 1])) : UInt16(r[x]) * 257
            }
        }
        return BrushTipImage(width: w, height: h, pixels: px, deep: deep)
    }

    /// Keeps a tip in the user's folder.
    static func save(_ t: BrushTipImage, in dir: URL = folder) throws {
        let u = dir.appendingPathComponent(t.id)
        guard !FileManager.default.fileExists(atPath: u.path) else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let img = t.image else { return }
        try DocumentPackage.writePNG(img, to: u)
    }
}

extension DocumentPackage {
    /// Puts the pictures a brush paints with (its tips, a defined pattern) in the document, so it looks the same
    /// on another Mac; what comes back is what its strokes carry.
    public func embed(_ s: BrushSettings) -> BrushSettings {
        var s = s
        for id in s.samples { if let t = BrushTips.image(id) { try? BrushTips.save(t, in: assetsDirectory) } }
        if let p = s.texture?.pattern, let kept = try? PatternLibrary.shared.embed(p, into: self) { s.texture?.pattern = kept }
        return s
    }
}

/// A texture's height at each pixel, 0…1, with its Invert, Brightness and Contrast in it.
final class BrushTextureTile: Sendable {
    let w: Int, h: Int, px: [Float]
    init(w: Int, h: Int, px: [Float]) { self.w = w; self.h = h; self.px = px }

    nonisolated(unsafe) private static var kept: [(BrushTexture, BrushTextureTile)] = []
    private static let lock = NSLock()

    static func of(_ t: BrushTexture) -> BrushTextureTile? {
        lock.lock(); defer { lock.unlock() }
        if let k = kept.first(where: { $0.0 == t }) { return k.1 }
        guard let cg = tile(t.pattern), let c = LayerRaster.grayContext(cg.width, cg.height) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let d = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let k = Float(t.contrast >= 0 ? 1 + t.contrast / 25 : 1 + t.contrast / 100), b = Float(t.brightness / 255)
        var px = [Float](repeating: 0, count: cg.width * cg.height)
        for y in 0..<cg.height {
            for x in 0..<cg.width {
                var v = Float(d[y * c.bytesPerRow + x]) / 255
                if t.invert { v = 1 - v }
                px[y * cg.width + x] = min(max((v - 0.5) * k + 0.5 + b, 0), 1)
            }
        }
        let made = BrushTextureTile(w: cg.width, h: cg.height, px: px)
        kept.append((t, made))
        if kept.count > 8 { kept.removeFirst() }
        return made
    }

    private static func tile(_ p: PatternFill) -> CGImage? {
        if let id = p.assetID {
            for d in BrushTips.assetFolders() { if let t = PatternTiles.tile(p, assets: d), FileManager.default.fileExists(atPath: d.appendingPathComponent(id).path) { return t } }
        }
        return PatternTiles.tile(p)
    }
}

extension BrushTips {
    static func assetFolders() -> [URL] { lock.lock(); defer { lock.unlock() }; return folders.reversed() }
}
