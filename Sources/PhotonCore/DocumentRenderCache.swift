import CoreGraphics
import CoreImage
import Foundation

/// The compositor's caches. Everything is keyed by content, so an edit only misses for what it
/// changed:
/// - developed image rasters per (asset, settings, size bucket): moving, scaling within a bucket
///   and every other layer's edits never re-develop a photo;
/// - drawn rasters (paint, text, shapes, vector masks) per content hash and pixel size;
/// - frozen masks and embedded bitmaps per file;
/// - the composite of the top-level layers below the one being edited, so dragging a slider on
///   a top adjustment layer only re-runs that layer.
/// Thread-safe: `WorkingSetCache` (what's in use survives low memory) plus a lock for the bookkeeping, and one lock per decoded source.
final class DocumentRenderCache: @unchecked Sendable {
    /// `bitmap`: what the image was made from, for paint (Core Image doesn't give it back).
    final class Box: NSObject, @unchecked Sendable {
        let image: CIImage, bitmap: CGImage?
        init(_ i: CIImage, bitmap: CGImage? = nil) { image = i; self.bitmap = bitmap }
    }
    final class CGBox: NSObject, @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }
    /// A decoded asset. `SourceImage` isn't thread-safe, so its users hold `lock`.
    final class Source: NSObject, @unchecked Sendable {
        let image: SourceImage
        let lock = NSLock()
        init(_ i: SourceImage) { image = i }
    }

    /// Rasters bigger than this (px) stay lazy recipes instead of being rendered into memory
    /// (full-size exports), so the cache never holds several 24 MP float copies.
    static let maxMaterializedPixels = 4096 * 4096

    let developed: WorkingSetCache<NSString, Box>
    let drawn = WorkingSetCache<NSString, Box>(costLimit: 600_000_000, keepCount: 512, keepCost: 200_000_000)
    let files: WorkingSetCache<NSString, Box>
    let bitmaps = WorkingSetCache<NSString, CGBox>(countLimit: 32, keepCount: 2)
    let sources: WorkingSetCache<NSString, Source>
    let prefixes = WorkingSetCache<NSNumber, Box>(countLimit: 4, costLimit: 400_000_000, keepCount: 1)

    init() {
        developed = .init(costLimit: 1_200_000_000, keepCount: 64, keepCost: 300_000_000)
        files = .init(countLimit: 64, keepCount: 8)
        sources = .init(countLimit: 12, keepCount: 2)
    }
    /// One plane of a CMYK document: photos and files are the document's, the rest its own.
    init(sharing c: DocumentRenderCache) { developed = c.developed; files = c.files; sources = c.sources }

    private let lock = NSLock()
    /// How often a photo was developed and a render resumed from a cached prefix (for tests).
    private(set) var developRuns = 0
    private(set) var prefixResumes = 0
    func count(develop: Bool) { lock.lock(); if develop { developRuns += 1 } else { prefixResumes += 1 }; lock.unlock() }
    /// Paint layers without their last item, looked for in `drawn`.
    let wanted = WantedTwice()
    /// How often a paint, text, shape or vector-mask raster was drawn (cache misses, for tests).
    private(set) var drawRuns = 0
    func countDraw() { lock.lock(); drawRuns += 1; lock.unlock() }
    /// How often a paint layer was drawn from the picture without its last item (for tests).
    private(set) var paintResumes = 0
    func countPaintResume() { lock.lock(); paintResumes += 1; lock.unlock() }
    private var settingsMemo: [UUID: (EditSettings, Int)] = [:]
    /// The frame kept of each video layer: only the last one drawn, or playing would fill the memory.
    private var videoFrames: [UUID: (picture: NSString, source: NSString)] = [:]
    func onlyVideoFrame(_ layer: UUID, _ key: NSString, source: NSString) {
        lock.lock(); let old = videoFrames[layer]; videoFrames[layer] = (key, source); lock.unlock()
        guard let old else { return }
        if old.picture != key { developed.removeObject(forKey: old.picture) }
        if old.source != source { sources.removeObject(forKey: old.source) }
    }
    private var lastPrefixHashes: [Int] = []

    func removeAll() {
        developed.removeAllObjects(); drawn.removeAllObjects(); files.removeAllObjects()
        bitmaps.removeAllObjects(); sources.removeAllObjects(); prefixes.removeAllObjects()
        lock.lock(); settingsMemo = [:]; lastPrefixHashes = []; visibleRects = [:]; lock.unlock()
    }

    /// Where pixel layers have pixels (VisibleBounds.swift), by what's on them; .null = nowhere.
    private var visibleRects: [Int: CGRect] = [:]
    func visible(_ key: Int) -> CGRect? { lock.lock(); defer { lock.unlock() }; return visibleRects[key] }
    func setVisible(_ r: CGRect, _ key: Int) {
        lock.lock(); defer { lock.unlock() }
        if visibleRects.count > 500 { visibleRects = [:] }
        visibleRects[key] = r
    }

    // MARK: Materialising

    /// Renders `img` into memory (half float, no colour matching) and returns an image backed by
    /// those pixels, with the same extent. Large images are returned as they are.
    static func materialize(_ img: CIImage, context: CIContext) -> (CIImage, Int) {
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, h > 0, w * h <= maxMaterializedPixels, !ext.isInfinite else { return (img, 0) }
        // in its own mapping, unmapped when the cache lets it go (a freed malloc block this big
        // stays in the process: closing a document didn't give its rasters back)
        let buf = MappedBytes()
        buf.resize(to: w * h * 8)
        guard let base = buf.base else { return (img, 0) }
        context.render(img, toBitmap: base, rowBytes: w * 8, bounds: ext, format: .RGBAh, colorSpace: nil)
        let out = CIImage(bitmapData: buf.data(), bytesPerRow: w * 8, size: ext.size, format: .RGBAh, colorSpace: nil)
            .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
        return (out, w * h * 8)
    }

    // MARK: Prefix bookkeeping

    /// Records this render's top-level prefix hashes and returns the first index that changed
    /// since the last render (the layer being edited), or nil the first time.
    func hotIndex(_ hashes: [Int]) -> Int? {
        lock.lock(); defer { lock.unlock() }
        let last = lastPrefixHashes
        lastPrefixHashes = hashes
        guard !last.isEmpty else { return nil }
        var i = 0
        while i < hashes.count, i < last.count, hashes[i] == last[i] { i += 1 }
        return i
    }

    // MARK: Hashing

    /// A hash of an image layer's develop settings, memoised per layer (settings are large).
    func settingsHash(_ id: UUID, _ e: EditSettings) -> Int {
        lock.lock()
        if let (s, h) = settingsMemo[id], s == e { lock.unlock(); return h }
        lock.unlock()
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        var hasher = Hasher()
        // every byte: on macOS 26 and earlier `Data` hashes only its first 80, so Exposure 1 and 2
        // were the same settings and the picture stayed as it was
        ((try? enc.encode(e)) ?? Data()).withUnsafeBytes { hasher.combine(bytes: $0) }
        let h = hasher.finalize()
        lock.lock(); settingsMemo[id] = (e, h); lock.unlock()
        return h
    }

    /// Everything about a layer that changes how it renders (recursively for groups).
    func hash(_ l: DocLayer, into h: inout Hasher) {
        h.combine(l.id); h.combine(l.visible); h.combine(l.opacity); h.combine(l.fill); h.combine(l.blend)
        h.combine(l.isBackground)                       // Deep knockout stops at it
        h.combine(l.clipped); h.combine(l.mask); h.combine(l.vectorMask); h.combine(l.styles); h.combine(l.blendIf)
        h.combine(l.advancedBlending)   // blending agent: Advanced Blending
        h.combine(l.filters); h.combine(l.filterMask)   // smart filters agent
        for f in l.filters where f.kind == .plugIn { h.combine(f.plugInState) }
        StackRoom.with { hashContent(l, into: &h) }          // (a group's layers are in this)
    }

    func hashContent(_ l: DocLayer, into h: inout Hasher) {
        if let f = l.backgroundFills { h.combine(f) }
        switch l.content {
        case .image(let i):
            h.combine(0); h.combine(i.assetID); h.combine(i.pixelWidth); h.combine(i.pixelHeight)
            h.combine(i.transform); h.combine(i.erase); h.combine(i.eraseAreas); h.combine(settingsHash(l.id, i.settings))
            h.combine(i.linkedPath); h.combine(i.linkedModified); h.combine(i.reinterpret)
        case .paint(let p):
            h.combine(1); h.combine(p.items); h.combine(p.bitmapAssetID)
            h.combine(p.width); h.combine(p.height); h.combine(p.transform)
        case .adjustment(let a): h.combine(2); h.combine(a)
        case .fill(let f): h.combine(3); h.combine(f)
        case .text(let t): h.combine(4); h.combine(t)
        case .shape(let s): h.combine(5); h.combine(s)
        case .group(let g):
            h.combine(6); h.combine(g.passThrough); h.combine(g.artboard); h.combine(g.children.count)
            for c in g.children { hash(c, into: &h) }
        }
    }
}
