import AVFoundation
import CoreImage
import CryptoKit
import ImageIO

/// How far away things are in a photo, 0 (the nearest) to 1 (the farthest), row 0 at the top. The
/// scale is even in nearness (1 / distance), as a lens' blur is: twice as far on it is twice the blur.
public struct DepthMap: Equatable, Sendable {
    public let width: Int, height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        precondition(values.count == width * height)
        self.width = width; self.height = height; self.values = values
    }

    /// From any measure of nearness (disparity, a model's answer): the photo's own nearest and farthest
    /// become 0 and 1, leaving out a stray fifth of a percent at both ends. Holes (NaN, infinite) are
    /// filled from their neighbours. nil when nothing in it differs: a flat map tells nothing.
    public init?(nearness v: [Float], width: Int, height: Int) {
        guard width > 1, height > 1, v.count == width * height else { return nil }
        let good = v.filter(\.isFinite).sorted()
        guard good.count > v.count / 20 else { return nil }
        let lo = good[Int(Double(good.count - 1) * 0.002)], hi = good[Int((Double(good.count - 1) * 0.998).rounded())]
        guard hi - lo > max(abs(hi), abs(lo)) * 1e-4 else { return nil }
        let k = 1 / (hi - lo)
        var o = v.map { $0.isFinite ? min(max(1 - ($0 - lo) * k, 0), 1) : Float.nan }
        if good.count < v.count { Self.fillHoles(&o, width, height) }
        self.init(width: width, height: height, values: o)
    }

    /// Each hole takes the mean of its known neighbours, from the rims inwards.
    static func fillHoles(_ v: inout [Float], _ w: Int, _ h: Int) {
        var holes = v.indices.filter { !v[$0].isFinite }
        while !holes.isEmpty {
            var filled: [(Int, Float)] = [], left: [Int] = []
            for i in holes {
                let x = i % w, y = i / w
                var s: Float = 0, n: Float = 0
                for dy in -1...1 { for dx in -1...1 {
                    let a = x + dx, b = y + dy
                    guard a >= 0, b >= 0, a < w, b < h, v[b * w + a].isFinite else { continue }
                    s += v[b * w + a]; n += 1
                } }
                if n > 0 { filled.append((i, s / n)) } else { left.append(i) }
            }
            if filled.isEmpty { for i in left { v[i] = 1 }; return }
            for (i, f) in filled { v[i] = f }
            holes = left
        }
    }

    /// Grey (the depth in red, green and blue), its extent at the origin, not colour managed.
    public var image: CIImage {
        var px = [Float16](repeating: 1, count: values.count * 4)
        for i in values.indices { let f = Float16(values[i]); px[i * 4] = f; px[i * 4 + 1] = f; px[i * 4 + 2] = f }
        let data = px.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 8, size: CGSize(width: width, height: height), format: .RGBAh, colorSpace: nil)
    }

    /// The depth around a point (0…1 from the top left), 0…100: the middle one of a small patch.
    public func depth(atX x: Double, y: Double, radius: Double = 0.006) -> Double {
        area(x: x - radius, y: y - radius, w: radius * 2, h: radius * 2).map { ($0.lo + $0.hi) / 2 } ?? 0
    }

    /// The depths in an area (0…1 from the top left), 0…100, without the tenth at either end that
    /// belongs to something else in its corners; nil outside the photo.
    public func area(x: Double, y: Double, w: Double, h: Double) -> (lo: Double, hi: Double)? {
        let x0 = min(max(Int((x * Double(width)).rounded(.down)), 0), width - 1), x1 = min(max(Int(((x + w) * Double(width)).rounded(.up)), x0 + 1), width)
        let y0 = min(max(Int((y * Double(height)).rounded(.down)), 0), height - 1), y1 = min(max(Int(((y + h) * Double(height)).rounded(.up)), y0 + 1), height)
        guard x + w >= 0, y + h >= 0, x <= 1, y <= 1 else { return nil }
        var v: [Float] = []
        v.reserveCapacity((x1 - x0) * (y1 - y0))
        for j in y0..<y1 { v.append(contentsOf: values[(j * width + x0)..<(j * width + x1)]) }
        v.sort()
        return (Double(v[Int(Double(v.count - 1) * 0.1)]) * 100, Double(v[Int(Double(v.count - 1) * 0.9)]) * 100)
    }

    /// The depths under a grey mask of any size (row 0 at the top), 0…100; nil when it's (nearly) empty.
    func under(mask: [UInt8], width mw: Int, height mh: Int) -> (lo: Double, hi: Double)? {
        var bins = [Int](repeating: 0, count: 1001), n = 0
        for y in 0..<height {
            let my = min(mh - 1, y * mh / height)
            for x in 0..<width where mask[my * mw + min(mw - 1, x * mw / width)] > 200 { bins[Int(values[y * width + x] * 1000)] += 1; n += 1 }
        }
        guard n * 500 > values.count else { return nil }
        func at(_ q: Double) -> Double {
            var left = Int(Double(n) * q)
            for (i, b) in bins.enumerated() { left -= b; if left < 0 { return Double(i) / 10 } }
            return 100
        }
        return (at(0.04), at(0.96))
    }

    /// How much of the photo is at each depth, near to far, the most common one 1.
    public func histogram(bins: Int = 100) -> [Double] {
        var n = [Int](repeating: 0, count: bins)
        for v in values { n[min(bins - 1, Int(v * Float(bins)))] += 1 }
        let top = Double(max(1, n.max() ?? 1))
        return n.map { Double($0) / top }
    }

    /// The depth a photo file carries (an iPhone portrait's depth or disparity map), upright; nil without one.
    public static func inFile(_ url: URL) -> DepthMap? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        for type in [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth] {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), type) as? [AnyHashable: Any],
                  var d = try? AVDepthData(fromDictionaryRepresentation: info) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), nil) as? [CFString: Any]
            if let o = (props?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init), o != .up { d = d.applyingExifOrientation(o) }
            let pb = d.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap
            guard let v = floats(pb) else { continue }
            // a disparity of 0 or less is "not known", or as far as can be
            if let m = DepthMap(nearness: v.values, width: v.width, height: v.height) { return m }
        }
        return nil
    }

    /// The map as a photo file carries it (disparity, 16-bit float), for `CGImageDestinationAddAuxiliaryDataInfo`
    /// with `kCGImageAuxiliaryDataTypeDisparity`.
    public var fileInfo: CFDictionary {
        var px = values.map { Float16(1 - $0) }
        let data = Data(bytes: &px, count: px.count * 2)
        let description: [CFString: Any] = [kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat16, kCGImagePropertyWidth: width,
                                            kCGImagePropertyHeight: height, kCGImagePropertyBytesPerRow: width * 2]
        return [kCGImageAuxiliaryDataInfoData: data, kCGImageAuxiliaryDataInfoDataDescription: description] as CFDictionary
    }

    /// A one-channel pixel buffer's numbers, row 0 at the top.
    static func floats(_ pb: CVPixelBuffer) -> (values: [Float], width: Int, height: Int)? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var o = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let p = base + y * row
            switch CVPixelBufferGetPixelFormatType(pb) {
            case kCVPixelFormatType_DisparityFloat32, kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_OneComponent32Float:
                let q = p.assumingMemoryBound(to: Float.self); for x in 0..<w { o[y * w + x] = q[x] }
            case kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_OneComponent16Half:
                let q = p.assumingMemoryBound(to: Float16.self); for x in 0..<w { o[y * w + x] = Float(q[x]) }
            case kCVPixelFormatType_OneComponent8:
                let q = p.assumingMemoryBound(to: UInt8.self); for x in 0..<w { o[y * w + x] = Float(q[x]) / 255 }
            case kCVPixelFormatType_OneComponent16:
                let q = p.assumingMemoryBound(to: UInt16.self); for x in 0..<w { o[y * w + x] = Float(q[x]) / 65535 }
            default: return nil
            }
        }
        return (o, w, h)
    }

    /// A small map made the size of `guide` (the photo it belongs to), its edges moved onto the photo's:
    /// each pixel takes the depths around it, those of the pixels that look like it most.
    func refined(to guide: CGImage) -> DepthMap {
        let W = guide.width, H = guide.height
        guard W > 1, H > 1 else { return self }
        let big = CGRect(x: 0, y: 0, width: W, height: H), small = CGRect(x: 0, y: 0, width: width, height: height)
        let g = CIImage(cgImage: guide, options: [.colorSpace: NSNull()])
        // the photo at the map's size
        let gs = g.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(height) / Double(H),
                                                                          kCIInputAspectRatioKey: (Double(width) / Double(W)) / (Double(height) / Double(H))])
            .clampedToExtent().cropped(to: small)
        let once = LensBlurKernels.general("lbFitDepth", big, reach: CGFloat(max(W, H)),
                                           [image.clampedToExtent(), gs.clampedToExtent(), g.clampedToExtent(),
                                            CIVector(x: CGFloat(width) / CGFloat(W), y: CGFloat(height) / CGFloat(H)), 0.10])
        var px = [Float](repeating: 0, count: W * H * 4)
        AIMasks.ctx.render(once, toBitmap: &px, rowBytes: W * 16, bounds: big, format: .RGBAf, colorSpace: nil)
        return DepthMap(width: W, height: H, values: (0..<(W * H)).map { min(max(px[$0 * 4], 0), 1) })
    }

    /// 16-bit grey PNG and back, for keeping it on disk.
    func png() -> Data? {
        var px = values.map { UInt16(($0 * 65535).rounded()).bigEndian }
        let data = Data(bytes: &px, count: px.count * 2)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: [CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), .byteOrder16Big], provider: provider, decode: nil,
                               shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, cg, nil)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }

    init?(png: Data) {
        guard let s = CGImageSourceCreateWithData(png as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(s, 0, nil),
              cg.bitsPerComponent == 16, cg.bitsPerPixel == 16, let d = cg.dataProvider?.data as Data? else { return nil }
        let w = cg.width, h = cg.height, row = cg.bytesPerRow, little = cg.byteOrderInfo == .order16Little
        guard d.count >= row * (h - 1) + w * 2 else { return nil }
        var v = [Float](repeating: 0, count: w * h)
        d.withUnsafeBytes { p in
            for y in 0..<h { for x in 0..<w {
                let n = p.loadUnaligned(fromByteOffset: y * row + x * 2, as: UInt16.self)
                v[y * w + x] = Float(little ? UInt16(littleEndian: n) : UInt16(bigEndian: n)) / 65535
            } }
        }
        self.init(width: w, height: h, values: v)
    }
}

