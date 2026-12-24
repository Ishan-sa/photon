import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// File ▸ Export ▸ Artboards to Files… and Export As per artboard: each artboard written as its
// own file, named after the artboard. Shared by the app and photon-cli (`doc artboard export`).

public enum ArtboardFileType: String, CaseIterable, Sendable {
    case jpeg, png, tiff, psd
    public var label: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG-24"
        case .tiff: "TIFF"
        case .psd: "PSD"
        }
    }
    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .tiff: "tif"
        case .psd: "psd"
        }
    }
    var imageFormat: ExportOptions.Format? {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .tiff: .tiff
        case .psd: nil
        }
    }
}

extension ArtboardOps {
    /// Writes each artboard in `ids` (all of them when empty) into `folder` as
    /// `<prefix><artboard name>.<ext>`. JPEG quality is 0–100; JPEG gets a white matte where the
    /// artboard is transparent. Returns the files, in the artboards' order.
    public static func exportFiles(_ doc: PhotonDocument, ids: [UUID] = [], renderer: DocumentRenderer, to folder: URL, prefix: String = "",
                                   type: ArtboardFileType = .png, quality: Int = 90, options: ExportScope = ExportScope()) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let boards = doc.artboards.filter { ids.isEmpty || ids.contains($0.id) }
        var out: [URL] = []
        var taken = Set<String>()
        for ab in boards {
            guard let d = document(for: ab.id, in: doc, options: options) else { continue }
            let name = SafeFiles.uniqueName(fileName(prefix + ab.name), ext: type.fileExtension, taken: &taken)
            let url = folder.appendingPathComponent(name).appendingPathExtension(type.fileExtension)
            try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
            if type == .psd {
                _ = try PSDExport.write(d, renderer: renderer, to: url)
            } else {
                var img = renderer.picture(d, scale: 1)
                if type == .jpeg { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
                guard let cg = InkFiles.picture(d, renderer: renderer, format: type.imageFormat ?? .png) ?? renderer.cgImage(img, colorSpace: d.canvas.lookSpace) else {
                    throw DocumentError.unreadable(url, "the artboard couldn't be rendered")
                }
                let meta: [CFString: Any] = [kCGImagePropertyDPIWidth: d.canvas.ppi, kCGImagePropertyDPIHeight: d.canvas.ppi]
                try ImageWriter.encode(cg, format: type.imageFormat ?? .png, quality: quality, metadata: meta).write(to: url, options: .atomic)
            }
            out.append(url)
        }
        return out
    }
}
