import Foundation
import UniformTypeIdentifiers

/// What an export produces. Lightroom's export dialog, the everyday parts.
public struct ExportOptions: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case jpeg, heic, png, tiff
        public var label: String { ["jpeg": "JPEG", "heic": "HEIC", "png": "PNG", "tiff": "TIFF"][rawValue]! }
        public var fileExtension: String { ["jpeg": "jpg", "heic": "heic", "png": "png", "tiff": "tif"][rawValue]! }
        public var utType: UTType { [.jpeg, .heic, .png, .tiff][Self.allCases.firstIndex(of: self)!] }
        public var isLossy: Bool { self == .jpeg || self == .heic }
    }

    public enum Resize: String, Codable, CaseIterable, Sendable {
        case original, longEdge, shortEdge, width, height
        public var label: String {
            ["original": "Original size", "longEdge": "Long edge", "shortEdge": "Short edge", "width": "Width", "height": "Height"][rawValue]!
        }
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
    /// Pixels for `resize` (ignored for `.original`). Never enlarges.
    public var resizeValue: Int = 2048
    /// Optional file-size cap in KB (JPEG/HEIC): quality drops, then size, until it fits.
    public var maxKB: Int?
    public var colorProfile: ColorProfile = .sRGB
    /// PNG and TIFF: 8 or 16 bits per component (nil: 16). JPEG and HEIC have 8.
    public var bitDepth: Int?
    public var stripLocation = false
    public var watermark: WatermarkStyle?
    /// Added to each file name before the extension, e.g. "-edit".
    public var suffix = ""

    public init() {}

    /// The output pixel size for a rendered image of `size` (never larger than the original).
    public func targetSize(for size: CGSize) -> CGSize {
        let w = size.width, h = size.height
        guard w > 0, h > 0, resize != .original, resizeValue > 0 else { return size }
        let v = CGFloat(resizeValue)
        let s: CGFloat
        switch resize {
        case .original: s = 1
        case .longEdge: s = v / max(w, h)
        case .shortEdge: s = v / min(w, h)
        case .width: s = v / w
        case .height: s = v / h
        }
        let k = min(1, s)
        return CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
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
        VirtualCopy.exportStem(item) + options.suffix + "." + options.format.fileExtension
    }

    /// Output names for a batch, numbering clashes (`a.jpg`, `a 2.jpg`) so nothing overwrites anything else.
    /// With `avoiding`, names already taken in that folder are numbered past too.
    public static func names(for items: [PhotoItem], options: ExportOptions, avoiding folder: URL? = nil) -> [String] {
        var used = Set((folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []).map { $0.lowercased() })
        return items.map { item in
            let base = VirtualCopy.exportStem(item) + options.suffix
            var name = base + "." + options.format.fileExtension
            var n = 2
            while used.contains(name.lowercased()) { name = "\(base) \(n).\(options.format.fileExtension)"; n += 1 }
            used.insert(name.lowercased())
            return name
        }
    }

    /// Default destination: an "Exports" folder inside the photos' folder.
    public static func defaultFolder(for folder: URL) -> URL {
        folder.standardizedFileURL.appendingPathComponent("Exports", isDirectory: true)
    }
}
