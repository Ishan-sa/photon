import CoreGraphics
import Foundation

/// File ▸ Export ▸ Paths to Illustrator…: the document's paths as an .ai file.
///
/// What it writes is a PDF 1.5 file, which is what an .ai file has been since Illustrator 9 (without
/// Illustrator's private copy of the drawing, which nothing but Illustrator writes). Illustrator and
/// anything else that opens PDFs opens it. The page is as big as the document prints, each path is
/// one compound path in a layer with the path's name, and it has a thin black stroke: Photoshop's
/// have neither stroke nor fill, but a PDF path without either isn't kept by the programs that open it.
public struct PathsToIllustrator: Equatable, Sendable {
    /// The Paths pop-up.
    public enum Choice: Equatable, Hashable, Sendable {
        case workPath, all, bounds, saved(UUID)
    }

    public var choice: Choice
    /// Points.
    public var strokeWidth = 1.0
    public init(_ choice: Choice = .all) { self.choice = choice }

    /// The pop-up's choices for `doc`, with their titles.
    public static func choices(_ doc: PhotonDocument) -> [(choice: Choice, title: String)] {
        let work = doc.workPath?.isEmpty == false
        return (work ? [(.workPath, "Work Path")] : []) + (work || !doc.paths.isEmpty ? [(.all, "All Paths")] : [])
            + [(.bounds, "Document Bounds")] + doc.paths.map { (.saved($0.id), $0.name) }
    }

    /// What goes in the file, canvas px.
    public func paths(_ doc: PhotonDocument) -> [NamedPath] {
        let work = doc.workPath.flatMap { $0.isEmpty ? nil : NamedPath(name: "Work Path", path: $0) }
        return switch choice {
        case .workPath: [work].compactMap { $0 }
        case .all: doc.paths + [work].compactMap { $0 }
        case .bounds: [NamedPath(name: "Document Bounds", path: .rectangle(doc.canvasRect))]
        case .saved(let id): doc.paths.filter { $0.id == id }
        }
    }

    public func write(_ doc: PhotonDocument, to url: URL) throws {
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
        try data(doc, title: url.deletingPathExtension().lastPathComponent).write(to: url, options: .atomic)
    }

    public func data(_ doc: PhotonDocument, title: String = "") throws -> Data {
        let list = paths(doc).filter { !$0.path.isEmpty }
        guard !list.isEmpty else { throw DocExporter.Failure("There is no path to write.") }
        let k = 72 / max(doc.canvas.ppi, 1), w = Double(doc.canvas.width) * k, h = Double(doc.canvas.height) * k
        func n(_ v: Double) -> String {
            let s = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v)
            let t = s.hasSuffix("0") || s.hasSuffix(".") ? String(s.reversed().drop { $0 == "0" }.reversed()) : s
            let u = t.hasSuffix(".") ? String(t.dropLast()) : t
            return u == "-0" ? "0" : u
        }
        func at(_ p: CGPoint) -> String { "\(n(Double(p.x) * k)) \(n(h - Double(p.y) * k))" }                  // PDF's y goes up

        var drawing = "0 0 0 RG\n\(n(strokeWidth)) w\n"
        for (i, p) in list.enumerated() {
            drawing += "/OC /L\(i) BDC\n"
            for s in p.path.subpaths {
                guard let first = s.nodes.first else { continue }
                drawing += "\(at(first.anchor)) m\n"
                func go(_ a: PathNode, _ b: PathNode) {
                    drawing += a.outHandle == a.anchor && b.inHandle == b.anchor ? "\(at(b.anchor)) l\n" : "\(at(a.outHandle)) \(at(b.inHandle)) \(at(b.anchor)) c\n"
                }
                for (a, b) in zip(s.nodes, s.nodes.dropFirst()) { go(a, b) }
                if s.closed, s.nodes.count > 1, let last = s.nodes.last {
                    if last.outHandle != last.anchor || first.inHandle != first.anchor { go(last, first) }
                    drawing += "h\n"
                }
            }
            drawing += "S\nEMC\n"
        }

        // the names, in UTF-16 with its mark: PDF's text strings
        func text(_ s: String) -> String { "<FEFF" + s.utf16.map { String(format: "%04X", $0) }.joined() + ">" }
        let layer = 7, refs = list.indices.map { "\(layer + $0) 0 R" }.joined(separator: " ")
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [\(refs)] /D << /Order [\(refs)] /ON [\(refs)] >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(n(w)) \(n(h))] /Contents 4 0 R /Resources 5 0 R >>",
            "<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)endstream",
            "<< /ProcSet [/PDF] /Properties << \(list.indices.map { "/L\($0) \(layer + $0) 0 R" }.joined(separator: " ")) >> >>",
            "<< /Title \(text(title)) /Creator (Photon) /Producer (Photon) >>",
        ]
        objects += list.map { "<< /Type /OCG /Name \(text($0.name)) >>" }
        var out = Data("%PDF-1.5\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 0x0A]
        var offsets: [Int] = []
        for (i, o) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n\(o)\nendobj\n".utf8))
        }
        let table = out.count
        out.append(Data(("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
            + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(table)\n%%EOF\n").utf8))
        return out
    }
}
