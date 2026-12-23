import CoreGraphics
import CoreImage
import CoreText
import Foundation

// Lightroom Classic's Slideshow module: what a slide looks like and how the show plays. The app's
// playback, its preview and the exports (SlideshowExport.swift) all draw slides here, so they match.

public struct Slideshow: ModuleSettings {
    /// An sRGB colour, 0…1.
    public struct RGB: Codable, Equatable, Hashable, Sendable {
        public var r: Double, g: Double, b: Double
        public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        public static let black = RGB(0, 0, 0), white = RGB(1, 1, 1)
        func cg(_ alpha: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
    }

    /// Where a line of text sits on the slide.
    public enum Anchor: String, Codable, CaseIterable, Sendable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        public var label: String {
            switch self {
            case .topLeft: "Top left"; case .top: "Top"; case .topRight: "Top right"
            case .left: "Left"; case .center: "Centre"; case .right: "Right"
            case .bottomLeft: "Bottom left"; case .bottom: "Bottom"; case .bottomRight: "Bottom right"
            }
        }
        /// −1 (left, top), 0, 1.
        var x: Int { [.topLeft, .left, .bottomLeft].contains(self) ? -1 : [.topRight, .right, .bottomRight].contains(self) ? 1 : 0 }
        var y: Int { [.topLeft, .top, .topRight].contains(self) ? -1 : [.bottomLeft, .bottom, .bottomRight].contains(self) ? 1 : 0 }
    }

    public enum Caption: String, Codable, CaseIterable, Sendable {
        case none, filename, date, exposure, equipment, sequence, custom
        public var label: String {
            switch self {
            case .none: "None"; case .filename: "Filename"; case .date: "Date"; case .exposure: "Exposure"
            case .equipment: "Equipment"; case .sequence: "Sequence"; case .custom: "Custom Text"
            }
        }
    }

    public struct TitleScreen: Codable, Equatable, Sendable {
        public var on = false
        public var text = ""
        public var color = RGB.black
        public var textColor = RGB.white
        /// Points on a slide 1080 high.
        public var size = 72.0
        public init() {}
    }

    // Options
    public var zoomToFill = false
    public var stroke = true
    public var strokeColor = RGB.white
    /// This and the margins, sizes and shadow below: px on a slide 1080 high; other sizes scale.
    public var strokeWidth = 1.0
    public var castShadow = true
    public var shadowOpacity = 60.0
    public var shadowOffset = 14.0
    public var shadowRadius = 24.0
    public var shadowAngle = -45.0
    // Layout
    public var marginLeft = 96.0, marginRight = 96.0, marginTop = 96.0, marginBottom = 96.0
    // Overlays
    public var ratingStars = false
    public var starColor = RGB.white
    public var caption = Caption.none
    public var customText = ""
    public var captionColor = RGB.white
    public var captionSize = 28.0
    public var captionAnchor = Anchor.bottom
    public var watermark: WatermarkStyle?
    // Backdrop
    public var background = RGB(0.16, 0.16, 0.16)
    public var wash = false
    public var washColor = RGB.black
    public var washAngle = 45.0
    public var washOpacity = 100.0
    public var backdropImage: String?
    public var backdropOpacity = 100.0
    // Titles
    public var intro = TitleScreen()
    public var ending = TitleScreen()
    // Music and playback
    public var music: String?
    public var slideLength = 4.0
    public var crossfade = 1.0
    /// 0 (still) … 100.
    public var panZoom = 0.0
    public var repeats = true
    public var random = false

    public init() {}

    public static let slideLengths = 0.5...60.0, crossfades = 0.0...20.0

    public static let what = "slideshow", optionals: Set<String> = ["watermark", "backdropImage", "music"]

    public var problem: String? {
        func out(_ n: String, _ v: Double, _ r: ClosedRange<Double>) -> String? { r.contains(v) ? nil : "\(n) is \(r.lowerBound.formatted())…\(r.upperBound.formatted())." }
        let all: [(String, Double, ClosedRange<Double>)] = [
            ("slideLength", slideLength, Self.slideLengths), ("crossfade", crossfade, Self.crossfades), ("panZoom", panZoom, 0...100),
            ("marginLeft", marginLeft, 0...480), ("marginRight", marginRight, 0...480), ("marginTop", marginTop, 0...480), ("marginBottom", marginBottom, 0...480),
            ("strokeWidth", strokeWidth, 0...100), ("shadowOpacity", shadowOpacity, 0...100), ("shadowOffset", shadowOffset, 0...200), ("shadowRadius", shadowRadius, 0...200),
            ("washOpacity", washOpacity, 0...100), ("backdropOpacity", backdropOpacity, 0...100), ("captionSize", captionSize, 6...300),
            ("intro.size", intro.size, 6...500), ("ending.size", ending.size, 6...500),
        ]
        return all.lazy.compactMap { out($0.0, $0.1, $0.2) }.first
    }

