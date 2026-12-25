import CoreGraphics
import Foundation
import ImageIO

/// Making documents and layers from files (owner: files agent). Shared by the app and photon-cli.
public enum DocumentBackground: String, Codable, CaseIterable, Sendable {
    case white, black, transparent, color
    public var label: String { self == .color ? "Colour" : rawValue.capitalized }
}

public struct DocumentPreset: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var width: Int
    public var height: Int
    public var ppi: Double
    public init(name: String, width: Int, height: Int, ppi: Double) {
        self.name = name; self.width = width; self.height = height; self.ppi = ppi
    }
    public static let all: [DocumentPreset] = [
        DocumentPreset(name: "A4", width: 2480, height: 3508, ppi: 300),
        DocumentPreset(name: "Instagram Portrait", width: 1080, height: 1350, ppi: 72),
        DocumentPreset(name: "Instagram Square", width: 1080, height: 1080, ppi: 72),
        DocumentPreset(name: "Story", width: 1080, height: 1920, ppi: 72),
        DocumentPreset(name: "HD 1920 × 1080", width: 1920, height: 1080, ppi: 72),
        DocumentPreset(name: "4K 3840 × 2160", width: 3840, height: 2160, ppi: 72),
    ]
}

/// Photos ▸ Edit in Compose's document, as Lightroom Classic's Preferences ▸ External Editing ▸
/// Edit in Adobe Photoshop: Color Space (ProPhoto RGB, Adobe RGB (1998), Display P3, sRGB) and
/// Bit Depth (16 or 8 bits/component). Lightroom's defaults are ProPhoto RGB and 16 bits.
public struct ComposeEditing: Codable, Equatable, Sendable {
    /// nil = the photo's own profile (Display P3 for a raw).
    public var colorSpace: DocColorSpace?
    public var bitDepth: Int
    public init(colorSpace: DocColorSpace?, bitDepth: Int) { self.colorSpace = colorSpace; self.bitDepth = DocCanvas.validDepth(bitDepth) }
    public static let lightroomDefault = ComposeEditing(colorSpace: .proPhotoRGB, bitDepth: 16)
    /// The order Lightroom's Color Space menu lists them.
    public static let spaces: [DocColorSpace] = [.proPhotoRGB, .adobeRGB, .displayP3, .sRGB]

    static let spaceKey = "compose.editing.colorSpace", bitsKey = "compose.editing.bitDepth"

    /// The app's preference (Settings ▸ External Editing); Lightroom's defaults until it is set.
    public static var current: ComposeEditing {
        get {
            let s = CloudProvider.store.string(forKey: spaceKey).flatMap(DocColorSpace.init(rawValue:)) ?? lightroomDefault.colorSpace
            let b = CloudProvider.store.object(forKey: bitsKey) as? Int ?? lightroomDefault.bitDepth
            return ComposeEditing(colorSpace: s, bitDepth: b)
        }
        set {
            CloudProvider.store.set(newValue.colorSpace?.rawValue ?? lightroomDefault.colorSpace?.rawValue, forKey: spaceKey)
            CloudProvider.store.set(newValue.bitDepth, forKey: bitsKey)
        }
    }
}

public enum DocumentFactory {
    /// The name Photoshop gives its locked bottom layer.
    public static let backgroundName = "Background"

    /// A new blank document; non-transparent backgrounds get a locked Background fill layer,
    /// a transparent one starts with an empty "Layer 1" (as in Photoshop).
    public static func blank(width: Int, height: Int, ppi: Double = 300, background: DocumentBackground = .white,
                             color: RGB = RGB(1, 1, 1), colorSpace: DocColorSpace = .sRGB, bitDepth: Int = 8) -> PhotonDocument {
        let canvas = DocCanvas(width: width, height: height, ppi: ppi, colorSpace: colorSpace, bitDepth: bitDepth)
        var doc = PhotonDocument(canvas: canvas)
        let fill: RGB? = switch background {
        case .white: RGB(1, 1, 1)
        case .black: RGB(0, 0, 0)
        case .color: color
        case .transparent: nil
        }
        if let fill {
            var bg = DocLayer(.fill(FillContent(.solid(fill))), name: backgroundName)
            lockAsBackground(&bg)
            doc.layers = [bg]
        } else {
            doc.layers = [DocLayer(.paint(PaintContent(width: canvas.width, height: canvas.height, transform: .centred(in: canvas))),
                                   name: "Layer 1")]
        }
        return doc
    }

