import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Draws a book's pages, for the screen, a PDF or JPEGs alike.
public final class BookRenderer: @unchecked Sendable {
    public let book: Book
    /// Photos that couldn't be read or found: their cells stay empty.
    public private(set) var failed: [SlideshowExport.Failed] = []
    private let find: (String) -> SlidePhoto?
    private let preview: Double?
    private let cache: Cache
    /// Its photos' places among the book's, for Sequence.
    private let numbers: [String: Int]
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    fileprivate final class Key: NSObject {
        let photo: String, edit: EditSettings, w: Int, h: Int
        init(_ p: SlidePhoto, _ s: CGSize) { photo = p.item.id.path; edit = p.settings; w = Int(s.width); h = Int(s.height) }
        override var hash: Int { var x = Hasher(); x.combine(photo); x.combine(w); x.combine(h); return x.finalize() }
        override func isEqual(_ o: Any?) -> Bool { (o as? Key).map { $0.photo == photo && $0.w == w && $0.h == h && $0.edit == edit } ?? false }
    }
    private final class Drawn { let cg: CGImage; init(_ cg: CGImage) { self.cg = cg } }

    /// Whole photos at the sizes the preview shows them, so that one can be dragged in its cell and pages redrawn.
    public final class Cache: @unchecked Sendable {
        private let made = NSCache<Key, Drawn>()
        private let lock = NSLock()
        private var sizes: [String: (EditSettings, CGSize)] = [:]
        public init() { made.totalCostLimit = 400 << 20 }
        fileprivate func picture(_ k: Key, _ make: () throws -> CGImage) rethrows -> CGImage {
            if let d = made.object(forKey: k) { return d.cg }
            let cg = try make()
            made.setObject(Drawn(cg), forKey: k, cost: cg.width * cg.height * 4)
            return cg
        }
        fileprivate func size(_ p: SlidePhoto) throws -> CGSize {
            let id = p.item.id.path
            if let s = lock.withLock({ sizes[id].flatMap { $0.0 == p.settings ? $0.1 : nil } }) { return s }
            let s = try p.opened().whole
            lock.withLock { sizes[id] = (p.settings, s) }
            return s
        }
    }

    /// `preview`: the screen's pixels an inch; quicker and not sharpened, and without the bleed.
    public init(_ b: Book, preview: Double? = nil, cache: Cache = Cache(), find: @escaping (String) -> SlidePhoto?) throws {
        if let p = b.problem { throw ModuleProblem(p) }
        book = b; self.preview = preview; self.cache = cache; self.find = find
        numbers = Dictionary(uniqueKeysWithValues: b.photos.enumerated().map { ($1, $0 + 1) })
    }

    /// Points outside the trimmed page.
    public var bleed: Double { preview == nil ? book.bleed * 72 : 0 }
    /// What's drawn, points.
    public var sheet: CGSize { CGSize(width: book.pageSize.width + 2 * bleed, height: book.pageSize.height + 2 * bleed) }

    /// How a photo of `size` lies in `cell`: the whole of it as drawn, and the box where it shows.
    public static func lie(_ size: CGSize, in cell: CGRect, _ c: Book.Cell) -> (whole: CGSize, shown: CGRect) {
        let fill = max(cell.width / size.width, cell.height / size.height), fit = min(cell.width / size.width, cell.height / size.height), k = max(fit, fill * c.zoom)
        let whole = CGSize(width: size.width * k, height: size.height * k), w = min(whole.width, cell.width), h = min(whole.height, cell.height)
        return (whole, CGRect(x: cell.midX - w / 2, y: cell.midY - h / 2, width: w, height: h))
    }
    /// The same for a photo of the book, points; nil when it can't be read.
    public func lie(_ p: SlidePhoto, in cell: CGRect, _ c: Book.Cell) -> (whole: CGSize, shown: CGRect)? { (try? cache.size(p)).map { Self.lie($0, in: cell, c) } }

    /// A cell's box on its page as it's drawn: a full page's photo covers the bleed too.
    private func box(_ r: CGRect, _ l: Book.Layout) -> CGRect { l.isFull ? r.insetBy(dx: -bleed, dy: -bleed) : r }