    /// The order `count` photos show in.
    public func order(_ count: Int, seed: UInt64 = .random(in: 1...(.max))) -> [Int] {
        guard random else { return Array(0..<count) }
        struct Mix: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) } }
        var g = Mix(s: seed)
        return Array(0..<count).shuffled(using: &g)
    }

    /// How long each slide shows so that they all take `seconds` (Fit to Music).
    public func fitted(to seconds: Double, slides: Int) -> Double {
        guard slides > 0 else { return slideLength }
        return min(max(seconds / Double(slides) - crossfade, Self.slideLengths.lowerBound), Self.slideLengths.upperBound)
    }
}

// MARK: - Templates

public typealias SlideshowTemplate = ModuleTemplate<Slideshow>

extension Slideshow {
    public static let templateFolder = "Slideshow Templates"
    /// Lightroom's five.
    public static let builtIns: [SlideshowTemplate] = {
        func t(_ n: String, _ f: (inout Slideshow) -> Void) -> SlideshowTemplate { var s = Slideshow(); f(&s); return .init(name: n, settings: s, isBuiltIn: true) }
        func margins(_ s: inout Slideshow, _ v: Double) { s.marginLeft = v; s.marginRight = v; s.marginTop = v; s.marginBottom = v }
        return [
            t("Caption and Rating") { $0.ratingStars = true; $0.caption = .filename; $0.background = .init(0.33, 0.33, 0.33); $0.wash = true },
            t("Crop To Fill") { margins(&$0, 0); $0.zoomToFill = true; $0.stroke = false; $0.castShadow = false; $0.background = .black },
            t("Default") { $0.wash = true; $0.background = .init(0.33, 0.33, 0.33) },
            t("Exif Metadata") { $0.caption = .exposure; $0.background = .black; $0.castShadow = false },
            t("Widescreen") { margins(&$0, 0); $0.stroke = false; $0.castShadow = false; $0.background = .black },
        ]
    }()
}

// MARK: - Drawing

/// A slide in its layers, so playback can move the photo in its frame.
public struct Slide: @unchecked Sendable {
    /// Backdrop and the photo's shadow, the whole slide.
    public let under: CGImage
    /// Drawn over `cell` and clipped to it (nil: a title screen).
    public let photo: CGImage?
    /// Slide px from the top left.
    public let cell: CGRect
    /// Border, stars and text, the whole slide.
    public let over: CGImage?
}

public final class SlideshowRenderer: @unchecked Sendable {
    public let show: Slideshow
    /// Slide px.
    public let size: CGSize
    private let space: CGColorSpace
    private let watermark: Watermark?
    private let backdrop: CGImage?
    private var k: CGFloat { size.height / 1080 }