/// A photo's depth, where it came from, and the depths its subject is at.
public struct PhotoDepth: Equatable, Sendable {
    public let map: DepthMap
    /// How much of the photo is at each depth (`DepthMap.histogram`), for the Focal Range.
    public let bars: [Double]
    /// "file" (the photo carries its depth) or the engine's name.
    public var source: String
    /// The depths of the photo's subject, 0…100; nil when no subject was found.
    public var subject: ClosedRange<Double>?

    public init(map: DepthMap, source: String, subject: ClosedRange<Double>? = nil) { self.map = map; bars = map.histogram(bins: 64); self.source = source; self.subject = subject }

    public var fromFile: Bool { source == "file" }

    /// Subject Focus: the subject's depths sharp, with a little to spare; without a subject, what's in
    /// the middle of the picture.
    public var subjectFocus: FocalRange {
        if let s = subject { return FocalRange(sharp: s.lowerBound - 2, s.upperBound + 2) }
        let m = map.area(x: 0.4, y: 0.4, w: 0.2, h: 0.2) ?? (0, 20)
        return FocalRange(sharp: m.lo - 2, m.hi + 2)
    }

    /// Point/Area Focus. A point keeps a slice around its depth sharp, an area everything in it.
    public func focus(x: Double, y: Double, w: Double = 0, h: Double = 0) -> FocalRange {
        if w > 0.01, h > 0.01, let a = map.area(x: x, y: y, w: w, h: h) { return FocalRange(sharp: a.lo - 2, a.hi + 2) }
        let d = map.depth(atX: x + w / 2, y: y + h / 2)
        return FocalRange(sharp: d - 5, d + 5)
    }

