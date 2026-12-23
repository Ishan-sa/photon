import CoreGraphics
import CoreImage
import Foundation

/// Draws a print layout's pages: into the screen's preview, a JPEG or a PDF (which is also what goes
/// to the printer), all through `draw`.
public final class PrintRenderer: @unchecked Sendable {
    public let layout: PrintLayout
    public let photos: [SlidePhoto]
    /// Photos that couldn't be read: their cells stay empty.
    public private(set) var failed: [SlideshowExport.Failed] = []
    /// The photos' colours.
    public let space: CGColorSpace
    /// Photos drawn into a PDF are JPEGs of this quality, so that it can be sent; nil leaves them as they are, for a printer.
    public var jpegQuality: Int?
    private let pinned: (String) -> SlidePhoto?
    private let watermark: Watermark?
    private let proof: SoftProofSettings?
    /// The screen's pixels per inch, for a preview: quicker and not sharpened.
    private let preview: Double?
    private struct Key: Hashable { var photo: URL; var w: Int, h: Int; var turned: Bool }
    /// This page's and the last one's photos: packages use one photo many times.
    private var made: [Key: CGImage] = [:]
    private var facts: [URL: CGSize] = [:]
    var intoPDF = false

    public init(_ layout: PrintLayout, _ photos: [SlidePhoto], preview: Double? = nil, pinned: @escaping (String) -> SlidePhoto? = { _ in nil }) throws {
        if let p = layout.problem { throw ModuleProblem(p) }
        self.layout = layout; self.photos = photos; self.preview = preview; self.pinned = pinned
        watermark = try layout.watermark.map(Watermark.init)
        let p = try Self.profile(layout.profile)
        if layout.draft || p == nil { proof = nil; space = CGColorSpace(name: CGColorSpace.sRGB)! } else {
            var s = SoftProofSettings()
            s.profile = p!.proof; s.intent = layout.intent
            proof = s; space = p!.space
        }
    }

    /// A Print Job profile by its setting; nil: Managed by Printer.
    static func profile(_ name: String) throws -> (proof: ProofProfile, space: CGColorSpace)? {
        switch name {
        case "printer": return nil
        case "sRGB": return (.sRGB, CGColorSpace(name: CGColorSpace.sRGB)!)
        case "displayP3": return (.displayP3, CGColorSpace(name: CGColorSpace.displayP3)!)
        case "adobeRGB": return (.adobeRGB, CGColorSpace(name: CGColorSpace.adobeRGB1998)!)
        default:
            guard SoftProof.canLoad(name), let d = try? Data(contentsOf: URL(fileURLWithPath: name)), let s = CGColorSpace(iccData: d as CFData) else {
                throw ModuleProblem("“\(name)” isn't a colour profile. Use printer, sRGB, displayP3, adobeRGB, or the path of an ICC file.")
            }
            guard s.model == .rgb, s.supportsOutput else { throw ModuleProblem("“\((name as NSString).lastPathComponent)” isn't an RGB printer profile. Like Lightroom, Print uses RGB profiles only.") }
            return (.icc(path: name), s)
        }
    }

    public var pages: Int { layout.pages(for: photos.count) }
    /// Points.
    public var pageSize: CGSize { CGSize(width: layout.paperWidth * 72, height: layout.paperHeight * 72) }
    /// Pixels per inch for a page drawn as one picture.
    public var pageResolution: Double { preview ?? (layout.draft ? Self.draftResolution : layout.resolutionOn ? layout.resolution : 300) }
    static let draftResolution = 100.0, nativeResolutions = 72.0...720.0

