import Foundation
import UniformTypeIdentifiers

/// What an export produces. Lightroom's export dialog, the everyday parts.
public struct ExportOptions: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case jpeg, heic, avif, png, tiff
        /// Documents only (`documentCases`): one page, the flattened picture.
        case pdf
        /// 32 Bits/Channel documents only (Float32/FloatFiles.swift): the light itself.
        case exr, hdr, pfm
        public static let allCases: [Format] = [.jpeg, .heic, .avif, .png, .tiff]
        public var label: String { ["jpeg": "JPEG", "heic": "HEIC", "avif": "AVIF", "png": "PNG", "tiff": "TIFF", "pdf": "PDF", "exr": "OpenEXR", "hdr": "Radiance", "pfm": "Portable Bit Map"][rawValue]! }
        public var fileExtension: String { ["jpeg": "jpg", "heic": "heic", "avif": "avif", "png": "png", "tiff": "tif", "pdf": "pdf", "exr": "exr", "hdr": "hdr", "pfm": "pfm"][rawValue]! }
        public var utType: UTType { switch self { case .jpeg: .jpeg; case .heic: .heic; case .avif: UTType("public.avif")!; case .png: .png; case .tiff: .tiff; case .pdf: .pdf; case .exr: .exr; case .hdr: UTType("public.radiance") ?? .image; case .pfm: UTType(filenameExtension: "pfm") ?? .image } }
        public var mimeType: String { self == .pdf ? "application/pdf" : "image/" + rawValue }
        public var isLossy: Bool { self == .jpeg || self == .heic || self == .avif }
        /// Maximize Compatibility is a choice: an SDR picture with a gain map, or the HDR one alone.
        /// (A JPEG can only have the gain map, PNG and TIFF only the HDR picture.)
        public var choosesGainMap: Bool { self == .heic || self == .avif }
    }

    public enum Resize: String, Codable, CaseIterable, Sendable {
        case original, longEdge, shortEdge, width, height, widthHeight, dimensions, megapixels, percentage
        public var label: String {
            ["original": "Original size", "longEdge": "Long edge", "shortEdge": "Short edge", "width": "Width", "height": "Height",
             "widthHeight": "Width & height", "dimensions": "Dimensions", "megapixels": "Megapixels", "percentage": "Percentage"][rawValue]!
        }
        /// The ones that take one length in pixels.
        public static let lengths: [Resize] = [.original, .longEdge, .shortEdge, .width, .height]
    }

    /// Existing Files: what to do when a file with the name is there.
    public enum ExistingFiles: String, Codable, CaseIterable, Sendable {
        case ask, rename, replace, skip
        public var label: String {
            switch self {
            case .ask: "Ask what to do"
            case .rename: "Choose a new name for the exported file"
            case .replace: "Overwrite WITHOUT WARNING"
            case .skip: "Skip"
            }
        }
        /// nil: ask (or, with no one to ask, number the new file).
        public var choice: Exporter.Existing? { switch self { case .ask: nil; case .rename: .rename; case .replace: .replace; case .skip: .skip } }
    }

    public enum ColorProfile: String, Codable, CaseIterable, Sendable {
        case sRGB, displayP3, adobeRGB, proPhotoRGB
        public var space: DocColorSpace {
            switch self { case .sRGB: .sRGB; case .displayP3: .displayP3; case .adobeRGB: .adobeRGB; case .proPhotoRGB: .proPhotoRGB }
        }
        public var label: String { space.label }
    }

    public var format: Format = .jpeg
    /// 0–100 on the familiar libjpeg/Lightroom scale (JPEG and HEIC).
    public var quality: Int = 90
    public var resize: Resize = .original
    /// Pixels for `resize` (ignored for `.original`).
    public var resizeValue: Int = 2048
    /// The second length of Width & height and Dimensions.
    public var resizeHeight: Int = 2048
    public var megapixels = 12.0
    /// 1…: 100 is the photo's own size.
    public var percentage = 50.0
    /// Lightroom's Don't Enlarge, unticked.
    public var enlarge = false
    /// Pixels per inch, written in the file: it changes no pixels, but print sharpening goes by it.
    public var resolution = 300.0
    /// Output Sharpening (nil: none).
    public var sharpening: OutputSharpening?
    /// Optional file-size cap in KB (JPEG/HEIC): quality drops, then size, until it fits.
    public var maxKB: Int?
    public var colorProfile: ColorProfile = .sRGB
    /// A CMYK document as JPEG, TIFF or PDF: converted to `colorProfile` instead of keeping its inks.
    public var convertsInk: Bool?
    /// HDR Output (nil: off). Photos edited in HDR are written as HDR; others as ever.
    public var hdr: HDRExport?
    /// PNG and TIFF: 8 or 16 bits per component (nil: 16). JPEG and HEIC have 8.
    public var bitDepth: Int?
    public var metadata: ExportMetadata = .all
    public var stripLocation = false
    public var removePeople = false
    public var watermark: WatermarkStyle?
    /// Added to each file name before the extension, e.g. "-edit".
    public var suffix = ""
    /// File Naming ▸ Rename To (nil: the photo's own name).
    public var naming: FileNameTemplate?
    /// ".JPG" instead of ".jpg".
    public var uppercaseExtension = false
    public var existing: ExistingFiles = .ask
    /// The Video section (see `video`); nil: its defaults.
    var videoOptions: VideoExportOptions?

    public init() {}

    /// Settings saved before some of these were there (or with a value this version doesn't know)
    /// keep everything else.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        self.init()
        format = get(.format, format); quality = get(.quality, quality)
        resize = get(.resize, resize); resizeValue = get(.resizeValue, resizeValue); resizeHeight = get(.resizeHeight, resizeHeight)
        megapixels = get(.megapixels, megapixels); percentage = get(.percentage, percentage); enlarge = get(.enlarge, enlarge)
        resolution = get(.resolution, resolution); sharpening = get(.sharpening, sharpening)
        hdr = get(.hdr, hdr)
        maxKB = get(.maxKB, maxKB); colorProfile = get(.colorProfile, colorProfile); bitDepth = get(.bitDepth, bitDepth)
        convertsInk = get(.convertsInk, convertsInk)
        metadata = get(.metadata, metadata); stripLocation = get(.stripLocation, stripLocation); removePeople = get(.removePeople, removePeople)
        watermark = get(.watermark, watermark); suffix = get(.suffix, suffix); naming = get(.naming, naming)
        uppercaseExtension = get(.uppercaseExtension, uppercaseExtension); existing = get(.existing, existing)
        video = get(.videoOptions, video)
    }

    var fileExtension: String { uppercaseExtension ? format.fileExtension.uppercased() : format.fileExtension }

    /// The output pixel size for a rendered image of `size` (never larger than it, unless `enlarge`).
    public func targetSize(for size: CGSize) -> CGSize {
        let w = size.width, h = size.height
        guard w > 0, h > 0, resize != .original, resizeValue > 0 else { return size }
        let v = CGFloat(resizeValue), u = CGFloat(max(1, resizeHeight))
        let s: CGFloat
        switch resize {
        case .original: s = 1
        case .longEdge: s = v / max(w, h)
        case .shortEdge: s = v / min(w, h)
        case .width: s = v / w
        case .height: s = v / h
        case .widthHeight: s = min(v / w, u / h)
        // the longer one goes with the photo's longer edge
        case .dimensions: s = min(max(v, u) / max(w, h), min(v, u) / min(w, h))
        case .megapixels: s = megapixels > 0 ? (CGFloat(megapixels) * 1e6 / (w * h)).squareRoot() : 1
        case .percentage: s = percentage > 0 ? CGFloat(percentage) / 100 : 1
        }
        let k = enlarge ? s : min(1, s)
        return CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
    }
}

