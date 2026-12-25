import CoreGraphics
import CoreImage
import Foundation

/// Image ▸ Duplicate: another document with everything this one has now, or with its layers
/// merged into one (Duplicate Merged Layers Only).
public enum DuplicateDocument {
    /// "scan" → "scan copy", then "scan copy 2", … as Photoshop names them, past the names `taken`.
    public static func name(of title: String, taken: (String) -> Bool = { _ in false }) -> String {
        var n = 1
        while true {
            let s = title + " copy" + (n > 1 ? " \(n)" : "")
            if !taken(s) { return s }
            n += 1
        }
    }

    /// Makes the copy at `url`; `package` is left as it is.
    public static func make(_ doc: PhotonDocument, in package: DocumentPackage, to url: URL, merged: Bool = false) throws -> (document: PhotonDocument, package: DocumentPackage) {
        let copy = try package.saveAs(to: url, doc)
        guard merged else { return (doc, copy) }
        var d = doc
        do {
            let renderer = DocumentRenderer(package: copy)
            if let bg = doc.layers.first, bg.isBackground, bg.visible {
                try DocumentLayerOps.flatten(in: &d, renderer: renderer)
            } else {
                d.layers = []
                d.layers = [DocumentLayerOps.bitmapLayer(asset: try DocumentLayerOps.renderAsset(doc, ids: nil, renderer: renderer), name: "Layer 1", canvas: doc.canvas)]
            }
            // they are about layers that aren't there any more
            d.comps = []; d.appliedComp = nil; d.lastState = nil; d.compLook = nil; d.animation = nil; d.video = nil
            d.pruneLinks()
            try copy.write(d, preview: nil)
        } catch {
            try? FileManager.default.removeItem(at: copy.directory)          // our own half-made copy
            throw error
        }
        copy.collectGarbage(keeping: d)
        return (d, copy)
    }
}