    /// Draws page `page` (from 0). `c` counts in points from the page's bottom left.
    public func draw(page: Int, in c: CGContext, cancelled: () -> Bool = { false }) throws {
        let places = layout.places(page: page, count: photos.count), H = pageSize.height
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        if layout.pageColor { c.setFillColor(layout.background.cg()); c.fill(CGRect(origin: .zero, size: pageSize)) }
        let plate = layout.identityPlate, hasPlate = plate.on && !plate.text.isEmpty && plate.opacity > 0
        if hasPlate, !plate.everyImage, plate.behind { self.plate(in: CGRect(origin: .zero, size: pageSize).insetBy(dx: 18, dy: 18), plate.anchor, c) }

        var used: Set<Key> = []
        for p in places {
            if cancelled() { throw CancellationError() }
            guard let s = p.source, let (photo, number) = photo(s) else { continue }
            let words = layout.caption.text(photo.item, number: number, of: photos.count, custom: layout.customText)
            let line = words.isEmpty ? 0 : layout.captionSize * 1.45
            var cell = p.rect
            cell.size.height = max(1, cell.height - line)
            if layout.style != .grid, layout.photoBorder > 0 {
                // the border is paper, so it covers the photo under an overlapping one
                c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(up(cell))
                cell = cell.insetBy(dx: min(layout.photoBorder, cell.width / 2 - 1), dy: min(layout.photoBorder, cell.height / 2 - 1))
            }
            var shown = cell
            do {
                let size = try self.size(photo), turn = layout.rotateToFit && size.width != size.height && cell.width != cell.height && (size.width > size.height) != (cell.width > cell.height)
                let across = turn ? CGSize(width: size.height, height: size.width) : size
                if !layout.zoomToFill {
                    let k = min(cell.width / across.width, cell.height / across.height)
                    shown = CGRect(x: cell.midX - across.width * k / 2, y: cell.midY - across.height * k / 2, width: across.width * k, height: across.height * k)
                }
                let own = max(across.width / shown.width, across.height / shown.height) * 72
                let ppi = preview ?? (layout.draft ? Self.draftResolution : layout.resolutionOn ? layout.resolution : min(max(own, Self.nativeResolutions.lowerBound), Self.nativeResolutions.upperBound))
                let key = Key(photo: photo.item.id, w: max(1, Int((shown.width * ppi / 72).rounded())), h: max(1, Int((shown.height * ppi / 72).rounded())), turned: turn)
                used.insert(key)
                let cg: CGImage
                if let have = made[key] { cg = have } else { cg = try autoreleasepool { try picture(photo, key, ppi) }; made[key] = cg }
                c.saveGState()
                c.interpolationQuality = .high
                c.draw(cg, in: up(shown))
                c.restoreGState()
            } catch {
                if !failed.contains(where: { $0.photo == photo.item.id }) { failed.append(.init(photo: photo.item.id, why: error.localizedDescription)) }
                continue
            }
            if layout.stroke, layout.strokeWidth > 0 {
                let w = min(layout.strokeWidth, shown.width / 2, shown.height / 2)
                c.setStrokeColor(layout.strokeColor.cg()); c.setLineWidth(w)
                c.stroke(up(shown.insetBy(dx: w / 2, dy: w / 2)))
            }
            if hasPlate, plate.everyImage { self.plate(in: shown, .center, c) }
            if !words.isEmpty {
                PageText.draw(words, size: layout.captionSize, color: ink, in: CGRect(x: p.rect.minX, y: shown.maxY + layout.captionSize * 0.2, width: p.rect.width, height: line), .top, c, height: H, shadow: false)
            }
            if layout.style == .grid ? layout.cropMarks : layout.cutGuides == .crops { marks(up(layout.style == .grid ? shown : p.rect), c) }
        }
        made = made.filter { used.contains($0.key) }

        if layout.style != .grid, layout.cutGuides == .lines {
            c.setStrokeColor(CGColor(gray: 0.6, alpha: 1)); c.setLineWidth(0.25)
            // through the page along every cell's sides, for a paper cutter
            for x in Set(places.flatMap { [$0.rect.minX, $0.rect.maxX] }) { c.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: H)]) }
            for y in Set(places.flatMap { [$0.rect.minY, $0.rect.maxY] }) { c.strokeLineSegments(between: [CGPoint(x: 0, y: H - y), CGPoint(x: pageSize.width, y: H - y)]) }
        }
        if hasPlate, !plate.everyImage, !plate.behind { self.plate(in: CGRect(origin: .zero, size: pageSize).insetBy(dx: 18, dy: 18), plate.anchor, c) }
        let foot = CGRect(x: 18, y: H - 18 - 11, width: pageSize.width - 36, height: 11)
        if layout.pageNumbers { PageText.draw("Page \(page + 1)", size: 8, color: ink, in: foot, .right, c, height: H, shadow: false) }
        if layout.pageInfo { PageText.draw(info, size: 8, color: ink, in: foot, .left, c, height: H, shadow: false) }
    }

    /// Page `page` as a picture, `pageResolution` px an inch.
    public func image(page: Int, cancelled: () -> Bool = { false }) throws -> CGImage {
        let k = pageResolution / 72, w = Int((pageSize.width * k).rounded()), h = Int((pageSize.height * k).rounded())
        guard w <= Self.sideMost, h <= Self.sideMost else { throw ModuleProblem("The page would be \(w) × \(h) px. Each side is \(Self.sideMost.formatted()) at most: use a lower resolution.") }
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ModuleProblem("There isn't enough memory to draw the page.")
        }
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.scaleBy(x: CGFloat(w) / pageSize.width, y: CGFloat(h) / pageSize.height)
        try draw(page: page, in: c, cancelled: cancelled)
        guard let cg = c.makeImage() else { throw ModuleProblem("There isn't enough memory to draw the page.") }
        return cg
    }
    public static let sideMost = 30_000

    // MARK: Pieces

    private func photo(_ s: PrintLayout.Source) -> (SlidePhoto, Int)? {
        switch s {
        case .photo(let i): return photos.indices.contains(i) ? (photos[i], i + 1) : nil
        case .pinned(let path):
            if let i = photos.firstIndex(where: { $0.item.id.path == path }) { return (photos[i], i + 1) }
            if let p = pinned(path) { return (p, 1) }
            let u = URL(fileURLWithPath: path)
            if !failed.contains(where: { $0.photo == u }) { failed.append(.init(photo: u, why: "The photo isn't there.")) }
            return nil
        }
    }

    /// A finished photo's size, px.
    private func size(_ p: SlidePhoto) throws -> CGSize {
        if let s = facts[p.item.id] { return s }
        let s = try p.opened().whole
        facts[p.item.id] = s
        return s
    }

    private func picture(_ p: SlidePhoto, _ k: Key, _ ppi: Double) throws -> CGImage {
        let target = CGSize(width: k.w, height: k.h)
        var img = try p.opened().image(covering: k.turned ? CGSize(width: k.h, height: k.w) : target)
        if let watermark { img = watermark.place(on: img) }
        if k.turned {
            img = img.oriented(.left)
            img = img.transformed(by: .init(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        if !layout.draft {
            if layout.brightness != 0 || layout.contrast != 0 {
                img = img.applyingFilter("CILinearToSRGBToneCurve")
                    .applyingFilter("CIGammaAdjust", parameters: ["inputPower": pow(2, -layout.brightness / 100)])
                    .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + layout.contrast / 200])
                    .applyingFilter("CISRGBToneCurveToLinear")
            }
            if preview == nil, let a = OutputSharpening.Amount(rawValue: layout.sharpening.rawValue) {
                img = OutputSharpening(layout.media == .glossy ? .glossy : .matte, a).apply(img, resolution: ppi)
            }
            // the profile's own tables decide what happens to colours the paper can't show
            if let proof { img = SoftProof.apply(img, proof) }
        }
        let deep = layout.sixteenBit && preview == nil && !layout.draft
        guard let cg = Exporter.context.createCGImage(img, from: CGRect(origin: .zero, size: target), format: deep ? .RGBA16 : .RGBA8, colorSpace: space) else { throw SourceError.unreadable(p.item.master) }
        guard let q = jpegQuality, intoPDF, !deep else { return cg }
        let jpeg = ImageWriter.encode(cg, format: .jpeg, quality: q, metadata: [:])
        return CGDataProvider(data: jpeg as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) } ?? cg
    }

    /// Black, or white on a dark page.
    private var ink: PrintLayout.RGB {
        let b = layout.background
        return layout.pageColor && b.r * 0.2126 + b.g * 0.7152 + b.b * 0.0722 < 0.4 ? .white : .black
    }

    private var info: String {
        var out: [String] = []
        if layout.draft { out.append("Draft Mode") } else {
            if layout.resolutionOn { out.append("\(Int(layout.resolution)) ppi") }
            out.append(layout.sharpening == .off ? "No sharpening" : "Sharpening: \(layout.sharpening.label), \(layout.media.label)")
            out.append(layout.profile == "printer" ? "Colour: managed by printer" : "Profile: \(((layout.profile as NSString).lastPathComponent as NSString).deletingPathExtension)")
        }
        return out.joined(separator: "  ·  ")
    }

    /// `box` from the page's top left.
    private func plate(in box: CGRect, _ a: Slideshow.Anchor, _ c: CGContext) {
        let p = layout.identityPlate, H = pageSize.height
        let angle = CGFloat(p.angle), side = p.angle % 180 != 0
        c.saveGState()
        c.setAlpha(p.opacity / 100)
        c.translateBy(x: box.midX, y: H - box.midY)
        c.rotate(by: -angle * .pi / 180)
        // the text's own box, and where the page's anchor is once it's turned
        let w = side ? box.height : box.width, h = side ? box.width : box.height
        var x = a.x, y = a.y
        for _ in 0..<(p.angle / 90) { (x, y) = (y, -x) }
        let anchor = Slideshow.Anchor.allCases.first { $0.x == x && $0.y == y }!
        PageText.draw(p.text, size: p.size, color: p.color, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), anchor, c, height: 0, shadow: false)
        c.restoreGState()
    }

    /// Corner marks outside `r` (counted from the bottom left).
    private func marks(_ r: CGRect, _ c: CGContext) {
        c.setStrokeColor(ink.cg()); c.setLineWidth(0.25)
        for x in [r.minX, r.maxX] {
            for y in [r.minY, r.maxY] {
                let dx: CGFloat = x == r.minX ? -1 : 1, dy: CGFloat = y == r.minY ? -1 : 1
                c.strokeLineSegments(between: [CGPoint(x: x + dx * 3, y: y), CGPoint(x: x + dx * 12, y: y), CGPoint(x: x, y: y + dy * 3), CGPoint(x: x, y: y + dy * 12)])
            }
        }
    }
}