/// The export dialog's HDR Output.
public struct HDRExport: Codable, Equatable, Sendable {
    /// HEIC and AVIF: an SDR picture any app shows, with a gain map that HDR screens make the HDR one of.
    /// Off: the HDR picture alone (PQ, 10 bits).
    public var maximizeCompatibility = true
    public init(maximizeCompatibility: Bool = true) { self.maximizeCompatibility = maximizeCompatibility }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maximizeCompatibility = (try? c.decodeIfPresent(Bool.self, forKey: .maximizeCompatibility)) ?? true
    }
}

/// A watermark image (any PNG/JPEG the user picks) in a corner.
public struct WatermarkStyle: Codable, Equatable, Sendable {
    public enum Corner: String, Codable, CaseIterable, Sendable {
        case bottomRight, bottomLeft, topRight, topLeft, center
        public var label: String {
            ["bottomRight": "Bottom right", "bottomLeft": "Bottom left", "topRight": "Top right", "topLeft": "Top left", "center": "Centre"][rawValue]!
        }
    }
    public var imagePath: String
    /// Watermark width as a fraction of the photo's width.
    public var size: Double = 0.12
    /// Gap from the edges as a fraction of the photo's width.
    public var margin: Double = 0.015
    public var opacity: Double = 1
    public var corner: Corner = .bottomRight
    public init(imagePath: String) { self.imagePath = imagePath }
}

