import CoreGraphics
import CoreImage
import CoreText
import Foundation

// What Lightroom's output modules (Slideshow, Print, Web) share: settings that can be changed by name,
// templates, a photo developed to a size, and text on a page.

public struct ModuleProblem: LocalizedError { public let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// A module's settings: a flat struct that is a JSON object in its files and on the command line.
public protocol ModuleSettings: Codable, Equatable, Sendable {
    init()
    /// "slideshow", for messages.
    static var what: String { get }
    /// Settings that may be left out or null.
    static var optionals: Set<String> { get }
    /// Where the user's templates are, in Photon's folder.
    static var templateFolder: String { get }
    static var builtIns: [ModuleTemplate<Self>] { get }
    /// What's wrong with them, if anything.
    var problem: String? { get }
}

extension ModuleSettings {
    /// These settings with some changed, by their names in the file. Unknown ones are refused; `lenient`
    /// passes them over (a template from a newer Photon).
    public func merging(_ changes: [String: Any], lenient: Bool = false) throws -> Self {
        func merge(_ a: [String: Any], _ b: [String: Any], _ path: String) throws -> [String: Any] {
            var out = a
            for (k, v) in b {
                if v is NSNull, path.isEmpty, Self.optionals.contains(k) { out[k] = nil; continue }
                if let old = a[k] {
                    if let o = old as? [String: Any], let n = v as? [String: Any] { out[k] = try merge(o, n, path + k + ".") } else { out[k] = v }
                } else if Self.optionals.contains(k), path.isEmpty || path == "watermark." { out[k] = v } else if !lenient {
                    throw ModuleProblem("There's no \(Self.what) setting “\(path)\(k)”.")
                }
            }
            return out
        }
        let mine = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
        let data = try JSONSerialization.data(withJSONObject: merge(mine, changes, ""))
        let s: Self
        func name(_ p: [any CodingKey]) -> String { p.map(\.stringValue).joined(separator: ".") }
        do { s = try JSONDecoder().decode(Self.self, from: data) } catch let DecodingError.typeMismatch(_, c) {
            throw ModuleProblem("“\(name(c.codingPath))” has the wrong kind of value.")
        } catch let DecodingError.dataCorrupted(c) {
            throw ModuleProblem("“\(name(c.codingPath))”: that isn't one of its values.")
        } catch let DecodingError.keyNotFound(k, c) {
            throw ModuleProblem("“\(name(c.codingPath + [k]))” is missing.")
        }
        if let p = s.problem { throw ModuleProblem(p) }
        return s
    }

    /// Reads settings written by any version: what's missing keeps its default.
    public static func read(_ data: Data) -> Self? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return try? Self().merging(o, lenient: true)
    }

    /// The first value out of its range, in words.
    static func outside(_ all: [(String, Double, ClosedRange<Double>)]) -> String? {
        all.first { !$0.2.contains($0.1) }.map { "\($0.0) is \($0.2.lowerBound.formatted())…\($0.2.upperBound.formatted())." }
    }
}

// MARK: - Templates

public struct ModuleTemplate<S: ModuleSettings>: Equatable, Sendable, Identifiable {
    public var name: String
    public var settings: S
    public var isBuiltIn = false
    public var id: String { name.lowercased() }
}

/// The user's templates: a file each in Photon's folder.
public struct ModuleTemplateStore<S: ModuleSettings>: Sendable {
    public let folder: URL
    public static var defaultFolder: URL { DocumentPackage.supportDirectory.appendingPathComponent(S.templateFolder, isDirectory: true) }
    public init(folder: URL = ModuleTemplateStore.defaultFolder) { self.folder = folder }

    /// “show”: the settings, whichever module's (the slideshow's files came first).
    private struct File: Codable { var name: String; var show: S }

    private func entries() -> [(URL, ModuleTemplate<S>)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { u in
                guard let d = try? Data(contentsOf: u), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let n = o["name"] as? String,
                      let s = o["show"], let sd = try? JSONSerialization.data(withJSONObject: s), let v = S.read(sd) else { return nil }
                return (u, ModuleTemplate(name: n, settings: v))
            }
    }

    public func list() -> [ModuleTemplate<S>] { entries().map(\.1).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    /// One by its name (any case).
    public func named(_ name: String) -> ModuleTemplate<S>? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        return (list() + S.builtIns).first { $0.id == n }
    }

