import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Photoshop's patterns: a repeating tile used by Pattern fill layers (Layer ▸ New Fill Layer ▸
// Pattern…), Edit ▸ Fill ▸ Pattern and the Paint Bucket's Pattern source. Built-in patterns are
// procedural (made on demand, identical everywhere); defined ones (Edit ▸ Define Pattern…) live in
// the Patterns library in Application Support and are copied into a document's `assets/` when it
// uses them, so the document renders the same on another Mac.

/// A pattern as a fill uses it: which tile, and how it is laid over the canvas.
public struct PatternFill: Codable, Equatable, Hashable, Sendable {
    /// `builtin.<name>` for the procedural patterns, else the library entry's id.
    public var patternID: String
    public var name: String
    /// The tile embedded in the document (`assets/`, PNG); nil for built-ins (and before embedding).
    public var assetID: String?
    /// Percent: 100 = one tile pixel per canvas pixel.
    public var scale: Double = 100
    /// Degrees, counter-clockwise on screen (as Photoshop's angle dials).
    public var angle: Double = 0
    /// Where the tiling starts, canvas px from the top-left (Snap to Origin sets both to 0).
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    /// Link with Layer: the pattern moves with the layer (paint layers always draw in their own space).
    public var linked = true

    public init(patternID: String, name: String, assetID: String? = nil, scale: Double = 100, angle: Double = 0) {
        self.patternID = patternID; self.name = name; self.assetID = assetID; self.scale = scale; self.angle = angle
    }

    public init(_ builtIn: BuiltInPattern, scale: Double = 100, angle: Double = 0) {
        self.init(patternID: builtIn.id, name: builtIn.label, scale: scale, angle: angle)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        patternID = (try? c.decodeIfPresent(String.self, forKey: .patternID)) ?? BuiltInPattern.checker.id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Pattern"
        assetID = try? c.decodeIfPresent(String.self, forKey: .assetID)
        scale = (try? c.decodeIfPresent(Double.self, forKey: .scale)) ?? 100
        angle = (try? c.decodeIfPresent(Double.self, forKey: .angle)) ?? 0
        offsetX = (try? c.decodeIfPresent(Double.self, forKey: .offsetX)) ?? 0
        offsetY = (try? c.decodeIfPresent(Double.self, forKey: .offsetY)) ?? 0
        linked = (try? c.decodeIfPresent(Bool.self, forKey: .linked)) ?? true
        if !(scale.isFinite && scale > 0) { scale = 100 }
        if !angle.isFinite { angle = 0 }
    }

    public var isBuiltIn: Bool { BuiltInPattern(id: patternID) != nil }

    /// Snap to Origin.
    public mutating func snapToOrigin() { offsetX = 0; offsetY = 0 }
}

// MARK: - Built-in patterns

/// The procedural patterns every library starts with.
public enum BuiltInPattern: String, CaseIterable, Sendable {
    case checker, stripes, dots, noise, paper

    public var id: String { "builtin." + rawValue }
    public var label: String {
        switch self {
        case .checker: "Checkerboard"
        case .stripes: "Diagonal Stripes"
        case .dots: "Dots"
        case .noise: "Noise"
        case .paper: "Paper Texture"
        }
    }

    public init?(id: String) {
        guard id.hasPrefix("builtin.") else { return nil }
        self.init(rawValue: String(id.dropFirst("builtin.".count)))
    }

    /// The tile, made from code (seamless, the same on every Mac).
    public func makeTile() -> CGImage? {
        switch self {
        case .checker:
            return Self.draw(32) { x, y in
                let on = (x / 16 + y / 16) % 2 == 0
                return on ? (0.80, 0.80, 0.80) : (1, 1, 1)
            }
        case .stripes:
            // 45° stripes: x + y wraps every 32 px, so the tile is seamless
            return Self.draw(32) { x, y in
                let d = Double((x + y) % 32)
                let ink = min(max(1.5 - abs(d - 8) + 4, 0), 1)       // a band 8 px wide, soft edges
                let v = 1 - 0.75 * ink
                return (v, v, v)
            }
        case .dots:
            return Self.draw(24) { x, y in
                let dx = Double(x) + 0.5 - 12, dy = Double(y) + 0.5 - 12
                let ink = min(max(5.5 - (dx * dx + dy * dy).squareRoot(), 0), 1)
                let v = 1 - 0.85 * ink
                return (v, v, v)
            }
        case .noise:
            var rng = PatternRNG(seed: 0x5EED)
            return Self.draw(128) { _, _ in
                let v = 0.35 + 0.5 * rng.unit()
                return (v, v, v)
            }
        case .paper:
            let low = ValueNoise(period: 8, seed: 11), mid = ValueNoise(period: 32, seed: 23)
            var rng = PatternRNG(seed: 0xFAB)
            return Self.draw(256) { x, y in
                let u = Double(x) / 256, v = Double(y) / 256
                let fibre = 0.55 * low.at(u, v) + 0.35 * mid.at(u, v) + 0.10 * rng.unit()
                let k = 0.90 + 0.10 * fibre
                return (0.98 * k, 0.96 * k, 0.91 * k)
            }
        }
    }

