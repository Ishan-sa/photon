import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Photoshop's slices: rectangles of the image exported as separate files (File ▸ Export ▸ Save
// for Web (Legacy)…). User slices are drawn with the Slice tool (C group) and kept in the
// document; auto slices fill the rest of the canvas and are worked out from the user slices
// whenever they're needed, as Photoshop does. Slices are numbered left to right, top to bottom.

/// Slice Options ▸ Slice Type.
public enum SliceKind: String, Codable, CaseIterable, Sendable {
    case image, noImage
    public var label: String { self == .image ? "Image" : "No Image" }
}

/// A user slice (Photoshop's Slice Options: type, name, URL, target, message text, alt tag).
public struct DocSlice: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    /// Canvas px, whole pixels.
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    /// nil = the default name, "<document>_<number>".
    public var name: String?
    public var kind: SliceKind = .image
    public var url = ""
    public var target = ""
    public var message = ""
    public var altText = ""
    /// The slice's own Save for Web settings (nil: the document's, which the auto slices use).
    public var web: WebSettings?
    /// New Layer Based Slice: the layer whose box this is (LayerSlices.swift). nil = a user slice.
    public var layer: UUID?

    public init(rect: CGRect, name: String? = nil) {
        let r = rect.standardized.integral
        x = Int(Double(r.minX).within(300_000)); y = Int(Double(r.minY).within(300_000))
        width = Int(Double(r.width).within(300_000)).asPixelSize; height = Int(Double(r.height).within(300_000)).asPixelSize
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        x = min(max((try? c.decodeIfPresent(Int.self, forKey: .x)) ?? 0, -300_000), 300_000)
        y = min(max((try? c.decodeIfPresent(Int.self, forKey: .y)) ?? 0, -300_000), 300_000)
        width = ((try? c.decodeIfPresent(Int.self, forKey: .width)) ?? 1).asPixelSize
        height = ((try? c.decodeIfPresent(Int.self, forKey: .height)) ?? 1).asPixelSize
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        kind = (try? c.decodeIfPresent(SliceKind.self, forKey: .kind)) ?? .image
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? ""
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        altText = (try? c.decodeIfPresent(String.self, forKey: .altText)) ?? ""
        web = (try? c.decodeIfPresent(WebSettings.self, forKey: .web)) ?? nil
        layer = (try? c.decodeIfPresent(UUID.self, forKey: .layer)) ?? nil
    }

    public var rect: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            let r = newValue.standardized
            x = Int(r.minX.rounded()); y = Int(r.minY.rounded())
            width = max(1, Int(r.maxX.rounded()) - x); height = max(1, Int(r.maxY.rounded()) - y)
        }
    }
}

/// One slice as the canvas shows it: a user slice or an auto slice, with its number.
public struct NumberedSlice: Equatable, Sendable {
    /// 1-based, left to right, top to bottom.
    public var number: Int
    public var rect: CGRect
    /// The user slice's id (nil for an auto slice).
    public var userID: UUID?
    public var isAuto: Bool { userID == nil }
}

public enum SliceOps {
    /// Every slice, user and auto, numbered left to right and top to bottom. Auto slices fill the
    /// canvas outside the user slices: the canvas is cut into bands at the user slices' top and
    /// bottom edges, and each band into pieces at their left and right edges (one user slice in
    /// the middle gives Photoshop's five: the band above, left, the slice, right, the band below).
    public static func numbered(_ doc: PhotonDocument) -> [NumberedSlice] {
        let canvas = doc.canvasRect
        let user = doc.slices.map { ($0.id, $0.rect.intersection(canvas)) }.filter { !$0.1.isNull && !$0.1.isEmpty }
        var all: [(CGRect, UUID?)] = user.map { ($0.1, $0.0) }
        for r in autoSlices(user.map(\.1), canvas: canvas) { all.append((r, nil)) }
        all.sort { a, b in a.0.minY != b.0.minY ? a.0.minY < b.0.minY : a.0.minX < b.0.minX }
        return all.enumerated().map { NumberedSlice(number: $0.offset + 1, rect: $0.element.0, userID: $0.element.1) }
    }

    /// The auto slices around `user` (canvas px).
    public static func autoSlices(_ user: [CGRect], canvas: CGRect) -> [CGRect] {
        guard !canvas.isEmpty else { return [] }
        if user.isEmpty { return [canvas] }
        var ys = Set([canvas.minY, canvas.maxY])
        for r in user { ys.insert(r.minY); ys.insert(r.maxY) }
        let cuts = ys.filter { $0 >= canvas.minY && $0 <= canvas.maxY }.sorted()
        var out: [CGRect] = []
        for (y0, y1) in zip(cuts, cuts.dropFirst()) where y1 > y0 {
            // the user slices across this band cover these x intervals
            let spans = user.filter { $0.minY < y1 && $0.maxY > y0 }.map { ($0.minX, $0.maxX) }.sorted { $0.0 < $1.0 }
            var x = canvas.minX
            for (a, b) in spans {
                if a > x { out.append(CGRect(x: x, y: y0, width: a - x, height: y1 - y0)) }
                x = max(x, b)
            }
            if x < canvas.maxX { out.append(CGRect(x: x, y: y0, width: canvas.maxX - x, height: y1 - y0)) }
        }
        return out
    }