    /// Draws page `i`. `c` counts in points from the sheet's bottom left.
    public func draw(_ i: Int, in c: CGContext, cancelled: () -> Bool = { false }) throws {
        let page = book.pages[i], H = book.pageSize.height, back = page.background ?? book.background
        c.saveGState()
        defer { c.restoreGState() }
        c.setFillColor(back.cg()); c.fill(CGRect(origin: .zero, size: sheet))
        c.translateBy(x: bleed, y: bleed)
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        let ink: Book.RGB = back.r * 0.2126 + back.g * 0.7152 + back.b * 0.0722 < 0.4 ? .white : .black
        let boxes = page.layout.boxes(book.pageSize)
        for (cell, r) in zip(page.cells, boxes.photos) {
            if cancelled() { throw CancellationError() }
            guard let path = cell.photo else { continue }
            do {
                guard let p = find(path) else { throw ModuleProblem("The photo isn't there.") }
                let words = page.layout.isFull ? "" : cell.caption ?? book.photoText.text(p.item, number: numbers[path] ?? 1, of: numbers.count, custom: "")
                var r = box(r, page.layout)
                let line = words.isEmpty ? 0 : book.photoTextSize * 1.75
                r.size.height = max(1, r.height - line)
                let at = Self.lie(try cache.size(p), in: r, cell)
                try autoreleasepool { try picture(p, cell, at.whole, at.shown, up(at.shown), c) }
                if !words.isEmpty {
                    PageText.line(words, size: book.photoTextSize, color: ink, in: CGRect(x: r.minX, y: at.shown.maxY + book.photoTextSize * 0.3, width: r.width, height: line), c, height: H)
                }
            } catch {
                let u = URL(fileURLWithPath: path)
                if !failed.contains(where: { $0.photo == u }) { failed.append(.init(photo: u, why: error.localizedDescription)) }
            }
        }
        if let t = boxes.text {
            let over = page.layout == .title
            PageText.draw(page.text, size: page.textSize, color: over ? .white : ink, in: t, page.anchor, c, height: H, shadow: over)
        }
        if let n = book.number(i), book.pageNumbers != .off, !page.layout.isFull, page.layout != .blank {
            let right = book.spreads.contains { $0.right == i }
            PageText.draw("\(n)", size: 9, color: ink, in: CGRect(x: 36, y: H - 24, width: book.pageSize.width - 72, height: 12),
                          book.pageNumbers == .center ? .center : right ? .right : .left, c, height: H, shadow: false)
        }
    }

    private func picture(_ p: SlidePhoto, _ cell: Book.Cell, _ whole: CGSize, _ shown: CGRect, _ at: CGRect, _ c: CGContext) throws {
        let k = (preview ?? book.resolution) / 72
        let target = CGSize(width: max(1, (shown.width * k).rounded()), height: max(1, (shown.height * k).rounded()))
        // the whole photo's size in the same pixels, never less than what shows of it
        let all = CGSize(width: max(target.width, (whole.width * k).rounded()), height: max(target.height, (whole.height * k).rounded()))
        c.saveGState()
        defer { c.restoreGState() }
        c.interpolationQuality = .high
        if preview != nil, all.width * all.height <= 24_000_000 {
            let cg = try cache.picture(Key(p, all)) {
                let (img, size) = try p.opened().scaled(covering: all)
                return try made(SlidePhoto.Opened.part(img, size, all, .zero), all, p)
            }
            c.clip(to: at)
            let w = CGFloat(all.width) / target.width * at.width, h = CGFloat(all.height) / target.height * at.height
            c.draw(cg, in: CGRect(x: at.minX - (w - at.width) / 2 * (1 + cell.x), y: at.minY - (h - at.height) / 2 * (1 - cell.y), width: w, height: h))
            return
        }
        let (img, size) = try p.opened().scaled(covering: all)
        var part = SlidePhoto.Opened.part(img, size, target, CGPoint(x: cell.x, y: cell.y))
        if preview == nil, let a = OutputSharpening.Amount(rawValue: book.sharpening.rawValue) { part = OutputSharpening(book.media == .glossy ? .glossy : .matte, a).apply(part, resolution: book.resolution) }
        var cg = try made(part, target, p)
        if preview == nil, let d = CGDataProvider(data: ImageWriter.encode(cg, format: .jpeg, quality: Int(book.quality), metadata: [:]) as CFData),
           let j = CGImage(jpegDataProviderSource: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent) { cg = j }          // so that the PDF can be sent
        c.draw(cg, in: at)
    }

