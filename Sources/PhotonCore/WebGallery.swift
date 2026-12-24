import CoreGraphics
import CoreImage
import Foundation

// Lightroom Classic's Web module: photos as a gallery to put on a website or send in a folder. One
// page of HTML with its style and script inside it, and two JPEGs a photo; nothing in it is fetched
// from anywhere else, and where a photo was taken is never written.

public struct WebGallery: ModuleSettings {
    public typealias RGB = Slideshow.RGB

    /// Lightroom's four layouts.
    public enum Style: String, Codable, CaseIterable, Sendable {
        case classic, grid, square, track
        public var label: String {
            switch self {
            case .classic: "Classic Gallery"; case .grid: "Grid Gallery"; case .square: "Square Gallery"; case .track: "Track Gallery"
            }
        }
    }
    public enum Sharpening: String, Codable, CaseIterable, Sendable {
        case off, low, standard, high
        public var label: String { rawValue.capitalized }
    }

    // Layout Style
    public var style = Style.grid
    // Site Info
    public var siteTitle = ""
    public var collectionTitle = ""
    public var collectionDescription = ""
    public var contactInfo = ""
    /// A web or mail address, behind the contact info.
    public var link = ""
    // Color Palette
    public var text = RGB(0.15, 0.15, 0.15)
    public var background = RGB.white
    public var cell = RGB(0.94, 0.94, 0.94)
    public var line = RGB(0.82, 0.82, 0.82)
    // Appearance
    /// px on the page: a cell's side, a row's height in Track.
    public var thumbnailSize = 240.0
    public var gap = 14.0
    public var cellNumbers = false
    // Image Info
    public var title = Slideshow.Caption.none
    public var customTitle = ""
    public var caption = Slideshow.Caption.none
    public var customCaption = ""
    // Output Settings
    /// The long side of the big pictures, px.
    public var largeSize = 2048.0
    public var quality = 85.0
    public var metadata = ExportMetadata.copyrightOnly
    public var sharpening = Sharpening.standard
    public var watermark: WatermarkStyle?

    public init() {}

    public static let what = "web gallery", optionals: Set<String> = ["watermark"], templateFolder = "Web Templates"
    public static let largeSizes = 400.0...8192.0, thumbnailSizes = 80.0...600.0

    public var problem: String? {
        if let p = Self.outside([("thumbnailSize", thumbnailSize, Self.thumbnailSizes), ("gap", gap, 0...100), ("largeSize", largeSize, Self.largeSizes), ("quality", quality, 1...100)]) { return p }
        return link.isEmpty || address != nil ? nil : "“\(link)” isn't a web or mail address."
    }

    /// `link` as an address to go to: “studio.com” and “me@studio.com” do too. nil: it isn't one.
    var address: String? {
        let s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: { $0.isWhitespace || "\"<>".contains($0) }) else { return nil }
        let low = s.lowercased()
        if ["http://", "https://", "mailto:"].contains(where: { low.hasPrefix($0) && s.count > $0.count }) { return s }
        guard !s.contains(":"), !s.hasPrefix("/"), s.contains(".") else { return nil }
        return (s.contains("@") ? "mailto:" : "https://") + s
    }

    public static let builtIns: [ModuleTemplate<WebGallery>] = {
        func t(_ s: Style, _ f: (inout WebGallery) -> Void) -> ModuleTemplate<WebGallery> { var g = WebGallery(); g.style = s; f(&g); return .init(name: s.label, settings: g, isBuiltIn: true) }
        return [
            t(.classic) { $0.cellNumbers = true; $0.thumbnailSize = 200; $0.gap = 0 },
            t(.grid) { _ in },
            t(.square) { $0.gap = 6 },
            t(.track) { $0.gap = 6; $0.background = .init(0.1, 0.1, 0.1); $0.cell = .init(0.1, 0.1, 0.1); $0.line = .init(0.3, 0.3, 0.3); $0.text = .init(0.9, 0.9, 0.9) },
        ]
    }()
}