    /// An opaque `n`×`n` sRGB tile from a per-pixel function (top-left origin).
    static func draw(_ n: Int, _ f: (Int, Int) -> (Double, Double, Double)) -> CGImage? {
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let (r, g, b) = f(x, y), i = (y * n + x) * 4
            px[i] = UInt8((min(max(r, 0), 1) * 255).rounded())
            px[i + 1] = UInt8((min(max(g, 0), 1) * 255).rounded())
            px[i + 2] = UInt8((min(max(b, 0), 1) * 255).rounded())
        } }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: LayerRaster.srgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// A small deterministic generator (the built-in noise must not change between launches).
struct PatternRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Smooth value noise that wraps every `period` cells (so tiles are seamless).
struct ValueNoise {
    let period: Int
    let values: [Double]
    init(period: Int, seed: UInt64) {
        self.period = period
        var r = PatternRNG(seed: seed)
        values = (0..<(period * period)).map { _ in r.unit() }
    }
    /// `u`, `v` in 0…1 over one period.
    func at(_ u: Double, _ v: Double) -> Double {
        let x = u * Double(period), y = v * Double(period)
        let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
        let fx = x - Double(x0), fy = y - Double(y0)
        func s(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        func g(_ i: Int, _ j: Int) -> Double { values[((j % period + period) % period) * period + ((i % period + period) % period)] }
        let a = g(x0, y0) + (g(x0 + 1, y0) - g(x0, y0)) * s(fx)
        let b = g(x0, y0 + 1) + (g(x0 + 1, y0 + 1) - g(x0, y0 + 1)) * s(fx)
        return a + (b - a) * s(fy)
    }
}

// MARK: - The library

/// One defined pattern in the library.
public struct PatternEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// File name in the library folder.
    public var file: String
    public var width: Int
    public var height: Int
    public init(id: String, name: String, file: String, width: Int, height: Int) {
        self.id = id; self.name = name; self.file = file; self.width = width; self.height = height
    }
}