    /// The range `p` keeps in focus on this photo.
    public func range(_ p: LensBlurParams) -> FocalRange { p.range ?? subjectFocus }
}

/// Works out the depth of photos, and keeps it: in memory for the photos in use, and on disk, so a
/// photo is only looked at once. Drawing asks here.
///
/// The depth belongs to the photo's file, as it is upright: it doesn't change with the edits.
public enum PhotoDepths {
    /// Where the maps live (`EngineScope.depthMaps` for tests).
    public static var folder: URL {
        EngineScope.current?.depthMaps ?? DocumentPackage.supportDirectory.appendingPathComponent("DepthMaps", isDirectory: true)
    }

    /// The app sets this: drawing on the main thread never waits for a photo's depth. It's worked out
    /// in the background, `changed` is posted, and the photo is drawn again.
    nonisolated(unsafe) public static var asksInBackground = false
    /// Posted on the main thread when a photo's depth is there (or can't be had). Its object: the photo's URL.
    public static let changed = Notification.Name("PhotonDepthChanged")

    public enum State: Equatable, Sendable {
        case ready(PhotoDepth)
        case working
        /// Why there's none.
        case missing(String)
    }

    struct Entry { var depth: PhotoDepth?; var image: CIImage?; var why = "" }
    nonisolated(unsafe) private static var memory: [(key: String, entry: Entry)] = []
    nonisolated(unsafe) private static var working: Set<String> = []
    private static let lock = NSLock()
    private static let turn = NSRecursiveLock()          // one photo at a time: the model and Vision are big
    private static let limit = 4

