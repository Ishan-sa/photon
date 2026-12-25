import CoreGraphics
import CoreText
import Foundation

/// A PDF of pictures, a page each at the size it prints. Pages go in one at a time, so a long one
/// needs memory for one picture.
final class PicturePDF {
    struct Page {
        var picture: CGImage
        var ppi: Double
        /// Written above the picture, on a page that much taller.
        var title: Title?
        init(_ picture: CGImage, ppi: Double, title: Title? = nil) { self.picture = picture; self.ppi = ppi; self.title = title }
    }

    struct Title {
        var text: String
        var font = "Helvetica"
        /// Points.
        var size = 12.0
        var color = RGB(0, 0, 0), paper = RGB(1, 1, 1)
        /// How much taller it makes the page, points.
        var height: Double { (size * 1.8).rounded(.up) }
    }

    private let bytes = NSMutableData()
    private let context: CGContext
    private let jpeg: Int?, includeICC: Bool

    /// `jpeg`: the pictures as JPEGs of this quality, 0–12; nil keeps every pixel (ZIP).
    init(jpeg: Int?, includeICC: Bool = true) throws {
        guard let consumer = CGDataConsumer(data: bytes), let c = CGContext(consumer: consumer, mediaBox: nil, [kCGPDFContextCreator: "Photon"] as CFDictionary) else {
            throw DocExporter.Failure("The PDF couldn't be made.")
        }
        context = c; self.jpeg = jpeg; self.includeICC = includeICC
    }

    func add(_ p: Page) {
        let k = 72 / max(p.ppi, 1), size = CGSize(width: Double(p.picture.width) * k, height: Double(p.picture.height) * k)
        var box = CGRect(x: 0, y: 0, width: size.width, height: size.height + (p.title?.height ?? 0))
        context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        if let t = p.title {
            context.setFillColor(Self.color(t.paper))
            context.fill(CGRect(x: 0, y: size.height, width: box.width, height: t.height))
            let font = CTFontCreateWithName(t.font as CFString, t.size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: t.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): Self.color(t.color),
            ]))
            context.textPosition = CGPoint(x: min(t.size * 0.4, box.width / 4), y: size.height + t.height * 0.32)
            CTLineDraw(line, context)
        }
        context.interpolationQuality = .none
        context.draw(stored(p.picture), in: CGRect(origin: .zero, size: size))
        context.endPDFPage()
    }

    /// The picture as the PDF is to hold it.
    private func stored(_ cg: CGImage) -> CGImage {
        var out = cg
        if let jpeg {
            let d = ImageWriter.encode(cg, format: .jpeg, quality: ImageProcessor.jpegQuality(jpeg), metadata: [:])
            out = CGDataProvider(data: d as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) } ?? cg
        } else {
            out = DocumentPixels.forFile(cg)
        }
        guard !includeICC, let model = out.colorSpace?.model else { return out }
        let plain = model == .cmyk ? CGColorSpaceCreateDeviceCMYK() : model == .monochrome ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        return out.copy(colorSpace: plain) ?? out
    }

    private static func color(_ c: RGB) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1) }

    func finish() -> Data {
        context.closePDF()
        return bytes as Data
    }

    static func data(_ pages: [Page], jpeg: Int?, includeICC: Bool = true) throws -> Data {
        let p = try PicturePDF(jpeg: jpeg, includeICC: includeICC)
        for x in pages { p.add(x) }
        return p.finish()
    }
}

/// File ▸ Export ▸ Artboards to PDF….
public struct ArtboardsToPDF: Codable, Equatable, Sendable {
    /// All the artboards in one PDF, a page each; off, a PDF for each.
    public var multiPage = true
    /// JPEG encoding with `quality`; off is ZIP, which loses nothing.
    public var jpeg = true
    /// 0–12.
    public var quality = 8
    public var includeICC = true
    public var includeOverlapping = false
    public var includeBackground = true
    public var reverseOrder = false
    /// Include Artboard Name: above its picture, on a page that much taller.
    public var includeNames = false
    /// Points.
    public var nameSize = 12.0
    public var nameColor = RGB(0, 0, 0)
    /// Canvas Extension Color: what the name is on.
    public var paper = RGB(1, 1, 1)
    public init() {}

    /// Writes `<name>.pdf`, or `<name>-<artboard>.pdf` for each. `ids`: some of the artboards; none is all of them.
    /// Pages follow the artboards as they were made (the bottom of the Layers panel first).
    public func run(_ doc: PhotonDocument, ids: [UUID] = [], renderer: DocumentRenderer, to folder: URL, name: String, progress: (Int) -> Bool = { _ in true }) throws -> [URL] {
        guard (0...12).contains(quality) else { throw DocExporter.Failure("The quality is 0 to 12.") }
        guard (4...200).contains(nameSize) else { throw DocExporter.Failure("The names can be 4 to 200 points.") }
        let picked = doc.artboards.filter { ids.isEmpty || ids.contains($0.id) }, boards = reverseOrder ? picked.reversed() : picked
        guard !boards.isEmpty else { throw DocExporter.Failure("The document has no artboards.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var scope = ArtboardOps.ExportScope()
        scope.includeOverlapping = includeOverlapping; scope.includeBackground = includeBackground
        let base = ArtboardOps.fileName(name)
        var taken = Set<String>(), out: [URL] = []
        func place(_ stem: String) throws -> URL {
            let u = folder.appendingPathComponent(SafeFiles.uniqueName(stem, ext: "pdf", taken: &taken)).appendingPathExtension("pdf")
            try SafeFiles.checkOutput(u, madeFrom: doc.sourceFiles)
            return u
        }
        let one = multiPage ? (try place(base), try PicturePDF(jpeg: jpeg ? quality : nil, includeICC: includeICC)) : nil
        for (i, ab) in boards.enumerated() {
            guard progress(i) else { throw CancellationError() }
            try autoreleasepool {
                guard let d = ArtboardOps.document(for: ab.id, in: doc, options: scope),
                      let cg = LayerFileOptions.picture(d, renderer: renderer, inks: true, transparent: !jpeg) else { throw DocExporter.Failure("The artboard “\(ab.name)” couldn't be drawn.") }
                let page = PicturePDF.Page(cg, ppi: d.canvas.ppi, title: includeNames ? .init(text: ab.name, size: nameSize, color: nameColor, paper: paper) : nil)
                if let one { one.1.add(page); return }
                let url = try place(base + "-" + ArtboardOps.fileName(ab.name))
                try PicturePDF.data([page], jpeg: jpeg ? quality : nil, includeICC: includeICC).write(to: url, options: .atomic)
                out.append(url)
            }
        }
        if let one { try one.1.finish().write(to: one.0, options: .atomic); out = [one.0] }
        _ = progress(boards.count)
        return out
    }
}