    /// Edit in Photoshop Mode: a document the size of the photo's cropped output whose locked
    /// Background is the photo (embedded into `package`, with a copy of `settings`). Remove fills
    /// the settings use are copied into the package's assets too, so the layer renders the same.
    /// `editing` is Lightroom's Preferences ▸ External Editing (Color Space, Bit Depth); nil = the
    /// photo's own profile (Display P3 for a raw) at 8 bits. `opened`: it is File ▸ Open, where a
    /// file keeps its own profile, mode and depth as in Photoshop; a raw still takes `editing`, in
    /// place of Camera Raw's workflow options.
    public static func fromPhoto(_ photo: URL, settings: EditSettings, into package: DocumentPackage,
                                 editing: ComposeEditing? = nil, opened: Bool = false) throws -> PhotonDocument {
        if PhotoScanner.isVideo(photo) { throw SourceError.video(photo) }
        if opened, settings.isDefault, let d = try InkFiles.document(photo, into: package) {
            var d = d
            d.source = VirtualCopy.master(of: photo).path
            d.fileInfo = FileInfo.of(photo)
            return d
        }
        // OpenEXR, Radiance, 32-bit TIFF: 32 Bits/Channel (Float32/FloatFiles.swift)
        if (opened && settings.isDefault) || FloatFiles.opens(photo), let d = try FloatFiles.document(photo, into: package) { return d }
        let src = try loadSource(photo)
        let editing = opened && src.asShotWhiteBalance == nil ? ComposeEditing(colorSpace: nil, bitDepth: depth(of: src)) : editing
        let out = Pipeline.outputSize(src, settings)
        let w = max(1, Int(out.width.rounded())), h = max(1, Int(out.height.rounded()))
        let assetID = try package.addAsset(copying: photo)
        try copyFills(of: settings, photo: photo, into: package)
        let canvas = DocCanvas(width: w, height: h, ppi: ppi(of: src) ?? 300, colorSpace: editing?.colorSpace ?? colorSpace(for: src, edited: !settings.isDefault),
                               bitDepth: editing?.bitDepth ?? 8)
        var layer = DocLayer(.image(ImageContent(assetID: assetID, originalName: photo.lastPathComponent, settings: settings,
                                                 pixelWidth: w, pixelHeight: h, transform: .centred(in: canvas))),
                             name: backgroundName)
        lockAsBackground(&layer)
        var doc = PhotonDocument(canvas: canvas, layers: [layer], source: VirtualCopy.master(of: photo).path)
        doc.fileInfo = FileInfo.of(photo)
        return doc
    }

    /// File ▸ Open as Smart Object…: a document the picture's size, whose one layer is the picture as a smart
    /// object, named after it. A photo keeps its edits, which stay changeable (Edit Contents).
    public static func openedAsSmartObject(_ file: URL, settings: EditSettings, into package: DocumentPackage) throws -> PhotonDocument {
        if layeredExtensions.contains(file.pathExtension.lowercased()) {
            var l = try smartObject(psd: file, canvas: DocCanvas(width: 1, height: 1), into: package)
            guard case .image(let i) = l.content else { throw DocumentError.unreadable(file, "it isn't a Photoshop file Photon can read") }
            var canvas = try DocumentPackage(directory: package.assetURL(i.assetID)).read().canvas
            canvas.special = nil
            l.content.transform = .centred(in: canvas)
            return PhotonDocument(canvas: canvas, layers: [l])
        }
        var doc = try fromPhoto(file, settings: settings, into: package, opened: false)
        doc.source = nil
        for i in doc.layers.indices {
            doc.layers[i].isBackground = false
            doc.layers[i].locks = LayerLocks()
            doc.layers[i].name = file.deletingPathExtension().lastPathComponent
        }
        return doc
    }

