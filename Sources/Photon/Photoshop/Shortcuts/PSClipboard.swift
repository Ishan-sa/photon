import AppKit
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
        if !merged, doc.targetsAlpha {                              // an alpha channel's greys
            return doc.channels.alphas.first.flatMap { DocumentChannels.copied($0, selection: doc.selection, in: doc.document, package: doc.package) }
                .map { ($0.image, $0.rect) }
        }
        if !merged, doc.activeLayerID == nil { return nil }
        return DocumentClipboard.pixels(doc.document, layer: merged ? nil : doc.activeLayerID, selection: doc.selection, renderer: doc.renderer)
            .map { x in ((merged ? nil : doc.partialColors).flatMap { DocumentChannels.only($0, of: x.image) } ?? x.image, x.rect) }
    }

    static func copy(_ doc: DocumentModel, merged: Bool) {
        guard let (cg, rect) = image(doc, merged: merged),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { NSSound.beep(); return }
        let pb = pasteboard
        pb.clearContents()
        pb.setData(png, forType: .png)
        origin = (rect, pb.changeCount)
        inks = cg.carriedInk.map { _ in (cg, doc.document.canvas.colorSpace) }
    }
    /// The last copy out of a CMYK document, with its inks (the pasteboard gets how it looks).
    private static var inks: (image: CGImage, space: DocColorSpace)?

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
        if doc.targetsAlpha, !maskFromSelection { return pasteIntoAlphas(cg, doc, inPlace: inPlace) }
        let sel = doc.selection
        // Paste Into lands on the selection when it didn't come from this spot
        let selCenter = maskFromSelection ? sel.flatMap { DocumentSelection.bounds($0, canvas: doc.document.size, rasters: doc.selectionRasters) }
            .map { CGPoint(x: $0.midX, y: $0.midY) } : nil
        let at = center(doc, size: CGSize(width: cg.width, height: cg.height), inPlace: inPlace) ?? selCenter
        let above = doc.activeLayerID
        let pkg = doc.package, channels = doc.partialColors
        var newID: UUID?
        var failure: Error?
        doc.change(label: label) { d in
            do {
                var l = try DocumentFactory.imageLayer(for: cg, name: d.nextLayerName(), canvas: d.canvas, into: pkg, center: at)
                if d.canvas.hasPlanes, let own = inks, own.space == d.canvas.colorSpace, origin?.changeCount == pasteboard.changeCount {
                    // from a CMYK document: the inks themselves, as pixels
                    let t = l.content.transform ?? .centred(in: d.canvas)
                    l.content = .paint(PaintContent(width: own.image.width, height: own.image.height, transform: t,
                                                    bitmapAssetID: try pkg.addAsset(image: own.image, format: d.canvas.pixelFormat)))
                }
                if maskFromSelection, sel == nil { l.mask = LayerMask(Mask()) }
                if let channels { l.blend(only: channels, in: d.canvas.colorSpace) }                    // pasted into Red: only Red changes
                d.insert(l, above: above.flatMap { d.layer($0) != nil ? $0 : nil })
                newID = l.id
                if maskFromSelection, let sel { _ = try DocumentSelection.maskFromSelection(sel, hide: false, layer: l.id, in: &d, package: pkg) }
            } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = "Couldn't paste: \(failure.localizedDescription)"; return false }
        guard let newID else { return false }
        let kept = doc.channels
        doc.select([newID])
        if channels != nil { doc.channels = kept }
        if maskFromSelection, let sel {
            // Paste Into leaves no selection (undo brings it back with the step)
            doc.previousSelection = sel
            doc.selection = nil
            doc.targetsMask = false
        }
        return true
    }

    /// Paste with an alpha channel selected: the picture's greys into it, inside the selection.
    private static func pasteIntoAlphas(_ cg: CGImage, _ doc: DocumentModel, inPlace: Bool) -> Bool {
        let size = CGSize(width: cg.width, height: cg.height), c = doc.document.size, pkg = doc.package, sel = doc.selection
        let mid = center(doc, size: size, inPlace: true) ?? sel.flatMap { DocumentSelection.bounds($0, canvas: c, rasters: doc.selectionRasters) }.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? CGPoint(x: c.width / 2, y: c.height / 2)
        return doc.editAlphas("Paste") {
            try DocumentChannels.paste(cg, at: CGPoint(x: mid.x - size.width / 2, y: mid.y - size.height / 2), into: $0, selection: sel, in: &$1, package: pkg)
        }
    }

    /// ⌥⇧⌘V: the pasteboard as a new layer showing only inside the selection (its layer mask).
    static func pasteInto(_ doc: DocumentModel) {
        guard doc.selection != nil else { NSSound.beep(); return }
        paste(doc, inPlace: true, label: "Paste Into", maskFromSelection: true)
    }
}
