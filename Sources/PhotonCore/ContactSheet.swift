import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Automate ▸ Contact Sheet II: photos in a grid of thumbnails, with their file names under
/// them, on as many pages as they need. Each page is a document of its own (ContactSheet-001, -002…).
///
/// A photo goes on the page with its Photon edits, at the size it is printed there, so a sheet of
/// RAWs stays small. Without Flatten All Layers each photo and each caption is a layer.
public struct ContactSheet: Codable, Equatable, Sendable {
    /// Photoshop's Place menu.
    public enum Order: String, Codable, CaseIterable, Sendable {
        case across, down
        public var label: String { self == .across ? "across first" : "down first" }
    }

    // Document. Photoshop's 8 × 10 inches at 300 pixels/inch.
    public var width = 2400
    public var height = 3000
    public var ppi = 300.0
    public var colorSpace = DocColorSpace.sRGB
    public var bitDepth = 8
    public var flatten = true
    // Thumbnails
    public var order = Order.across
    public var columns = 5
    public var rows = 6
    /// Rotate For Best Fit: a photo is turned a quarter when it comes out larger that way.
    public var rotate = false
    /// Use Auto-Spacing; off = `horizontal` and `vertical`.
    public var autoSpacing = true
    /// Pixels between thumbnails, and at the page's edges.
    public var horizontal = 24.0
    public var vertical = 24.0
    // Use Filename as Caption
    public var caption = true
    public var font = "HelveticaNeue"
    /// Points.
    public var fontSize = 12.0

    public init() {}

    public static let sizes = 1...30_000
    /// Photoshop's most columns or rows.
    public static let cells = 1...100
    /// The smallest a photo's side of the cell can be, px.
    static let smallest = 8.0

    public var perPage: Int { columns * rows }
    public func pages(for count: Int) -> Int { count <= 0 ? 0 : (count + perPage - 1) / perPage }

    /// Pixels between thumbnails across and down.
    var gaps: (x: Double, y: Double) {
        let auto = max(1, (Double(min(width, height)) / 100).rounded())
        return autoSpacing ? (auto, auto) : (horizontal, vertical)
    }
    /// The height kept for a caption, px.
    var captionHeight: Double { caption ? (fontSize * 1.4 * ppi / 72).rounded(.up) : 0 }

    /// Where cell `i` of a page puts its photo and its caption, canvas px from the top left.
    public func cell(_ i: Int) -> (photo: CGRect, caption: CGRect) {
        let column = order == .across ? i % columns : i / rows
        let row = order == .across ? i / columns : i % rows
        let g = gaps
        let w = (Double(width) - g.x * Double(columns + 1)) / Double(columns)
        let h = (Double(height) - g.y * Double(rows + 1)) / Double(rows)
        let x = g.x + (w + g.x) * Double(column), y = g.y + (h + g.y) * Double(row)
        let c = captionHeight
        return (CGRect(x: x, y: y, width: max(0, w), height: max(0, h - c)), CGRect(x: x, y: y + h - c, width: max(0, w), height: c))
    }

    /// Why this sheet can't be made; nil when it can.
    public var problem: String? {
        guard Self.sizes.contains(width), Self.sizes.contains(height) else { return "The page is 1 to 30,000 pixels each way." }
        guard ppi >= 1, ppi <= 10_000 else { return "The resolution is 1 to 10,000 pixels/inch." }
        guard Self.cells.contains(columns), Self.cells.contains(rows) else { return "Columns and rows are 1 to 100." }
        guard horizontal >= 0, vertical >= 0, horizontal.isFinite, vertical.isFinite else { return "Spacing can't be below 0." }
        guard !caption || (fontSize >= 1 && fontSize <= 1000) else { return "The font size is 1 to 1,000 points." }
        // sizes first: negative ones are clamped to 0 in `cell`
        let c = cell(0).photo
        guard c.width >= Self.smallest, c.height >= Self.smallest else {
            return "There's no room for the photos: use fewer columns or rows, less spacing\(caption ? ", a smaller caption" : "") or a larger page."
        }
        return nil
    }

    // MARK: Source images