    /// `fromPhoto`, but a CMYK picture without edits makes a CMYK document of its inks, as File ▸ Open does.
    public static func fromFile(_ photo: URL, settings: EditSettings, into package: DocumentPackage, editing: ComposeEditing? = nil) throws -> PhotonDocument {
        if editing == nil, settings.isDefault, !PhotoScanner.isVideo(photo), var d = try InkFiles.document(photo, into: package) {
            d.source = VirtualCopy.master(of: photo).path
            d.fileInfo = FileInfo.of(photo)
            return d
        }
        if editing == nil, settings.isDefault, let d = try FloatFiles.document(photo, into: package) { return d }
        return try fromPhoto(photo, settings: settings, into: package, editing: editing)
    }

    /// The working space for a document made from a photo: Display P3 for a RAW, so colours the
    /// camera caught aren't clipped to sRGB the way an sRGB document would; the file's own profile
    /// when it is one Photon has (sRGB, Display P3, Adobe RGB, ProPhoto RGB); Display P3 for any
    /// other wide-gamut file; else sRGB. A greyscale file makes a Grayscale document, unless it has
    /// edits (they can colour it).
    static func colorSpace(for src: SourceImage, edited: Bool = false) -> DocColorSpace {
        if src.colorSpace.model == .monochrome { return edited ? .sRGB : DocColorSpace.matching(src.colorSpace) ?? .workingGray }
        if src.asShotWhiteBalance != nil { return .displayP3 }            // RAW
        if let p = DocColorSpace.matching(src.colorSpace), !p.isCMYK { return p }    // its own profile when Photon has it
        return src.colorSpace.isWideGamutRGB ? .displayP3 : .sRGB
    }

    /// Place Embedded: an image layer for `file`, embedded into `package`, fitted inside the canvas
    /// (never enlarged) and centred, named after the file.
    public static func imageLayer(for file: URL, canvas: DocCanvas, into package: DocumentPackage,
                                  settings: EditSettings? = nil) throws -> DocLayer {
        if layeredExtensions.contains(file.pathExtension.lowercased()) { return try smartObject(psd: file, canvas: canvas, into: package) }
        let src = try loadSource(file)
        let s = settings ?? EditSettings()
        let out = Pipeline.outputSize(src, s)
        let w = max(1, Int(out.width.rounded())), h = max(1, Int(out.height.rounded()))
        let assetID = try package.addAsset(copying: file)
        if settings != nil { try copyFills(of: s, photo: file, into: package) }
        var t = LayerTransform.centred(in: canvas)
        let k = fitScale(CGSize(width: w, height: h), in: canvas)
        t.scaleX = k; t.scaleY = k
        return DocLayer(.image(ImageContent(assetID: assetID, originalName: file.lastPathComponent, settings: s,
                                            pixelWidth: w, pixelHeight: h, transform: t)),
                        name: file.deletingPathExtension().lastPathComponent)
    }

    /// A pasted / merged bitmap as an image layer (embedded PNG), at 100%, centred on `center`
    /// (canvas px; nil = the canvas centre).
    public static func imageLayer(for image: CGImage, name: String, canvas: DocCanvas, into package: DocumentPackage,
                                  center: CGPoint? = nil) throws -> DocLayer {
        var t = LayerTransform.centred(in: canvas)
        if let center { t.x = Double(center.x); t.y = Double(center.y) }
        if let own = image.ownInks(for: canvas) {                              // the document's own kind of numbers: they stay, as pixels
            return DocLayer(.paint(PaintContent(width: image.width, height: image.height, transform: t,
                                                bitmapAssetID: try package.addAsset(ink: own.stored(bits: canvas.bitDepth) ?? own))), name: name)
        }
        let assetID = try package.addAsset(image: image, format: .asGiven)     // an image layer: its own file, as it is
        return DocLayer(.image(ImageContent(assetID: assetID, originalName: nil, settings: EditSettings(),
                                            pixelWidth: image.width, pixelHeight: image.height, transform: t)),
                        name: name)
    }