    /// Saves it; one of the user's with the same name is changed.
    @discardableResult
    public func save(_ name: String, _ settings: S) throws -> ModuleTemplate<S> {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw ModuleProblem("Give the template a name.") }
        guard !S.builtIns.contains(where: { $0.id == n.lowercased() }) else { throw ModuleProblem("“\(n)” is one of Photon's own. Save it under another name.") }
        if let p = settings.problem { throw ModuleProblem(p) }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileHygiene.makeDirectory(folder)
        let url = entries().first { $0.1.id == n.lowercased() }?.0 ?? folder.appendingPathComponent(UUID().uuidString + ".json")
        try FileHygiene.write(e.encode(File(name: n, show: settings)), to: url)
        return .init(name: n, settings: settings)
    }

    /// Moves it to the Trash.
    public func delete(_ name: String) throws {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if S.builtIns.contains(where: { $0.id == n }) { throw ModuleProblem("“\(name)” is one of Photon's own and stays.") }
        guard let e = entries().first(where: { $0.1.id == n }) else { throw ModuleProblem("There's no template “\(name)”.") }
        try FileManager.default.trashItem(at: e.0, resultingItemURL: nil)
    }
}

public typealias SlideshowTemplateStore = ModuleTemplateStore<Slideshow>

// MARK: - A photo at a size

/// A photo for a slide or a page, with its settings.
public struct SlidePhoto: Sendable {
    public var item: PhotoItem
    public var settings: EditSettings
    public init(_ item: PhotoItem, _ settings: EditSettings) { self.item = item; self.settings = settings }

    /// Width over height of the finished photo.
    public var aspect: Double? { (try? opened().whole).map { $0.width / $0.height } }

    /// Its size once finished, px.
    public var finishedSize: CGSize? { try? finished() }
    func finished() throws -> CGSize { try opened().whole }

    struct Opened {
        let src: SourceImage, e: EditSettings
        /// The finished photo's size, px.
        let whole: CGSize

        /// The photo just covering `target` px, developed no bigger than that needs. What hangs over is cut
        /// evenly, or as `offset` says: x −1 shows the left end, 1 the right; y −1 the top, 1 the bottom.
        func image(covering target: CGSize, offset: CGPoint = .zero) -> CIImage {
            let (img, size) = scaled(covering: target)
            return Self.part(img, size, target, offset)
        }

        /// `target` px of a photo of `size`.
        static func part(_ img: CIImage, _ size: CGSize, _ target: CGSize, _ offset: CGPoint) -> CIImage {
            let x = ((size.width - target.width) / 2 * (1 + offset.x)).rounded(), y = ((size.height - target.height) / 2 * (1 - offset.y)).rounded()
            return img.cropped(to: CGRect(x: x, y: y, width: target.width, height: target.height)).transformed(by: .init(translationX: -x, y: -y))
        }

        /// All of the photo at the size that covers `target`; past its edges they go on.
        func scaled(covering target: CGSize) -> (CIImage, CGSize) {
            let s = max(target.width / whole.width, target.height / whole.height)
            let work = e.workingSize(src.size), long = max(work.width, work.height)
            let need = max(whole.width, whole.height) * s, share = max(whole.width, whole.height) / long
            let dim = min(long, max(DevelopedThumbnail.proxyEdge(e, size: src.size, base: need), need / max(share, 0.05)))
            var img = Pipeline.render(src, e, maxDimension: dim)
            img = img.transformed(by: .init(translationX: -img.extent.minX, y: -img.extent.minY))
            let k = max(target.width / img.extent.width, target.height / img.extent.height)
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(img.clampedToExtent(), forKey: kCIInputImageKey)
            f.setValue(k, forKey: kCIInputScaleKey)
            return (f.outputImage!, CGSize(width: img.extent.width * k, height: img.extent.height * k))
        }
    }

    func opened() throws -> Opened {
        let src = try SourceImage(url: item.master, isRAW: item.isRAW, time: settings.posterIfVideo(item.master)), e = settings.resolved(src)
        let whole = Pipeline.outputSize(src, e)
        guard whole.width >= 1, whole.height >= 1 else { throw SourceError.unreadable(item.master) }
        return Opened(src: src, e: e, whole: whole)
    }
}