/// The Patterns library: the built-ins, then patterns made with Edit ▸ Define Pattern…, kept in a
/// folder (`~/Library/Application Support/Photon/Patterns`: `patterns.json` and one PNG each).
public final class PatternLibrary: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()

    public init(folder: URL) { self.folder = folder }

    public static var defaultFolder: URL { DocumentPackage.supportDirectory.appendingPathComponent("Patterns", isDirectory: true) }
    /// The app's library (tests point it elsewhere).
    nonisolated(unsafe) public static var shared = PatternLibrary(folder: defaultFolder)

    private var indexURL: URL { folder.appendingPathComponent("patterns.json") }

    /// Defined patterns, oldest first (built-ins aren't listed here; see `all`).
    public var entries: [PatternEntry] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([PatternEntry].self, from: data)) ?? []
    }

    /// Every pattern a picker offers: the built-ins, then the defined ones.
    public var all: [PatternFill] {
        BuiltInPattern.allCases.map { PatternFill($0) } + entries.map { PatternFill(patternID: $0.id, name: $0.name) }
    }

    private func write(_ list: [PatternEntry]) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try e.encode(list), to: indexURL, replacing: [PatternEntry].self)
    }

    /// Edit ▸ Define Pattern…: stores `image` as a new pattern.
    @discardableResult
    public func add(name: String, image: CGImage, id: String = UUID().uuidString) throws -> PatternEntry {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = "\(id).png"
        try DocumentPackage.writePNG(image, to: folder.appendingPathComponent(file))
        try PatternTiles.keepInks(of: image, beside: folder.appendingPathComponent(file))
        return try FileLock.hold(indexURL) {
            var list = entries
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let entry = PatternEntry(id: id, name: n.isEmpty ? "Pattern \(list.count + 1)" : n, file: file, width: image.width, height: image.height)
            list.append(entry)
            lock.lock(); defer { lock.unlock() }
            try write(list)
            return entry
        }
    }

    /// One program at a time.
    func holding(_ body: () throws -> Void) throws { try FileLock.hold(indexURL, body) }

    /// Changes the list; the tiles stay.
    func reorder(_ body: (inout [PatternEntry]) -> Void) throws {
        try holding {
            var list = entries
            body(&list)
            lock.lock(); defer { lock.unlock() }
            try write(list)
        }
    }

    /// Keeps a pattern from a file as it is there, its CMYK or Lab numbers too.
    func add(_ p: PresetPattern, id: String, name: String) throws {
        guard !p.files.isEmpty else { try add(name: name, image: p.image, id: id); return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tile = folder.appendingPathComponent("\(id).png")
        for (n, u) in zip(["png"] + PresetPattern.inkNames, [tile] + PatternTiles.inkFiles(beside: tile)) { if let d = p.files[n] { try d.write(to: u, options: .atomic) } }
        try reorder { $0.append(PatternEntry(id: id, name: name, file: tile.lastPathComponent, width: p.image.width, height: p.image.height)) }
    }

    public func rename(_ id: String, to name: String) throws {
        try FileLock.hold(indexURL) {
            var list = entries
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].name = name
            lock.lock(); defer { lock.unlock() }
            try write(list)
        }
    }

    public func remove(_ id: String) throws {
        try FileLock.hold(indexURL) {
            var list = entries
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            let e = list.remove(at: i)
            lock.lock(); defer { lock.unlock() }
            try write(list)
            let tile = folder.appendingPathComponent(SafeFiles.plainName(e.file))
            for f in [tile] + PatternTiles.inkFiles(beside: tile) { try? FileManager.default.removeItem(at: f) }      // once nothing lists it
        }
    }

    public func url(for id: String) -> URL? {
        entries.first { $0.id == id }.map { folder.appendingPathComponent($0.file) }
    }

    /// A pattern by id, name (case-insensitive) or built-in name ("checker"), for agents.
    public func find(_ ref: String) -> PatternFill? {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if let b = BuiltInPattern(rawValue: r.lowercased()) ?? BuiltInPattern(id: r) { return PatternFill(b) }
        if let b = BuiltInPattern.allCases.first(where: { $0.label.caseInsensitiveCompare(r) == .orderedSame }) { return PatternFill(b) }
        if let e = entries.first(where: { $0.id == r }) ?? entries.first(where: { $0.name.caseInsensitiveCompare(r) == .orderedSame }) {
            return PatternFill(patternID: e.id, name: e.name)
        }
        return nil
    }
}

// MARK: - Tiles

public enum PatternTiles {
    final class Box: NSObject, @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 64, keepCount: 8)

    /// The pattern's tile as sRGB premultiplied RGBA (top-left origin): built-in, else the
    /// document's embedded copy (`assets`), else the library's file.
    public static func tile(_ p: PatternFill, assets: URL? = nil, library: PatternLibrary = .shared) -> CGImage? {
        if let b = BuiltInPattern(id: p.patternID) {
            let key = p.patternID as NSString
            if let hit = cache.object(forKey: key) { return hit.image }
            guard let t = b.makeTile() else { return nil }
            cache.setObject(Box(t), forKey: key)
            return t
        }
        var urls: [URL] = []
        if let a = p.assetID, let assets { urls.append(assets.appendingPathComponent(a)) }
        if let u = library.url(for: p.patternID) { urls.append(u) }
        for u in urls {
            let key = u.path as NSString
            if let hit = cache.object(forKey: key) { return hit.image }
            guard let t = load(u) else { continue }
            cache.setObject(Box(t), forKey: key)
            return t
        }
        return nil
    }

    /// An image file redrawn into sRGB premultiplied RGBA (the compositor's encoded form).
    public static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = normalized(cg)
        if cg.colorSpace?.model == .cmyk, let f = InkFiles.read(src) {      // a CMYK file's own inks come along
            var own = f.bitmap
            own.profile = f.profile
            out?.carriedInk = own
        }
        return out
    }

    public static func normalized(_ cg: CGImage) -> CGImage? {
        guard let ctx = LayerRaster.rgbaContext(cg.width, cg.height) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return ctx.makeImage()
    }

    /// The tile for Core Image, encoded: one `CIImage` for each tile, shared by every layer that
    /// shows it. With one each, a pattern changed on one of two layers could be drawn as before
    /// (SharedPictureTests, `DocumentRenderer.paintImage`).
    static func encoded(_ tile: CGImage) -> CIImage {
        let key = "\(UInt(bitPattern: ObjectIdentifier(tile)))" as NSString
        if let hit = pictures.object(forKey: key), hit.tile === tile { return hit.image }
        let p = Picture(tile)
        pictures.setObject(p, forKey: key)
        return p.image
    }
    /// Keeps its tile, so another can't take its address while this is stored.
    private final class Picture: NSObject, @unchecked Sendable {
        let tile: CGImage, image: CIImage
        init(_ t: CGImage) { tile = t; image = LayerRaster.encoded(t) }
    }
    private static let pictures = WorkingSetCache<NSString, Picture>(countLimit: 64, keepCount: 8)

    /// Forget cached tiles (a library pattern changed).
    public static func invalidate() { cache.removeAllObjects(); pictures.removeAllObjects() }

    /// The pattern tiled over `box` (CI pixels, y up), encoded premultiplied. `k` is image pixels
    /// per canvas (or content) pixel; the tiling starts at the box's top-left plus the offset.
    public static func image(_ p: PatternFill, tile: CGImage, box: CGRect, k: CGFloat) -> CIImage {
        let th = CGFloat(tile.height)
        let q = CGFloat(p.scale / 100) * k
        let a = CGFloat(p.angle * .pi / 180)
        // tile (y up) → tile top-left → scaled, rotated (counter-clockwise on screen), offset → box (y up)
        let M = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: th)
            .concatenating(CGAffineTransform(scaleX: q, y: q))
            .concatenating(CGAffineTransform(rotationAngle: -a))
            .concatenating(CGAffineTransform(translationX: CGFloat(p.offsetX) * k, y: CGFloat(p.offsetY) * k))
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: box.minX, ty: box.maxY))
        let img = encoded(tile)
        let t = NSAffineTransform()
        t.transformStruct = NSAffineTransformStruct(m11: M.a, m12: M.b, m21: M.c, m22: M.d, tX: M.tx, tY: M.ty)
        return img.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: t])
            .cropped(to: box)
    }

    /// Draws the pattern tiled over `rect` of a CG context (y up), for paint-layer fills. `k`:
    /// context pixels per content pixel.
    public static func draw(_ p: PatternFill, tile: CGImage, in ctx: CGContext, rect: CGRect, k: CGFloat) {
        let ci = image(p, tile: tile, box: rect, k: k)
        guard let cg = DocumentRenderer.context.createCGImage(ci, from: rect, format: .RGBA8, colorSpace: nil) else { return }
        ctx.draw(cg, in: rect)
    }
}