    /// Where Edit in Photoshop saves: `<photo name>.photon` beside it, or `-2`, `-3`… if taken.
    public static func documentURL(besides photo: URL) -> URL {
        let photo = VirtualCopy.master(of: photo)
        let dir = photo.deletingLastPathComponent(), base = photo.deletingPathExtension().lastPathComponent
        var url = dir.appendingPathComponent("\(base).\(DocumentPackage.pathExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(n).\(DocumentPackage.pathExtension)"); n += 1
        }
        return url
    }

    /// Makes that package's folder and returns it, so two documents made at once (poster.psd and
    /// poster.jpg opened together) never get the same one.
    public static func makeDocumentFolder(besides photo: URL) throws -> URL {
        while true {
            let url = documentURL(besides: photo)
            if mkdir(url.path, 0o755) == 0 { return url }
            guard errno == EEXIST else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path]) }
        }
    }

    // MARK: Helpers

    /// Scale that fits `size` inside the canvas without enlarging it.
    public static func fitScale(_ size: CGSize, in canvas: DocCanvas) -> Double {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(1, Double(canvas.width) / Double(size.width), Double(canvas.height) / Double(size.height))
    }

    /// True for files Photon can open as photos (RAW or raster).
    public static func isPhoto(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return PhotoScanner.rawExtensions.contains(ext) || PhotoScanner.rasterExtensions.contains(ext)
    }

    static func loadSource(_ url: URL) throws -> SourceImage {
        guard isPhoto(url) || PhotoScanner.layeredExtensions.contains(url.pathExtension.lowercased()) else { throw DocumentError.unreadable(url, "it isn't a photo Photon can read") }
        do {
            return try SourceImage(url: url, isRAW: PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()))
        } catch {
            throw DocumentError.unreadable(url, error.localizedDescription)
        }
    }

    /// The photo's own resolution (pixels per inch) when it records one.
    static func ppi(of src: SourceImage) -> Double? {
        let v = (src.properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        return v.flatMap { $0 >= 1 && $0 <= 10_000 ? $0 : nil }
    }

    /// 16 for a file with more than 8 bits a channel.
    static func depth(of src: SourceImage) -> Int {
        ((src.properties[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 8) > 8 ? 16 : 8
    }

    /// Remove-fill images the settings' Retouch layers use, by file name.
    public static func fills(of settings: EditSettings) -> [String] {
        settings.layers.flatMap { l -> [String] in
            if case .retouch(let r) = l.adjustment { return r.fills.map(\.file) }
            return []
        }
    }

    /// Copies the photo's Remove fills (kept beside the photo, in `FillStore`'s folder) into the
    /// package's assets under the same names. Missing ones are skipped (the layer renders without them).
    static func copyFills(of settings: EditSettings, photo: URL, into package: DocumentPackage) throws {
        let names = fills(of: settings)
        guard !names.isEmpty else { return }
        let folder = FillStore.folder(for: VirtualCopy.master(of: photo))
        let fm = FileManager.default
        for name in Set(names) {
            let from = folder.appendingPathComponent(SafeFiles.plainName(name)), to = package.assetURL(name)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            try fm.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
        }
    }

    /// Photoshop's Background: at the bottom, can't move, no transparency.
    static func lockAsBackground(_ layer: inout DocLayer) {
        layer.isBackground = true
        layer.locks.position = true
        layer.locks.transparency = true
    }
}