    /// The default name of a slice: "<document>_<number, two digits>" (Photoshop's default naming).
    public static func defaultName(document: String, number: Int) -> String {
        String(format: "%@_%02d", document, number)
    }

    /// The file name (without extension) a slice exports as.
    public static func name(of s: NumberedSlice, in doc: PhotonDocument, documentName: String) -> String {
        if let id = s.userID, let n = doc.slices.first(where: { $0.id == id })?.name, !n.isEmpty { return n }
        return defaultName(document: documentName, number: s.number)
    }

    /// View ▸ New Guide Layout's counterpart: Slices From Guides. Every existing slice goes, and
    /// the cells between the guides (and the canvas edges) become user slices.
    public static func fromGuides(_ doc: inout PhotonDocument) -> Bool {
        let c = doc.canvasRect
        let xs = Set([c.minX, c.maxX] + doc.guides.filter(\.vertical).map { CGFloat($0.position.rounded()) }.filter { $0 > c.minX && $0 < c.maxX }).sorted()
        let ys = Set([c.minY, c.maxY] + doc.guides.filter { !$0.vertical }.map { CGFloat($0.position.rounded()) }.filter { $0 > c.minY && $0 < c.maxY }).sorted()
        guard !doc.guides.isEmpty else { return false }
        var slices: [DocSlice] = []
        for (y0, y1) in zip(ys, ys.dropFirst()) {
            for (x0, x1) in zip(xs, xs.dropFirst()) where x1 > x0 && y1 > y0 {
                slices.append(DocSlice(rect: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)))
            }
        }
        doc.slices = slices
        return true
    }

    /// Divide Slice…: across into `columns` and down into `rows` equal pieces (Photoshop's
    /// "Divide Horizontally Into … slices down" is rows, "Vertically Into … slices across" is
    /// columns). The pieces keep the slice's options; the first keeps its id. Returns the new ids.
    @discardableResult
    public static func divide(_ id: UUID, rows: Int, columns: Int, in doc: inout PhotonDocument) -> [UUID] {
        guard let i = doc.slices.firstIndex(where: { $0.id == id }) else { return [] }
        let s = doc.slices[i]
        let r = max(1, min(rows, s.height)), c = max(1, min(columns, s.width))
        guard r > 1 || c > 1 else { return [id] }
        var pieces: [DocSlice] = []
        for row in 0..<r {
            let y0 = s.y + s.height * row / r, y1 = s.y + s.height * (row + 1) / r
            for col in 0..<c {
                let x0 = s.x + s.width * col / c, x1 = s.x + s.width * (col + 1) / c
                var p = s
                if !(row == 0 && col == 0) { p.id = UUID(); p.name = nil }
                p.rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                pieces.append(p)
            }
        }
        doc.slices.replaceSubrange(i...i, with: pieces)
        return pieces.map(\.id)
    }

    /// Divide by size: pieces `pieceHeight` px tall and `pieceWidth` px wide (the last ones take
    /// what's left), Photoshop's "… pixels per slice".
    @discardableResult
    public static func divide(_ id: UUID, pieceHeight: Int?, pieceWidth: Int?, in doc: inout PhotonDocument) -> [UUID] {
        guard let s = doc.slices.first(where: { $0.id == id }) else { return [] }
        let rows = pieceHeight.map { max(1, Int((Double(s.height) / Double(max(1, $0))).rounded(.up))) } ?? 1
        let cols = pieceWidth.map { max(1, Int((Double(s.width) / Double(max(1, $0))).rounded(.up))) } ?? 1
        guard let i = doc.slices.firstIndex(where: { $0.id == id }), rows > 1 || cols > 1 else { return [id] }
        var pieces: [DocSlice] = []
        for row in 0..<rows {
            let y0 = s.y + (pieceHeight ?? s.height) * row, y1 = min(s.y + s.height, y0 + (pieceHeight ?? s.height))
            for col in 0..<cols {
                let x0 = s.x + (pieceWidth ?? s.width) * col, x1 = min(s.x + s.width, x0 + (pieceWidth ?? s.width))
                guard x1 > x0, y1 > y0 else { continue }
                var p = s
                if !(row == 0 && col == 0) { p.id = UUID(); p.name = nil }
                p.rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                pieces.append(p)
            }
        }
        doc.slices.replaceSubrange(i...i, with: pieces)
        return pieces.map(\.id)
    }

    /// Promote: an auto slice becomes a user slice (Slice Select's Promote button).
    @discardableResult
    public static func promote(_ rect: CGRect, in doc: inout PhotonDocument) -> UUID {
        let s = DocSlice(rect: rect)
        doc.slices.append(s)
        return s.id
    }

    /// Combine Slices: the selected user slices become one, their bounding box.
    @discardableResult
    public static func combine(_ ids: [UUID], in doc: inout PhotonDocument) -> UUID? {
        let picked = doc.slices.filter { ids.contains($0.id) }
        guard picked.count > 1, var first = picked.first else { return nil }
        first.rect = picked.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        doc.slices.removeAll { ids.contains($0.id) && $0.id != first.id }
        if let i = doc.slices.firstIndex(where: { $0.id == first.id }) { doc.slices[i] = first }
        return first.id
    }

    /// Stacking order (Slice Select's Bring to Front / Forward / Send Backward / to Back): later
    /// slices sit on top where they overlap.
    public enum Arrange: String, CaseIterable, Sendable { case front, forward, backward, back }

    public static func arrange(_ ids: [UUID], _ how: Arrange, in doc: inout PhotonDocument) {
        let picked = doc.slices.filter { ids.contains($0.id) }
        guard !picked.isEmpty else { return }
        switch how {
        case .front: doc.slices.removeAll { ids.contains($0.id) }; doc.slices += picked
        case .back: doc.slices.removeAll { ids.contains($0.id) }; doc.slices.insert(contentsOf: picked, at: 0)
        case .forward:
            for i in stride(from: doc.slices.count - 2, through: 0, by: -1) where ids.contains(doc.slices[i].id) && !ids.contains(doc.slices[i + 1].id) {
                doc.slices.swapAt(i, i + 1)
            }
        case .backward:
            for i in 1..<max(1, doc.slices.count) where ids.contains(doc.slices[i].id) && !ids.contains(doc.slices[i - 1].id) {
                doc.slices.swapAt(i, i - 1)
            }
        }
    }

    /// The topmost user slice under `p`.
    public static func userSlice(at p: CGPoint, in doc: PhotonDocument) -> DocSlice? {
        doc.slices.last { $0.rect.contains(p) }
    }

    // MARK: Export (Save for Web)

    public enum Format: String, CaseIterable, Sendable {
        case jpeg, png
        public var label: String { self == .jpeg ? "JPEG" : "PNG-24" }
        public var fileExtension: String { self == .jpeg ? "jpg" : "png" }
    }

    /// Which slices Save for Web writes (its "Slices:" menu).
    public enum Which: String, CaseIterable, Sendable {
        case allUser, all, selected
        public var label: String {
            switch self {
            case .allUser: "All User Slices"
            case .all: "All Slices"
            case .selected: "Selected Slices"
            }
        }
    }

    public struct ExportResult: Equatable, Sendable {
        public var files: [URL] = []
        public var skipped = 0
        public init(files: [URL] = [], skipped: Int = 0) { self.files = files; self.skipped = skipped }
    }

    /// Writes each slice of `composite` (the flattened canvas at 100%, top-left origin) into
    /// `folder` as `<name>.<ext>`. No Image slices are skipped. JPEG quality is 0–100 (Save for
    /// Web's scale); JPEG has no transparency, so a white matte goes behind (its default).
    public static func export(_ slices: [NumberedSlice], of composite: CGImage, doc: PhotonDocument, documentName: String,
                              format: Format, quality: Int, to folder: URL, colorSpace: CGColorSpace? = nil) throws -> ExportResult {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out = ExportResult()
        var taken = Set<String>()
        let space = colorSpace ?? doc.canvas.colorSpace.cgSpace
        for s in slices {
            if let id = s.userID, doc.slices.first(where: { $0.id == id })?.kind == .noImage { out.skipped += 1; continue }
            let r = s.rect.integral.intersection(CGRect(x: 0, y: 0, width: composite.width, height: composite.height))
            guard !r.isEmpty, let piece = composite.cropping(to: r) else { out.skipped += 1; continue }
            let w = Int(r.width), h = Int(r.height)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            if format == .jpeg { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
            ctx.draw(piece, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let made = ctx.makeImage() else { continue }
            let img = doc.canvas.isGray ? DocumentPixels.forFile(made, gray: true) : made
            let file = SafeFiles.uniqueName(ArtboardOps.fileName(name(of: s, in: doc, documentName: documentName)), ext: format.fileExtension, taken: &taken)
            let url = folder.appendingPathComponent(file).appendingPathExtension(format.fileExtension)
            try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
            if format == .jpeg {
                try DocumentPackage.writeJPEG(img, to: url, quality: Double(min(100, max(0, quality))) / 100)
            } else {
                try DocumentPackage.writePNG(img, to: url)
            }
            out.files.append(url)
        }
        return out
    }
}