    private static func remembered(_ key: String) -> Entry? {
        lock.withLock {
            guard let i = memory.firstIndex(where: { $0.key == key }) else { return nil }
            let m = memory.remove(at: i); memory.append(m)
            return m.entry
        }
    }
    private static func remember(_ key: String, _ e: Entry) {
        lock.withLock {
            memory.removeAll { $0.key == key }
            memory.append((key, e))
            if memory.count > limit { memory.removeFirst() }
        }
    }

    /// Photos without a depth map are looked at again (a model was installed).
    public static func forgetMissing() { lock.withLock { memory.removeAll { $0.entry.depth == nil } } }
    static func forgetAll() { lock.withLock { memory.removeAll() } }

    /// The file and, for a RAW, whether the decoder straightens it by its profile (that moves the picture).
    static func key(_ url: URL, isRAW: Bool, lensProfile: Bool) -> String {
        var d = Data(url.standardizedFileURL.path.utf8)
        if isRAW, lensProfile { d.append(Data("|profile".utf8)) }
        // tests with folders of their own don't share memory
        if let f = EngineScope.current?.depthMaps { d.append(Data(f.path.utf8)) }
        return "depth-" + SHA256.hash(data: d).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: on disk

    private struct Info: Codable { var version = 1; var source: String; var modified: Double; var subject: [Double]? }
    private static func modified(_ url: URL) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }
    private static func files(_ key: String) -> (png: URL, json: URL) { (folder.appendingPathComponent(key + ".png"), folder.appendingPathComponent(key + ".json")) }

    private static func load(_ key: String, _ url: URL) -> PhotoDepth? {
        let f = files(key)
        guard let j = try? Data(contentsOf: f.json), let i = try? JSONDecoder().decode(Info.self, from: j), i.version == 1,
              abs(i.modified - modified(url)) < 1, let p = try? Data(contentsOf: f.png), let m = DepthMap(png: p) else { return nil }
        let s = i.subject.flatMap { $0.count == 2 && $0[0] <= $0[1] ? $0[0]...$0[1] : nil }
        return PhotoDepth(map: m, source: i.source, subject: s)
    }

    private static func store(_ d: PhotoDepth, _ key: String, _ url: URL) {
        guard let png = d.map.png(), let j = try? JSONEncoder().encode(Info(source: d.source, modified: modified(url), subject: d.subject.map { [$0.lowerBound, $0.upperBound] })) else { return }
        let f = files(key)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png.write(to: f.png, options: .atomic)
        try? j.write(to: f.json, options: .atomic)
    }

    // MARK: asking

    /// The depth of a photo, worked out if need be. Throws with the reason when it can't be had.
    @discardableResult
    public static func compute(url: URL, isRAW: Bool, lensProfile: Bool = true) throws -> PhotoDepth {
        let k = key(url, isRAW: isRAW, lensProfile: lensProfile)
        return try turn.withLock {
            if let r = remembered(k) {
                if let d = r.depth { return d }
                throw DepthError.none(r.why)
            }
            if let d = load(k, url) { remember(k, Entry(depth: d, image: d.map.image)); return d }
            do {
                let d = try work(url: url, isRAW: isRAW, lensProfile: lensProfile)
                store(d, k, url)
                remember(k, Entry(depth: d, image: d.map.image))
                return d
            } catch {
                remember(k, Entry(depth: nil, image: nil, why: error.localizedDescription))
                throw error
            }
        }
    }

    /// The long edge of the kept maps.
    static let edge: CGFloat = 2048

