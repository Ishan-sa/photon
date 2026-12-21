import AppKit
import CoreImage
import PhotonCore

/// Edit ▸ Cut / Copy / Copy Merged / Paste in Place / Paste Into, with pixels on the system
/// pasteboard. A copy is the active layer (or the visible composite) inside the selection's
/// bounds, masked by the selection, as a PNG; Photon remembers where it came from so Paste in
/// Place puts it back on the same spot. Cut hides the area through the layer's mask, as Delete does.
@MainActor enum PSClipboard {
    /// Where the last copy came from (canvas px, top-left) and the pasteboard state it wrote.
    private(set) static var origin: (rect: CGRect, changeCount: Int)?
    /// The system pasteboard (the harness swaps in a private one so it never touches the user's).
    static var pasteboard: NSPasteboard = .general

    static var hasImage: Bool {
        let pb = pasteboard
        return pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil || NSImage.canInit(with: pb)
    }

    /// The pixels a copy takes (nil: nothing to copy), and their bounds on the canvas.
    static func image(_ doc: DocumentModel, merged: Bool) -> (CGImage, CGRect)? {
        let c = doc.document.canvas
        let size = doc.document.size
        let canvasRect = CGRect(origin: .zero, size: size)
        let sel = doc.selection
        let bounds = (sel.flatMap { DocumentSelection.bounds($0, canvas: size, rasters: doc.selectionRasters) } ?? canvasRect).integral
            .intersection(canvasRect)
        guard !bounds.isEmpty else { return nil }
        var img: CIImage
        if merged {
            img = doc.renderer.render(doc.document, scale: 1)
        } else {
            guard let id = doc.activeLayerID else { return nil }
            img = doc.renderer.render(doc.document, layers: [id], scale: 1)
        }
        let ext = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        if let sel {
            let grey = DocumentSelection.image(sel, width: c.width, height: c.height, rasters: doc.selectionRasters)
            img = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: grey])
        }
        img = img.cropped(to: ext)
        // canvas top-left → Core Image's y-up
        let ci = CGRect(x: bounds.minX, y: CGFloat(c.height) - bounds.maxY, width: bounds.width, height: bounds.height)
        // a 16 Bits/Channel document copies 16-bit pixels (a 16-bit PNG on the pasteboard)
        guard let cg = DocCanvasNSView.context.createCGImage(img.cropped(to: ci), from: ci, format: c.bitDepth == 16 ? .RGBA16 : .RGBA8,
                                                             colorSpace: c.colorSpace.cgSpace)
        else { return nil }
        return (cg, bounds)
    }

    static func copy(_ doc: DocumentModel, merged: Bool) {
        guard let (cg, rect) = image(doc, merged: merged),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { NSSound.beep(); return }
        let pb = pasteboard
        pb.clearContents()
        pb.setData(png, forType: .png)
        origin = (rect, pb.changeCount)
    }

    static func cut(_ doc: DocumentModel) {
        guard doc.selection != nil else { NSSound.beep(); return }
        copy(doc, merged: false)
        doc.clearSelectedArea()
    }

    /// The pasted layer's centre: where the copy came from if the pasteboard still holds it (or
    /// `inPlace` and it fits), else the canvas centre.
    private static func center(_ doc: DocumentModel, size: CGSize, inPlace: Bool) -> CGPoint? {
        if let o = origin, o.changeCount == pasteboard.changeCount, inPlace,
           abs(o.rect.width - size.width) < 1, abs(o.rect.height - size.height) < 1 {
            return CGPoint(x: o.rect.midX, y: o.rect.midY)
        }
        return nil
    }

    /// ⇧⌘V (and the layer for ⌥⇧⌘V): a new image layer above the active one.
    @discardableResult static func paste(_ doc: DocumentModel, inPlace: Bool, label: String = "Paste", maskFromSelection: Bool = false) -> Bool {
        // copied photo files go through the place path (a file's icon is on the pasteboard too)
        if !maskFromSelection, pasteboard == NSPasteboard.general,
           (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.isEmpty == false {
            DocumentSession.shared.paste(into: doc)
            return true
        }
        guard let cg = DocumentSession.pasteboardImage(pasteboard) else {
            if !maskFromSelection { DocumentSession.shared.paste(into: doc) }   // photo files and the like
            else { NSSound.beep() }
            return false
        }
        let sel = doc.selection
        // Paste Into lands on the selection when it didn't come from this spot
        let selCenter = maskFromSelection ? sel.flatMap { DocumentSelection.bounds($0, canvas: doc.document.size, rasters: doc.selectionRasters) }
            .map { CGPoint(x: $0.midX, y: $0.midY) } : nil
        let at = center(doc, size: CGSize(width: cg.width, height: cg.height), inPlace: inPlace) ?? selCenter
        let above = doc.activeLayerID
        let pkg = doc.package
        var newID: UUID?
        var failure: Error?
        doc.change(label: label) { d in
            do {
                var l = try DocumentFactory.imageLayer(for: cg, name: d.nextLayerName(), canvas: d.canvas, into: pkg, center: at)
                if maskFromSelection, sel == nil { l.mask = LayerMask(Mask()) }
                d.insert(l, above: above.flatMap { d.layer($0) != nil ? $0 : nil })
                newID = l.id
                if maskFromSelection, let sel { _ = try DocumentSelection.maskFromSelection(sel, hide: false, layer: l.id, in: &d, package: pkg) }
            } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = "Couldn't paste: \(failure.localizedDescription)"; return false }
        guard let newID else { return false }
        doc.select([newID])
        if maskFromSelection, let sel {
            // Paste Into leaves no selection (undo brings it back with the step)
            doc.previousSelection = sel
            doc.selection = nil
            doc.targetsMask = false
        }
        return true
    }

    /// ⌥⇧⌘V: the pasteboard as a new layer showing only inside the selection (its layer mask).
    static func pasteInto(_ doc: DocumentModel) {
        guard doc.selection != nil else { NSSound.beep(); return }
        paste(doc, inPlace: true, label: "Paste Into", maskFromSelection: true)
    }
}
