import CoreGraphics
import Foundation

/// Layer ▸ Quick Export as PNG and Export As…: layers as files of their own, each cut to what shows of it,
/// with its mask, styles and smart filters; what hangs over the canvas comes too.
public enum LayerExport {
    /// Whether there's something to export: not an adjustment or an empty layer.
    public static func can(_ id: UUID, in doc: PhotonDocument) -> Bool {
        guard !doc.canvas.isFlat, let l = doc.layer(id) else { return false }
        return DocumentRenderer.mayHaveBounds(l, in: doc)
    }

    /// The layer alone, on a canvas its size. nil: nothing of it shows.
    public static func document(for id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer) -> PhotonDocument? {
        guard can(id, in: doc), var l = doc.layer(id) else { return nil }
        if l.artboard != nil { return ArtboardOps.document(for: id, in: doc) }
        l.visible = true; l.clipped = false; l.blend = .normal                              // nothing below to blend with
        var d = doc
        d.layers = [l]
        d.slices = []; d.clearRemarks(); d.guides = []
        d.comps = []; d.appliedComp = nil; d.lastState = nil; d.compLook = nil; d.animation = nil; d.video = nil
        d = DocumentOps.revealAll(d)
        guard let r = DocumentOps.contentRect(d, renderer: renderer, basis: .transparent), !r.isEmpty else { return nil }
        return r == d.canvasRect ? d : DocumentOps.crop(d, to: r)
    }

    /// Writes the layers into `folder` as `<layer name>.<ext>`, numbered where two have one name. Files already there
    /// are kept (`replacing`: written over, never an original).
    public static func files(_ ids: [UUID], of doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions, to folder: URL, replacing: Bool = false) throws -> [(url: URL, size: CGSize)] {
        let made = ids.compactMap { id in document(for: id, in: doc, renderer: renderer).map { (doc.layer(id)!.name, $0) } }
        guard !made.isEmpty else { throw DocExporter.Failure("Nothing of \(ids.count == 1 ? "the layer" : "the layers") shows, so there is nothing to export.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = options.format.fileExtension
        var taken = Set<String>(), out: [(URL, CGSize)] = []
        for (name, d) in made {
            var url = folder.appendingPathComponent(SafeFiles.uniqueName(ArtboardOps.fileName(name), ext: ext, taken: &taken)).appendingPathExtension(ext)
            let stem = url.deletingPathExtension().lastPathComponent
            var n = 2
            while !replacing, FileManager.default.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent(SafeFiles.uniqueName("\(stem) \(n)", ext: ext, taken: &taken)).appendingPathExtension(ext); n += 1
            }
            out.append((url, try DocExporter.write(d, renderer: renderer, options: options, to: url)))
        }
        return out
    }
}