    /// `space`: the pictures' colours (a P3 screen shows more than sRGB's).
    public init(_ show: Slideshow, size: CGSize, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) throws {
        self.show = show
        self.size = CGSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded()))
        self.space = space
        watermark = try show.watermark.map(Watermark.init)
        if let p = show.backdropImage {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height) * 1.5] as CFDictionary)
            else { throw ModuleProblem("Can't read the background image at \(p).") }
            backdrop = cg
        } else { backdrop = nil }
    }

    /// Where photos go: the slide without its margins.
    public var area: CGRect {
        let r = CGRect(x: show.marginLeft * k, y: show.marginTop * k, width: size.width - (show.marginLeft + show.marginRight) * k,
                       height: size.height - (show.marginTop + show.marginBottom) * k)
        // a tall narrow slide can be all margin
        return r.width >= 16 && r.height >= 16 ? r : CGRect(origin: .zero, size: size)
    }

    /// The photo's slide. `number` counts from 1.
    public func slide(_ p: SlidePhoto, number: Int = 1, of total: Int = 1) throws -> Slide {
        let ready = try p.opened(), whole = ready.whole
        let a = area, zoom = 1 + show.panZoom / 100 * Self.zoomMost
        let sx = a.width / whole.width, sy = a.height / whole.height, s = show.zoomToFill ? max(sx, sy) : min(sx, sy)
        let shown = CGSize(width: whole.width * s, height: whole.height * s)
        let cell = (show.zoomToFill ? a : CGRect(x: a.midX - shown.width / 2, y: a.midY - shown.height / 2, width: shown.width, height: shown.height)).rounded
        let target = CGSize(width: (cell.width * zoom).rounded(), height: (cell.height * zoom).rounded())
        var img = ready.image(covering: target)
        if let watermark { img = watermark.place(on: img) }
        guard let cg = Exporter.context.createCGImage(img, from: CGRect(origin: .zero, size: target), format: .RGBA8, colorSpace: space) else { throw SourceError.unreadable(p.item.master) }

        let under = draw { c in
            self.paintBackdrop(c)
            if self.show.castShadow, self.show.shadowOpacity > 0 {
                let t = self.show.shadowAngle * .pi / 180, d = self.show.shadowOffset * self.k
                c.saveGState()
                c.setShadow(offset: CGSize(width: cos(t) * d, height: sin(t) * d), blur: self.show.shadowRadius * self.k, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: self.show.shadowOpacity / 100))
                c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                c.fill(self.up(cell))
                c.restoreGState()
            }
        }
        let stars = show.ratingStars ? LibraryMetadataXMP.shown(for: p.item.id).rating : 0
        let words = caption(p.item, number: number, of: total)
        var over: CGImage?
        if stars > 0 || !words.isEmpty || show.stroke && show.strokeWidth > 0 {
            over = draw { c in
                if self.show.stroke, self.show.strokeWidth > 0 {
                    let lw = max(1, (self.show.strokeWidth * self.k).rounded())
                    c.setStrokeColor(self.show.strokeColor.cg()); c.setLineWidth(lw)
                    c.stroke(self.up(cell).insetBy(dx: lw / 2, dy: lw / 2))
                }
                if stars > 0 {
                    let z = 30 * self.k
                    self.text(String(repeating: "★", count: stars), size: z, color: self.show.starColor, in: cell.insetBy(dx: z * 0.6, dy: z * 0.5), .topLeft, c)
                }
                if !words.isEmpty {
                    let pad = 24 * self.k
                    self.text(words, size: self.show.captionSize * self.k, color: self.show.captionColor, in: CGRect(origin: .zero, size: self.size).insetBy(dx: pad, dy: pad), self.show.captionAnchor, c)
                }
            }
        }
        guard let under else { throw ModuleProblem("There isn't enough memory to draw the slide.") }
        return Slide(under: under, photo: cg, cell: cell, over: over)
    }

    /// Pan and Zoom at 100 grows the photo by this much of its size.
    static let zoomMost = 0.25
    /// How much bigger than its frame a photo gets while it shows.
    public var zoom: CGFloat { 1 + show.panZoom / 100 * Self.zoomMost }

    /// The intro or ending screen.
    public func title(_ t: Slideshow.TitleScreen) throws -> Slide {
        let all = CGRect(origin: .zero, size: size)
        guard let under = draw({ c in
            c.setFillColor(t.color.cg()); c.fill(all)
            self.text(t.text, size: t.size * self.k, color: t.textColor, in: all.insetBy(dx: self.size.width * 0.08, dy: self.size.height * 0.08), .center, c, shadow: false)
        }) else { throw ModuleProblem("There isn't enough memory to draw the slide.") }
        return Slide(under: under, photo: nil, cell: .zero, over: nil)
    }

    /// The backdrop alone (no photo to show).
    public func empty() -> Slide? { draw(paintBackdrop).map { Slide(under: $0, photo: nil, cell: .zero, over: nil) } }

    /// The slide as one picture.
    public func flat(_ s: Slide) -> CGImage? {
        guard s.photo != nil || s.over != nil else { return s.under }
        return draw { c in
            let all = CGRect(origin: .zero, size: self.size)
            c.draw(s.under, in: all)
            if let p = s.photo {
                c.saveGState()
                c.clip(to: self.up(s.cell))
                c.interpolationQuality = .high
                c.draw(p, in: self.up(s.cell))
                c.restoreGState()
            }
            if let o = s.over { c.draw(o, in: all) }
        }
    }

    public func caption(_ item: PhotoItem, number: Int, of total: Int) -> String { show.caption.text(item, number: number, of: total, custom: show.customText) }

    // MARK: Pieces

    /// Core Graphics counts from the bottom.
    private func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

    private func draw(_ body: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(c)
        return c.makeImage()
    }

    private func paintBackdrop(_ c: CGContext) {
        let all = CGRect(origin: .zero, size: size)
        c.setFillColor(show.background.cg()); c.fill(all)
        if let b = backdrop, show.backdropOpacity > 0 {
            let s = max(size.width / CGFloat(b.width), size.height / CGFloat(b.height)), w = CGFloat(b.width) * s, h = CGFloat(b.height) * s
            c.saveGState()
            c.setAlpha(show.backdropOpacity / 100)
            c.interpolationQuality = .high
            c.draw(b, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
            c.restoreGState()
        }
        guard show.wash, show.washOpacity > 0 else { return }
        // fades in along its angle, from corner to corner
        let t = show.washAngle * .pi / 180, d = CGPoint(x: cos(t), y: sin(t)), half = (abs(d.x) * size.width + abs(d.y) * size.height) / 2
        let colors = [show.washColor.cg(0), show.washColor.cg(show.washOpacity / 100)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) else { return }
        c.drawLinearGradient(g, start: CGPoint(x: all.midX - d.x * half, y: all.midY - d.y * half), end: CGPoint(x: all.midX + d.x * half, y: all.midY + d.y * half),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func text(_ s: String, size z: CGFloat, color: Slideshow.RGB, in box: CGRect, _ a: Slideshow.Anchor, _ c: CGContext, shadow: Bool = true) {
        PageText.draw(s, size: z, color: color, in: box, a, c, height: size.height, shadow: shadow)
    }
}

private extension CGRect {
    /// On whole pixels.
    var rounded: CGRect {
        let x = minX.rounded(), y = minY.rounded()
        return CGRect(x: x, y: y, width: max(1, maxX.rounded() - x), height: max(1, maxY.rounded() - y))
    }
}