// MARK: - Documents

extension PhotonDocument {
    /// Every pattern the document uses (fill layers, shape fills, paint fills).
    public var patterns: [PatternFill] {
        var out: [PatternFill] = []
        for l in allLayers {
            switch l.content {
            case .fill(let f): if case .pattern(let p) = f.kind { out.append(p) }
            case .shape(let s): if case .pattern(let p)? = s.fill?.kind { out.append(p) }
            case .paint(let p):
                for item in p.items { if case .fill(let f) = item, let pt = f.pattern { out.append(pt) } }
            default: break
            }
            out += l.styles.flatMap(\.patterns)        // Pattern Overlay, pattern Stroke, Bevel texture
        }
        for c in comps + [lastState].compactMap({ $0 }) { out += c.layers.flatMap { $0.styles.flatMap(\.patterns) } }
        for k in video?.tracks ?? [] { out += k.style.flatMap { $0.value.flatMap(\.patterns) } }
        for f in animation?.frames ?? [] { out += f.layers.flatMap { $0.styles.flatMap(\.patterns) } }
        return out
    }

    /// Asset files the document's patterns embed (kept by garbage collection).
    public var patternAssets: Set<String> { Set(patterns.compactMap(\.assetID)) }
}

extension PatternLibrary {
    /// Copies a defined pattern's tile into the document's assets (once per pattern) and records
    /// it, so the document renders without the library. Built-ins need nothing.
    public func embed(_ p: PatternFill, into package: DocumentPackage) throws -> PatternFill {
        guard !p.isBuiltIn else { return p }
        var out = p
        let id = "pattern-\(p.patternID).png"
        if FileManager.default.fileExists(atPath: package.assetURL(id).path) { out.assetID = id; return out }
        if let a = p.assetID, FileManager.default.fileExists(atPath: package.assetURL(a).path) { return out }
        guard let src = url(for: p.patternID) else { throw DocumentError.assetMissing(p.name) }
        try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: src, to: package.assetURL(id))
        try PatternTiles.copyInks(beside: src, to: package.assetURL(id))
        out.assetID = id
        return out
    }

    /// Define Pattern from a file (agents): adds an image file to the library.
    @discardableResult
    public func add(name: String, file: URL) throws -> PatternEntry {
        guard let cg = PatternTiles.load(file) else { throw DocumentError.unreadable(file, "it isn't an image") }
        return try add(name: name.isEmpty ? file.deletingPathExtension().lastPathComponent : name, image: cg)
    }
}