public enum ExportNaming {
    /// `photo.ARW` → `photo<suffix>.jpg`; its virtual copy 1 → `photo-copy-1<suffix>.jpg`.
    public static func outputName(for item: PhotoItem, options: ExportOptions) -> String {
        stem(facts(item, options: options), options: options) + "." + options.fileExtension(for: item)
    }

    /// What a name is made from; only what the template asks for is read from the photo.
    public static func facts(_ item: PhotoItem, options: ExportOptions, index: Int = 0, total: Int = 1, size: CGSize? = nil) -> FileNameTemplate.Facts {
        let t = options.naming
        var f = FileNameTemplate.Facts(name: t?.saysCopy == true ? item.displayName : VirtualCopy.exportStem(item), copy: item.copyLabel ?? "",
                                       folder: item.master.deletingLastPathComponent().lastPathComponent, index: index, total: total)
        guard let t else { return f }
        if t.needsDate { f.date = PhotoInfo.read(item.master).captureDate ?? (try? FileManager.default.attributesOfItem(atPath: item.master.path))?[.modificationDate] as? Date }
        if t.needsRating { f.rating = LibraryMetadataXMP.shown(for: item.id).rating }
        // without the finished file, what the uncropped photo would come to
        if t.needsSize, item.isVideo { let i = VideoInfo.read(item.master); f.size = i.isPlayable ? options.video.target(for: i).size : .zero } else if t.needsSize { f.size = size ?? options.targetSize(for: PhotoInfo.read(item.master).pixelSize ?? .zero) }
        return f
    }

    static func stem(_ f: FileNameTemplate.Facts, options: ExportOptions) -> String { (options.naming?.render(f) ?? f.name) + options.suffix }

    /// `base.jpg`, or the first of `base 2.jpg`, `base 3.jpg`… that isn't in `used`, which it joins.
    static func free(_ base: String, options: ExportOptions, used: inout Set<String>) -> String { free(base, ext: options.fileExtension, used: &used) }

    static func free(_ base: String, ext: String, used: inout Set<String>) -> String {
        var name = base + "." + ext, n = 2
        while used.contains(name.lowercased()) { name = "\(base) \(n).\(ext)"; n += 1 }
        used.insert(name.lowercased())
        return name
    }

    static func taken(in folder: URL?) -> Set<String> {
        Set((folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []).map { $0.lowercased() })
    }

    /// Output names for a batch, numbering clashes (`a.jpg`, `a 2.jpg`) so nothing overwrites anything else.
    /// With `avoiding`, names already taken in that folder are numbered past too, and so are `reserved` ones.
    public static func names(for items: [PhotoItem], options: ExportOptions, avoiding folder: URL? = nil, reserved: Set<String> = []) -> [String] {
        var used = taken(in: folder).union(reserved)
        return items.enumerated().map { i, item in
            free(stem(facts(item, options: options, index: i, total: items.count), options: options), ext: options.fileExtension(for: item), used: &used)
        }
    }

    /// Default destination: an "Exports" folder inside the photos' folder.
    public static func defaultFolder(for folder: URL) -> URL {
        folder.standardizedFileURL.appendingPathComponent("Exports", isDirectory: true)
    }
}