    /// The photos and documents in `urls`, folders opened up (a RAW + JPEG pair is one photo), each
    /// folder's in name order, its subfolders' after it.
    public static func sources(_ urls: [URL], subfolders: Bool = false) -> [URL] {
        func byName(_ a: URL, _ b: URL) -> Bool { a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending }
        func open(_ folder: URL) -> [URL] {
            let inside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            var out = ((try? PhotoScanner.scan(folder)) ?? []).map(\.master) + inside.filter(DocumentPackage.isDocument)
            out.sort(by: byName)
            guard subfolders else { return out }
            let folders = inside.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.pathExtension.lowercased() != DocumentPackage.pathExtension }
            return out + folders.sorted(by: byName).flatMap(open)
        }
        return urls.flatMap { u -> [URL] in
            var dir: ObjCBool = false
            // (a virtual copy's id is not a file)
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { return VirtualCopy.parse(u) == nil ? [] : [u] }
            if DocumentPackage.isDocument(u) { return [u] }
            return dir.boolValue ? open(u) : DocumentFactory.isPhoto(u) ? [u] : []
        }
    }

    // MARK: Making the pages

    public struct Page: Sendable {
        public var document: PhotonDocument
        public var package: DocumentPackage
        /// The photos on it, in order.
        public var photos: [URL]
    }
    /// What goes on the sheet: a photo or document file, or a document that is open in the app, as
    /// it is there now.
    public struct Source: Sendable {
        public var url: URL
        /// The caption.
        public var name: String
        var open: (document: PhotonDocument, package: DocumentPackage)?
        public init(_ url: URL) { self.url = url; name = VirtualCopy.master(of: url).lastPathComponent }
        public init(_ document: PhotonDocument, in package: DocumentPackage, name: String) {
            url = package.directory; self.name = name; open = (document, package)
        }
    }
    public struct Failed: Sendable {
        public var photo: URL
        public var why: String
    }

    public static func pageName(_ n: Int) -> String { String(format: "ContactSheet-%03d", n) }

    /// Makes the pages. `package` gives each page's package (1, 2…) when its first photo is ready.
    /// A photo that can't be read is left out, and the next takes its place. `progress` says how
    /// many photos are done and returns false to stop, which throws `CancellationError`.
    public func make(_ photos: [URL], package: (Int) throws -> DocumentPackage,
                     progress: (Int) -> Bool = { _ in true }) throws -> (pages: [Page], failed: [Failed]) {
        try make(photos.map { Source($0) }, package: package, progress: progress)
    }

    public func make(_ photos: [Source], package: (Int) throws -> DocumentPackage,
                     progress: (Int) -> Bool = { _ in true }) throws -> (pages: [Page], failed: [Failed]) {
        if let problem { throw DocExporter.Failure(problem) }
        var pages: [Page] = [], failed: [Failed] = []
        func finish() throws {
            guard flatten, var p = pages.last else { return }
            let renderer = DocumentRenderer(package: p.package)
            try DocumentLayerOps.flatten(in: &p.document, renderer: renderer)
            p.package.collectGarbage(keeping: p.document)
            pages[pages.count - 1] = p
        }
        for (n, source) in photos.enumerated() {
            guard progress(n) else { throw CancellationError() }
            try autoreleasepool {
                let full = pages.last.map { $0.photos.count >= perPage } ?? true
                let at = full ? 0 : pages[pages.count - 1].photos.count
                let place = cell(at)
                let image: CGImage
                do { image = try thumbnail(source, in: place.photo.size) } catch {
                    failed.append(Failed(photo: source.url, why: error.localizedDescription))
                    return
                }
                if full {
                    try finish()
                    let doc = DocumentFactory.blank(width: width, height: height, ppi: ppi, colorSpace: colorSpace, bitDepth: bitDepth)
                    pages.append(Page(document: doc, package: try package(pages.count + 1), photos: []))
                }
                let i = pages.count - 1
                var layer = try DocumentFactory.imageLayer(for: image, name: (source.name as NSString).deletingPathExtension, canvas: pages[i].document.canvas,
                                                           into: pages[i].package, center: CGPoint(x: place.photo.midX, y: place.photo.midY))
                let k = Self.fit(CGSize(width: image.width, height: image.height), place.photo.size)
                layer.content.transform?.scaleX = k; layer.content.transform?.scaleY = k
                pages[i].document.layers.append(layer)
                if caption { pages[i].document.layers.append(captionLayer(source.name, in: place.caption)) }
                pages[i].photos.append(source.url)
            }
        }
        guard progress(photos.count) else { throw CancellationError() }
        try finish()
        return (pages, failed)
    }

    static func fit(_ s: CGSize, _ box: CGSize) -> Double { min(box.width / max(s.width, 1), box.height / max(s.height, 1)) }

    /// The photo with its edits (or the document), no larger than it is printed.
    func thumbnail(_ source: Source, in box: CGSize) throws -> CGImage {
        let url = source.url
        let format = DocPixelFormat(space: colorSpace, bits: bitDepth)
        func turned(_ s: CGSize) -> Bool { rotate && Self.fit(CGSize(width: s.height, height: s.width), box) > Self.fit(s, box) * 1.0001 }
        func scale(_ s: CGSize) -> Double { min(1, Self.fit(turned(s) ? CGSize(width: s.height, height: s.width) : s, box)) }
        var img: CIImage
        let turn: Bool
        if source.open != nil || DocumentPackage.isDocument(url) {
            let p = source.open?.package ?? DocumentPackage(directory: url)
            let doc = try source.open?.document ?? p.read()
            turn = turned(doc.size)
            img = DocumentRenderer(package: p).picture(doc, scale: scale(doc.size))
        } else {
            let src = try DocumentFactory.loadSource(VirtualCopy.master(of: url))
            let s = Upright.resolved(try Sidecar.loadOrXMP(for: url) ?? EditSettings(), src)
            let size = Pipeline.outputSize(src, s)
            turn = turned(size)
            let k = scale(size)
            img = Pipeline.render(src, s, maxDimension: k < 1 ? max(src.size.width, src.size.height) * k : nil)
        }
        if turn { img = Pipeline.turn(img, 1) }
        guard let cg = DocumentPixels.cgImage(img, format) else { throw DocExporter.Failure("It couldn't be rendered.") }
        return cg
    }

    /// The file's name, centred in the caption's place, its middle left out when it is too long.
    func captionLayer(_ name: String, in box: CGRect) -> DocLayer {
        func text(_ s: String) -> TextContent {
            var run = TextRun(s)
            run.font = font; run.size = fontSize
            var t = TextContent(runs: [run], transform: LayerTransform(x: box.midX, y: box.midY))
            t.paragraphs[0].alignment = .center
            return t
        }
        func fits(_ s: String) -> Bool { TypeLayout.cached(text(s), ppi: ppi).size.width <= box.width }
        var shown = name
        if !fits(name) {
            let c = Array(name)
            var lo = 0, hi = max(0, c.count - 1)        // the most characters kept that fit
            func short(_ n: Int) -> String { String(c.prefix((n + 1) / 2)) + "…" + String(c.suffix(n / 2)) }
            while lo < hi { let m = (lo + hi + 1) / 2; if fits(short(m)) { lo = m } else { hi = m - 1 } }
            shown = short(lo)
        }
        return DocLayer(.text(text(shown)), name: name)
    }
}