    private func made(_ img: CIImage, _ size: CGSize, _ p: SlidePhoto) throws -> CGImage {
        guard let cg = Exporter.context.createCGImage(img, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Self.space) else { throw SourceError.unreadable(p.item.master) }
        return cg
    }

    /// Page `i` as a picture.
    public func image(_ i: Int, cancelled: () -> Bool = { false }) throws -> CGImage {
        let k = (preview ?? book.resolution) / 72, w = max(1, Int((sheet.width * k).rounded())), h = max(1, Int((sheet.height * k).rounded()))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Self.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ModuleProblem("There isn't enough memory to draw the page.")
        }
        c.scaleBy(x: CGFloat(w) / sheet.width, y: CGFloat(h) / sheet.height)
        try draw(i, in: c, cancelled: cancelled)
        guard let cg = c.makeImage() else { throw ModuleProblem("There isn't enough memory to draw the page.") }
        return cg
    }

    // MARK: Files

    private func check() throws {
        guard !book.pages.isEmpty else { throw ModuleProblem("The book has no pages.") }
    }
    private func finish() throws {
        let asked = Set(book.photos.map { URL(fileURLWithPath: $0) })
        if let f = failed.first, asked.subtracting(failed.map(\.photo)).isEmpty { throw ModuleProblem("None of the photos could be read. \(f.photo.lastPathComponent): \(f.why)") }
    }

    /// The book as a PDF, a page a page, with where to cut it marked for the printer (TrimBox).
    public func pdf(to url: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> PrintExport.Made {
        try check()
        try SafeFiles.checkOutput(url, madeFrom: book.photos.map { let u = URL(fileURLWithPath: $0); return VirtualCopy.parse(u)?.master ?? u })
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("photon-book-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: work) }
        var all = CGRect(origin: .zero, size: sheet), trim = CGRect(origin: CGPoint(x: bleed, y: bleed), size: book.pageSize)
        guard let c = CGContext(work as CFURL, mediaBox: &all, nil) else { throw ModuleProblem("The PDF couldn't be made.") }
        let info = [kCGPDFContextTrimBox: Data(bytes: &trim, count: MemoryLayout<CGRect>.size), kCGPDFContextBleedBox: Data(bytes: &all, count: MemoryLayout<CGRect>.size)] as CFDictionary
        do {
            for i in book.pages.indices {
                if cancelled() { throw CancellationError() }
                c.beginPDFPage(info)
                try autoreleasepool { try draw(i, in: c, cancelled: cancelled) }
                c.endPDFPage()
                progress(i + 1, book.pages.count)
            }
        } catch { c.closePDF(); throw error }
        c.closePDF()
        try finish()
        try FileHygiene.makeDirectory(url.deletingLastPathComponent())
        try FileHygiene.write(Data(contentsOf: work, options: .mappedIfSafe), to: url)
        return .init(url: url, pages: book.pages.count, failed: failed)
    }

    /// Its pages as numbered JPEGs in a new folder.
    public func jpegs(to folder: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> PrintExport.Made {
        try check()
        let name = folder.lastPathComponent, meta: [CFString: Any] = [kCGImagePropertyDPIWidth: book.resolution, kCGImagePropertyDPIHeight: book.resolution]
        let out = try ModuleFiles.folder(folder) { work in
            for i in book.pages.indices {
                if cancelled() { throw CancellationError() }
                let d = try autoreleasepool { ImageWriter.encode(try image(i, cancelled: cancelled), format: .jpeg, quality: Int(book.quality), metadata: meta) }
                try FileHygiene.write(d, to: work.appendingPathComponent(String(format: "%@-%03d.jpg", name, i + 1)))
                progress(i + 1, book.pages.count)
            }
            try finish()
        }
        return .init(url: out, pages: book.pages.count, failed: failed)
    }
}