public typealias WebTemplateStore = ModuleTemplateStore<WebGallery>

/// A photo as the page has it.
public struct WebPhoto: Equatable, Sendable {
    /// The JPEGs' name, “IMG_1.jpg”, in `images/large` and `images/thumbs`.
    public var file: String
    /// The big picture, px.
    public var width: Int, height: Int
    public var title: String, caption: String
}

public enum WebGalleryPage {
    public static let large = "images/large/", thumbs = "images/thumbs/"

    static func escape(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"; case "<": out += "&lt;"; case ">": out += "&gt;"; case "\"": out += "&quot;"; case "'": out += "&#39;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }
    private static func css(_ c: WebGallery.RGB) -> String {
        "#" + [c.r, c.g, c.b].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }
    private static func path(_ folder: String, _ file: String) -> String {
        escape(folder + (file.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.~"))) ?? file))
    }

    /// The whole of index.html.
    public static func html(_ g: WebGallery, _ photos: [WebPhoto]) -> String {
        let name = [g.collectionTitle, g.siteTitle].first { !$0.isEmpty } ?? "Photos"
        var head = ""
        if !g.siteTitle.isEmpty { head += "<h1>\(escape(g.siteTitle))</h1>\n" }
        if !g.collectionTitle.isEmpty { head += "<h2>\(escape(g.collectionTitle))</h2>\n" }
        if !g.collectionDescription.isEmpty { head += "<p>\(escape(g.collectionDescription).replacingOccurrences(of: "\n", with: "<br>"))</p>\n" }
        let cells = photos.enumerated().map { i, p in
            let a = Double(p.width) / Double(max(p.height, 1)), alt = escape(p.title.isEmpty ? "Photo \(i + 1)" : p.title)
            let words = [p.title.isEmpty ? "" : "<b>\(escape(p.title))</b>", p.caption.isEmpty ? "" : "<span>\(escape(p.caption))</span>"].joined()
            let number = g.cellNumbers ? "<i>\(i + 1)</i>" : ""
            return "<figure style=\"--a:\(String(format: "%.4f", a))\"><a href=\"\(path(large, p.file))\" data-t=\"\(escape(p.title))\" data-c=\"\(escape(p.caption))\">"
                + "\(number)<img src=\"\(path(thumbs, p.file))\" alt=\"\(alt)\" width=\"\(p.width)\" height=\"\(p.height)\" loading=\"lazy\"></a>"
                + (words.isEmpty ? "" : "<figcaption>\(words)</figcaption>") + "</figure>"
        }.joined(separator: "\n")
        var foot = ""
        let who = g.contactInfo.isEmpty ? g.link : g.contactInfo
        if !who.isEmpty { foot = g.address.map { "<footer><a href=\"\(escape($0))\">\(escape(who))</a></footer>\n" } ?? "<footer>\(escape(who))</footer>\n" }
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(name))</title>
        <style>
        :root { --text: \(css(g.text)); --back: \(css(g.background)); --cell: \(css(g.cell)); --line: \(css(g.line)); --size: \(Int(g.thumbnailSize))px; --gap: \(Int(g.gap))px; }
        \(style)
        </style>
        </head>
        <body class="\(g.style.rawValue)">
        \(head.isEmpty ? "" : "<header>\n\(head)</header>\n")<main>
        \(cells)
        </main>
        \(foot)<div id="view" role="dialog" aria-modal="true" aria-label="Photo" hidden>
        <img alt=""><p></p>
        <button id="prev" aria-label="Previous photo">&#8249;</button><button id="next" aria-label="Next photo">&#8250;</button><button id="close" aria-label="Close">&#215;</button>
        </div>
        <script>
        \(script)
        </script>
        </body>
        </html>

        """
    }

    private static let style = """
    * { box-sizing: border-box; }
    body { margin: 0; color: var(--text); background: var(--back); font: 15px/1.5 -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; }
    header, footer { max-width: 1600px; margin: 0 auto; padding: 32px 24px 12px; }
    footer { padding: 12px 24px 40px; }
    h1 { margin: 0; font-size: 28px; font-weight: 600; line-height: 1.2; }
    h2 { margin: 6px 0 0; font-size: 18px; font-weight: 400; }
    header p { margin: 12px 0 0; max-width: 70ch; }
    a { color: inherit; }
    main { max-width: 1600px; margin: 0 auto; padding: 12px 24px 24px; display: grid; gap: var(--gap); grid-template-columns: repeat(auto-fill, minmax(min(var(--size), calc((100% - var(--gap)) / 2)), 1fr)); }
    figure { margin: 0; min-width: 0; }
    figure a { position: relative; display: block; aspect-ratio: 1; background: var(--cell); }
    figure a:focus-visible { outline: 3px solid var(--text); outline-offset: 2px; }
    figure img { display: block; width: 100%; height: 100%; object-fit: contain; }
    figcaption { padding: 6px 2px 8px; font-size: 13px; overflow-wrap: anywhere; }
    figcaption b { display: block; font-weight: 600; }
    figcaption span { display: block; opacity: .75; }
    .grid figure img { padding: 6%; }
    .square figure img { object-fit: cover; }
    .classic main { gap: 0; border-top: 1px solid var(--line); border-left: 1px solid var(--line); margin: 12px auto; padding: 0; width: calc(100% - 48px); }
    .classic figure { border-right: 1px solid var(--line); border-bottom: 1px solid var(--line); background: var(--cell); }
    .classic figure img { padding: 14%; }
    .classic figcaption { padding: 0 10px 10px; text-align: center; }
    @media (max-width: 600px) { header, main, footer { padding-left: 14px; padding-right: 14px; } .classic main { padding: 0; width: calc(100% - 28px); } }
    figure i { position: absolute; left: 8px; top: 2px; font-style: normal; font-size: 24px; opacity: .3; }
    .track main { display: flex; flex-wrap: wrap; }
    .track main::after { content: ""; flex: 1000 1 0; }
    .track figure { flex: var(--a) 1 calc(var(--a) * min(var(--size), 40vw)); max-width: calc(var(--a) * var(--size) * 1.6); }
    .track figure a { aspect-ratio: var(--a); }
    .track figure img { object-fit: cover; }
    #view { position: fixed; inset: 0; z-index: 9; background: rgba(0, 0, 0, .94); color: #eee; display: flex; flex-direction: column; align-items: center; justify-content: center; padding: 16px; }
    #view[hidden] { display: none; }
    #view img { max-width: 100%; min-height: 0; flex: 0 1 auto; object-fit: contain; }
    #view p { margin: 10px 60px 0; font-size: 14px; text-align: center; }
    #view p:empty { display: none; }
    #view button { position: absolute; border: 0; background: rgba(0, 0, 0, .35); color: #fff; font-size: 40px; line-height: 1; width: 56px; height: 72px; cursor: pointer; }
    #prev { left: 0; top: calc(50% - 36px); } #next { right: 0; top: calc(50% - 36px); }
    #view #close { right: 0; top: 0; height: 56px; font-size: 32px; }
    """

    private static let script = """
    (function () {
      var links = [].slice.call(document.querySelectorAll('figure a')), view = document.getElementById('view');
      var img = view.querySelector('img'), words = view.querySelector('p'), at = 0, from = null;
      function show(i) {
        at = (i + links.length) % links.length;
        var a = links[at];
        img.src = a.href; img.alt = a.querySelector('img').alt;
        words.textContent = [a.dataset.t, a.dataset.c].filter(Boolean).join('  \\u00b7  ');
        if (view.hidden) { view.hidden = false; document.body.style.overflow = 'hidden'; document.getElementById('close').focus(); }
        new Image().src = links[(at + 1) % links.length].href;
      }
      function close() { view.hidden = true; img.removeAttribute('src'); document.body.style.overflow = ''; links[at].focus(); }
      links.forEach(function (a, i) {
        a.addEventListener('click', function (e) { if (e.metaKey || e.ctrlKey || e.shiftKey) return; e.preventDefault(); show(i); });
      });
      document.getElementById('prev').onclick = function () { show(at - 1); };
      document.getElementById('next').onclick = function () { show(at + 1); };
      document.getElementById('close').onclick = close;
      view.addEventListener('click', function (e) { if (e.target === view) close(); });
      document.addEventListener('keydown', function (e) {
        if (view.hidden) return;
        if (e.key === 'Escape') close(); else if (e.key === 'ArrowLeft') show(at - 1); else if (e.key === 'ArrowRight') show(at + 1);
      });
      view.addEventListener('touchstart', function (e) { from = e.touches.length === 1 ? e.touches[0].clientX : null; }, { passive: true });
      view.addEventListener('touchend', function (e) {
        if (from === null) return;
        var d = e.changedTouches[0].clientX - from; from = null;
        if (Math.abs(d) > 50) show(at + (d < 0 ? 1 : -1));
      });
    })();
    """
}

/// Makes the pictures and the folder.
public final class WebGalleryMaker: @unchecked Sendable {
    public struct Made: Sendable {
        /// The folder; `index.html` is in it.
        public var url: URL
        public var photos: Int
        public var failed: [SlideshowExport.Failed]
    }

    public let gallery: WebGallery
    private let watermark: Watermark?, keywords: KeywordList
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(_ g: WebGallery, keywords: KeywordList = KeywordStore().load()) throws {
        if let p = g.problem { throw ModuleProblem(p) }
        gallery = g
        self.keywords = keywords
        watermark = try g.watermark.map(Watermark.init)
    }

    /// The photos' names on the page: their own, each once, whatever a web server makes of capitals.
    public static func names(_ photos: [SlidePhoto]) -> [String] {
        var used = Set<String>()
        return photos.map { p in
            let own = (p.item.master.deletingPathExtension().lastPathComponent + (p.item.copyLabel.map { " " + $0 } ?? ""))
                .map { $0.isLetter || $0.isNumber || "-_".contains($0) ? String($0) : "-" }.joined()
            let stem = own.isEmpty ? "photo" : own
            var n = stem, k = 2
            while !used.insert(n.lowercased()).inserted { n = "\(stem)-\(k)"; k += 1 }
            return n + ".jpg"
        }
    }

    /// The photo as the page has it, from its finished size.
    public func entry(_ p: SlidePhoto, size: CGSize, file: String, number: Int, of total: Int) -> WebPhoto {
        let z = Self.fitted(size, gallery.largeSize)
        return WebPhoto(file: file, width: Int(z.width), height: Int(z.height),
                        title: gallery.title.text(p.item, number: number, of: total, custom: gallery.customTitle),
                        caption: gallery.caption.text(p.item, number: number, of: total, custom: gallery.customCaption))
    }

    static func fitted(_ s: CGSize, _ long: Double) -> CGSize {
        let k = min(1, long / max(s.width, s.height))
        return CGSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
    }

    /// The thumbnail is sharp on a Retina screen: its short side is twice the cell's.
    private func thumbnailSize(_ big: CGSize) -> CGSize {
        let k = min(1, gallery.thumbnailSize * 2 / min(big.width, big.height))
        return CGSize(width: max(1, (big.width * k).rounded()), height: max(1, (big.height * k).rounded()))
    }

    private func jpeg(_ img: CIImage, _ size: CGSize, thumbnail: Bool, _ p: SlidePhoto, _ src: SourceImage) throws -> Data {
        var img = img
        if let a = OutputSharpening.Amount(rawValue: gallery.sharpening.rawValue) { img = OutputSharpening(.screen, a).apply(img, resolution: 72) }
        if !thumbnail, let watermark { img = watermark.place(on: img) }
        guard let cg = Exporter.context.createCGImage(img, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: Self.space) else { throw SourceError.unreadable(p.item.master) }
        var props: [CFString: Any] = [:]
        if !thumbnail {
            props = ImageWriter.exportMetadata(from: src.properties, size: size, stripLocation: true, resolution: 72)
            // the stars, label and keywords the library shows, as an export has them
            let marks = Sidecar.metadata(for: p.item.id) ?? (p.item.isVirtualCopy ? nil : LibraryMetadataXMP.read(p.item.master, companion: p.item.companion))
            if let marks { props = ImageWriter.mark(props, marks, keywords: keywords, keepsKeywords: p.item.isVirtualCopy) }
            props = gallery.metadata.filtered(props, removePeople: false, removeLocation: true)
        }
        return ImageWriter.encode(cg, format: .jpeg, quality: Int(gallery.quality), metadata: props)
    }

    /// One of a photo's JPEGs, for the preview.
    public func picture(_ p: SlidePhoto, thumbnail: Bool) throws -> Data {
        let ready = try p.opened(), big = Self.fitted(ready.whole, gallery.largeSize), size = thumbnail ? thumbnailSize(big) : big
        return try jpeg(ready.image(covering: size), size, thumbnail: thumbnail, p, ready.src)
    }

    /// Both, developed once.
    private func pictures(_ p: SlidePhoto) throws -> (whole: CGSize, large: Data, thumb: Data) {
        let ready = try p.opened(), big = Self.fitted(ready.whole, gallery.largeSize), small = thumbnailSize(big), box = CGRect(origin: .zero, size: big)
        guard let cg = Exporter.context.createCGImage(ready.image(covering: big), from: box, format: .RGBA16, colorSpace: Self.space) else { throw SourceError.unreadable(p.item.master) }
        let img = CIImage(cgImage: cg), f = CIFilter(name: "CILanczosScaleTransform")!, k = small.height / big.height
        f.setValue(img.clampedToExtent(), forKey: kCIInputImageKey)
        f.setValue(k, forKey: kCIInputScaleKey)
        f.setValue(small.width / big.width / k, forKey: kCIInputAspectRatioKey)
        return (ready.whole, try jpeg(img, big, thumbnail: false, p, ready.src),
                try jpeg(f.outputImage!.cropped(to: CGRect(origin: .zero, size: small)), small, thumbnail: true, p, ready.src))
    }

    /// Web ▸ Export…: `folder` with index.html and the pictures (`folder 2` when it's there already).
    public func export(_ photos: [SlidePhoto], to folder: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) throws -> Made {
        guard !photos.isEmpty else { throw ModuleProblem("There are no photos to show.") }
        let names = Self.names(photos)
        var done: [WebPhoto] = [], failed: [SlideshowExport.Failed] = []
        let out = try ModuleFiles.folder(folder) { work in
            let big = work.appendingPathComponent(WebGalleryPage.large, isDirectory: true), small = work.appendingPathComponent(WebGalleryPage.thumbs, isDirectory: true)
            for f in [big, small] { try FileHygiene.makeDirectory(f) }
            for (i, p) in photos.enumerated() {
                if cancelled() { throw CancellationError() }
                try autoreleasepool {
                    let made: (whole: CGSize, large: Data, thumb: Data)
                    do { made = try pictures(p) } catch {
                        failed.append(.init(photo: p.item.id, why: error.localizedDescription)); return
                    }
                    try FileHygiene.write(made.large, to: big.appendingPathComponent(names[i]))
                    try FileHygiene.write(made.thumb, to: small.appendingPathComponent(names[i]))
                    done.append(entry(p, size: made.whole, file: names[i], number: i + 1, of: photos.count))
                }
                progress(i + 1, photos.count)
            }
            guard !done.isEmpty else { throw ModuleProblem("None of the photos could be read. \(failed[0].photo.lastPathComponent): \(failed[0].why)") }
            try FileHygiene.write(Data(WebGalleryPage.html(gallery, done).utf8), to: work.appendingPathComponent("index.html"))
        }
        return Made(url: out, photos: done.count, failed: failed)
    }
}