// MARK: - Text

extension Slideshow.Caption {
    /// The words for a photo. `number` counts from 1.
    func text(_ item: PhotoItem, number: Int, of total: Int, custom: String) -> String {
        switch self {
        case .none: return ""
        case .filename: return item.master.lastPathComponent + (item.copyLabel.map { " (\($0))" } ?? "")
        case .sequence: return "\(number) / \(total)"
        case .custom: return custom
        case .date: return PhotoInfo.read(item.master).captureDate?.formatted(date: .long, time: .omitted) ?? ""
        case .equipment:
            let i = PhotoInfo.read(item.master)
            return [i.camera, i.lens].compactMap { $0 }.joined(separator: "  ·  ")
        case .exposure:
            let i = PhotoInfo.read(item.master)
            var out: [String] = []
            if let t = i.exposureTime, t > 0 { out.append(t < 0.3 ? "1/\(Int((1 / t).rounded())) sec" : "\(t.formatted(.number.precision(.fractionLength(0...1)))) sec") }
            if let f = i.fNumber { out.append("f/\(f.formatted(.number.precision(.fractionLength(0...1))))") }
            if let f = i.focalLength { out.append("\(f.formatted(.number.precision(.fractionLength(0)))) mm") }
            if let s = i.iso { out.append("ISO \(s)") }
            return out.joined(separator: "  ·  ")
        }
    }
}

enum PageText {
    /// Text inside `box` (from the top left of a page `height` high), wrapped to it and made smaller when it's too tall.
    static func draw(_ s: String, size z: CGFloat, color: Slideshow.RGB, in box: CGRect, _ a: Slideshow.Anchor, _ c: CGContext, height: CGFloat, shadow: Bool, alpha: Double = 1) {
        guard !s.isEmpty, box.width > 1, box.height > 1 else { return }
        var align: CTTextAlignment = a.x < 0 ? .left : a.x > 0 ? .right : .center
        let para = withUnsafeBytes(of: &align) { b in
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: b.baseAddress!)], 1)
        }
        var z = z
        while true {
            let attrs: [CFString: Any] = [kCTFontAttributeName: CTFontCreateWithName("HelveticaNeue-Medium" as CFString, z, nil), kCTForegroundColorAttributeName: color.cg(alpha),
                                          kCTParagraphStyleAttributeName: para]
            let setter = CTFramesetterCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!)
            let need = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: box.width, height: .greatestFiniteMagnitude), nil)
            if need.height > box.height, z > 6 { z *= 0.85; continue }
            let h = min(ceil(need.height) + 2, box.height)
            let y = a.y < 0 ? box.minY : a.y > 0 ? box.maxY - h : box.midY - h / 2
            let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: box.minX, y: height - y - h, width: box.width, height: h), transform: nil), nil)
            c.saveGState()
            c.textMatrix = .identity
            // readable over a photo too
            if shadow { c.setShadow(offset: CGSize(width: 0, height: -z * 0.04), blur: z * 0.18, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.7)) }
            CTFrameDraw(frame, c)
            c.restoreGState()
            return
        }
    }

    /// One line in the middle of `box`'s width, at its top and at the size asked. What's too long ends in “…”.
    static func line(_ s: String, size z: CGFloat, color: Slideshow.RGB, in box: CGRect, _ c: CGContext, height: CGFloat) {
        let attrs: [CFString: Any] = [kCTFontAttributeName: CTFontCreateWithName("HelveticaNeue-Medium" as CFString, z, nil), kCTForegroundColorAttributeName: color.cg()]
        func made(_ s: String) -> CTLine { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!) }
        let whole = made(s.components(separatedBy: .newlines).joined(separator: " "))
        // (nil: there's no room for the “…” either)
        guard box.width > 1, let line = CTLineCreateTruncatedLine(whole, box.width, .end, made("…")) else { return }
        var up: CGFloat = 0
        CTLineGetTypographicBounds(line, &up, nil, nil)
        c.saveGState()
        c.textMatrix = .identity
        c.textPosition = CGPoint(x: box.minX + CTLineGetPenOffsetForFlush(line, 0.5, box.width), y: height - box.minY - up)
        CTLineDraw(line, c)
        c.restoreGState()
    }
}
