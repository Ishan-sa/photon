import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Renders a document flattened and writes it: Export As and Quick Export in the app, `doc export`
/// for photon-cli and MCP.
public enum DocExporter {
    public struct Failure: LocalizedError {
        public var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    public static func export(_ doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions, to url: URL) async -> Result<CGSize, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let size = try write(doc, renderer: renderer, options: options, to: url)
                return .success(size)
            } catch {
                return .failure(error)
            }
        }.value
    }

    /// The flattened canvas at `width` px (aspect kept), in the export's colour space. Formats
    /// without transparency (JPEG, HEIC) get a white matte, as in Photoshop's Export As. A Grayscale
    /// document keeps its grey profile, and the file has one channel (`ImageWriter.encode`);
    /// a CMYK one keeps its inks in the formats that hold them.
    public static func render(_ doc: PhotonDocument, renderer: DocumentRenderer, width: Int, options: ExportOptions) -> CGImage? {
        let scale = Self.scale(doc, width: width, options)
        if doc.canvas.isCMYK, options.format.holdsInk, options.convertsInk != true {
            let bits = options.format == .tiff ? options.bitDepth ?? doc.canvas.bitDepth : 8
            return InkFiles.flattened(doc, renderer: renderer, scale: scale, bits: bits, alpha: options.format == .tiff)
        }
        var img = renderer.picture(doc, scale: scale)
        if doc.canvas.isFloat { img = (doc.canvas.floatPreview ?? FloatPreview()).shown(img) }        // as it looks on the screen
        if options.format.isLossy || options.format == .pdf { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
        let space = doc.canvas.lookSpace.isGray ? doc.canvas.colorSpace : options.colorProfile.space
        if options.bitDepth == 16, !options.format.isLossy { return renderer.cgImage(img, format: DocPixelFormat(space: space, bits: 16)) }
        return renderer.cgImage(img, colorSpace: space)
    }

    /// The scale that makes the canvas `width` px wide. At the size the options ask for it goes by the longer side: from a
    /// portrait's rounded width, a long edge of 100 px came out at 101.
    static func scale(_ doc: PhotonDocument, width: Int, _ options: ExportOptions) -> CGFloat {
        let t = options.targetSize(for: doc.size)
        if doc.size.height > doc.size.width, width == max(1, Int(t.width)) { return t.height / doc.size.height }
        return CGFloat(width) / CGFloat(doc.canvas.width)
    }

    public static func metadata(_ doc: PhotonDocument, size: CGSize) -> [CFString: Any] {
        var p: [CFString: Any] = [kCGImagePropertyDPIWidth: doc.canvas.ppi, kCGImagePropertyDPIHeight: doc.canvas.ppi, kCGImagePropertyOrientation: 1]
        doc.fileInfo?.write(into: &p)
        return p
    }

    /// The exported file, and its size in pixels.
    public static func encoded(_ doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions) throws -> (data: Data, size: CGSize) {
        let target = options.targetSize(for: doc.size)
        let width = max(1, Int(target.width))
        let data: Data
        let size: CGSize
        if options.format.isFloat, !doc.canvas.isFloat { throw Failure("\(options.format.label) files are 32 Bits/Channel: change the document's mode first.") }
        if options.format.isFloat || (options.format == .tiff && doc.canvas.isFloat && options.bitDepth ?? 32 == 32) {
            return try FloatFiles.encoded(doc, renderer: renderer, format: options.format, scale: scale(doc, width: width, options), profile: options.colorProfile)
        }
        if options.bitDepth == 32 { throw Failure("32 bits go with a 32 Bits/Channel document and TIFF, OpenEXR, Radiance or PFM.") }
        if let kb = options.maxKB, options.format.isLossy {
            guard let r = ImageWriter.fitUnderCap(fullWidth: width, maxBytes: kb * 1024, format: options.format, quality: options.quality,
                                                  metadata: { metadata(doc, size: $0) },
                                                  render: { render(doc, renderer: renderer, width: $0, options: options) }) else {
                throw Failure("It can't be made smaller than \(kb) KB.")
            }
            data = r.data; size = r.size
        } else {
            guard let cg = render(doc, renderer: renderer, width: width, options: options) else { throw Failure("The document couldn't be rendered.") }
            size = CGSize(width: cg.width, height: cg.height)
            data = ImageWriter.encode(cg, format: options.format, quality: options.quality, metadata: metadata(doc, size: size))
        }
        return (data, size)
    }

    @discardableResult
    public static func write(_ doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions, to url: URL) throws -> CGSize {
        let (data, size) = try encoded(doc, renderer: renderer, options: options)
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)       // the photo it was made from, above all
        try data.write(to: url, options: .atomic)
        return size
    }
}