    private static func work(url: URL, isRAW: Bool, lensProfile: Bool) throws -> PhotoDepth {
        let src = try SourceImage(url: url, isRAW: isRAW)
        guard let guide = SubjectEngines.cgImage(src.image(light: LightParams(), maxDimension: edge, lensProfile: lensProfile), maxEdge: edge) else { throw SourceError.unreadable(url) }
        var map: DepthMap, source = "file"
        if let m = DepthMap.inFile(url) {
            map = m
        } else {
            let e = try DepthEngines.current()
            map = try e.depth(of: guide)
            source = e.name
        }
        map = map.refined(to: guide)
        var subject: ClosedRange<Double>?
        if let m = SubjectMasker.vision(guide) {
            let g = SubjectEngines.grey(m)
            if let r = map.under(mask: g.greyBytes(), width: g.width, height: g.height) { subject = r.lo...max(r.lo, r.hi) }
        }
        return PhotoDepth(map: map, source: source, subject: subject)
    }

    /// What's known now. With `ask`, the depth of a photo not looked at yet is worked out in the background.
    public static func state(url: URL, isRAW: Bool, lensProfile: Bool = true, ask: Bool = true) -> State {
        let k = key(url, isRAW: isRAW, lensProfile: lensProfile)
        if let r = remembered(k) { return r.depth.map(State.ready) ?? .missing(r.why) }
        if ask { request(k, url, isRAW, lensProfile) }
        return .working
    }

    private static func request(_ k: String, _ url: URL, _ isRAW: Bool, _ lensProfile: Bool) {
        guard lock.withLock({ working.insert(k).inserted }) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            LensBlur.warmUp()            // first: once the depth is known, the main thread draws with it
            _ = try? compute(url: url, isRAW: isRAW, lensProfile: lensProfile)
            lock.withLock { _ = working.remove(k) }
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: url) }
        }
    }

    /// The depth to draw `src` with; nil when there's none (yet).
    static func forDrawing(_ src: SourceImage, _ e: EditSettings) -> (depth: PhotoDepth, image: CIImage)? {
        let k = key(src.url, isRAW: src.isRAW, lensProfile: e.lens.profile)
        if remembered(k) == nil {
            if asksInBackground, Thread.isMainThread { request(k, src.url, src.isRAW, e.lens.profile); return nil }
            _ = try? compute(url: src.url, isRAW: src.isRAW, lensProfile: e.lens.profile)
        }
        guard let r = remembered(k), let d = r.depth, let i = r.image else { return nil }
        return (d, i)
    }
}

public enum DepthError: Error, LocalizedError {
    case notInstalled
    case unusable(String)
    case none(String)
    public var errorDescription: String? {
        switch self {
        case .notInstalled: "This photo has no depth map, and the depth model isn't installed. \(DepthModel.installHint)"
        case .unusable(let s), .none(let s): s
        }
    }
}

// MARK: - Points

extension Pipeline {
    /// A point on the photo as masks have it (after Transform, before crop, 0…1 from the top left), on the
    /// photo before Transform: where Lens Blur's brushes keep theirs.
    public static func beforeTransform(_ p: CGPoint, _ sourceSize: CGSize, _ e: EditSettings) -> CGPoint {
        let s = e.workingSize(sourceSize), W = Double(s.width), H = Double(s.height)
        guard W > 0, H > 0 else { return p }
        let q = Geometry.outputMatrix(e.transform, width: W, height: H).inverse().apply(Double(p.x) * W, Double(p.y) * H)
        return CGPoint(x: q.x / W, y: q.y / H)
    }

    /// The same point on the photo's depth map: before Distortion and the quarter turns too.
    public static func onDepthMap(_ p: CGPoint, _ sourceSize: CGSize, _ e: EditSettings) -> CGPoint {
        var q = beforeTransform(p, sourceSize, e)
        if e.lens.distortion != 0 { q = Lens.undistorted(q, amount: e.lens.distortion, size: e.workingSize(sourceSize)) }
        switch e.quarterTurns {
        case 1: return CGPoint(x: q.y, y: 1 - q.x)
        case 2: return CGPoint(x: 1 - q.x, y: 1 - q.y)
        case 3: return CGPoint(x: 1 - q.y, y: q.x)
        default: return q
        }
    }
}

extension Lens {
    /// Where the corrected photo's point `p` (0…1) came from.
    static func undistorted(_ p: CGPoint, amount: Double, size: CGSize) -> CGPoint {
        let w = Double(size.width), h = Double(size.height), k = coefficient(amount), s = fillScale(k: k, width: w, height: h)
        let dx = (Double(p.x) - 0.5) * w, dy = (Double(p.y) - 0.5) * h
        let f = s * (1 + k * (dx * dx + dy * dy) * 4 / (w * w + h * h))
        return CGPoint(x: 0.5 + dx * f / w, y: 0.5 + dy * f / h)
    }
}
