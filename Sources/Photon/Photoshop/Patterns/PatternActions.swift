import AppKit
import PhotonCore
import SwiftUI

// Owner: patterns agent. Edit ▸ Define Pattern…, Layer ▸ New Fill Layer ▸ Pattern…, Edit ▸ Fill
// with a pattern, the Paint Bucket's Pattern source, and the Patterns library's app-wide state.

/// Patterns state shared by the panel, the dialogs, the Fill sheet and the Paint Bucket.
@MainActor @Observable final class PatternUI {
    static let shared = PatternUI()

    /// Bumped when the library changes (pickers re-read it).
    private(set) var revision = 0
    /// Paint Bucket ▸ Source: Pattern instead of the foreground colour.
    var bucketUsesPattern = false
    var bucketPattern = PatternFill(.checker)
    /// Edit ▸ Fill ▸ Pattern: the last one used.
    var fillPattern = PatternFill(.checker)
    /// The pattern selected in the Patterns panel (new pattern fill layers start with it).
    var current = PatternFill(.checker)

    /// Every pattern, built-ins first.
    var patterns: [PatternFill] { _ = revision; return PatternLibrary.shared.all }
    var defined: [PatternEntry] { _ = revision; return PatternLibrary.shared.entries }

    func libraryChanged() {
        revision += 1
        thumbs.removeAll()
        PatternTiles.invalidate()
    }

    @ObservationIgnored private var thumbs: [String: NSImage] = [:]

    /// A swatch: the tile repeated over `size` points (2× pixels), so small tiles read as a pattern.
    func thumbnail(_ p: PatternFill, assets: URL? = nil, size: CGFloat = 40) -> NSImage? {
        let key = "\(p.patternID)|\(size)"
        if let hit = thumbs[key] { return hit }
        guard let tile = PatternTiles.tile(p, assets: assets) else { return nil }
        let px = Int(size * 2)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // small tiles repeat at 1:1 (two device pixels per tile pixel would hide the pattern); big ones are shrunk
        let k = min(1, CGFloat(px) / CGFloat(max(tile.width, tile.height)) * (tile.width > px ? 1.5 : 1))
        let tw = CGFloat(tile.width) * k, th = CGFloat(tile.height) * k
        var y: CGFloat = CGFloat(px)
        while y > -th {
            var x: CGFloat = 0
            while x < CGFloat(px) { ctx.draw(tile, in: CGRect(x: x, y: y - th, width: tw, height: th)); x += tw }
            y -= th
        }
        guard let cg = ctx.makeImage() else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
        thumbs[key] = img
        return img
    }

    /// The pattern the Paint Bucket pours (embedded into `package`), or nil for the foreground colour.
    func bucketFill(into package: DocumentPackage) -> PatternFill? {
        guard bucketUsesPattern else { return nil }
        return try? PatternLibrary.shared.embed(bucketPattern, into: package)
    }

    // MARK: Library edits

    func define(name: String, image: CGImage) -> PatternFill? {
        do {
            let e = try PatternLibrary.shared.add(name: name, image: image)
            libraryChanged()
            let p = PatternFill(patternID: e.id, name: e.name)
            current = p
            return p
        } catch {
            DocumentSession.shared.alert = "Couldn't define the pattern: \(error.localizedDescription)"
            return nil
        }
    }

    func rename(_ id: String, to name: String) {
        try? PatternLibrary.shared.rename(id, to: name)
        libraryChanged()
    }

    func delete(_ id: String) {
        try? PatternLibrary.shared.remove(id)
        if current.patternID == id { current = PatternFill(.checker) }
        libraryChanged()
    }
}

extension DocumentModel {
    /// Edit ▸ Define Pattern…: the composite inside the selection's bounds (or the whole canvas).
    func definePatternImage() -> CGImage? {
        let c = document.canvas
        let canvasRect = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        let r = (selectionBounds?.integral ?? canvasRect).intersection(canvasRect)
        guard r.width >= 1, r.height >= 1 else { return nil }
        // render big canvases only as far as needed: the pattern is at most 1024 px
        let img = renderer.render(showsPattern ? PatternPreview.wrapped(document, renderer: renderer) : document, scale: 1)
        let part = CGRect(x: r.minX, y: CGFloat(c.height) - r.maxY, width: r.width, height: r.height)
        if c.hasPlanes { return DocumentPixels.cgImage(img.keepingInk { $0.cropped(to: part) }, c.pixelFormat) }     // with its inks
        let ci = img.cropped(to: part)
        return renderer.cgImage(ci, colorSpace: c.colorSpace)
    }

    /// Layer ▸ New Fill Layer ▸ Pattern…: a pattern fill layer (with a white mask) above the active layer.
    @discardableResult
    func newPatternFillLayer(_ p: PatternFill, label: String = "New Pattern Fill Layer") -> UUID? {
        let embedded: PatternFill
        do { embedded = try PatternLibrary.shared.embed(p, into: package) } catch {
            DocumentSession.shared.alert = "Couldn't use “\(p.name)”: \(error.localizedDescription)"
            return nil
        }
        var newID: UUID?
        change(label: label) { d in
            var l = DocLayer(.fill(FillContent(.pattern(embedded))), name: DocumentLayerOps.numberedName("Pattern Fill", in: d))
            l.mask = LayerMask(Mask())
            newID = DocumentLayerOps.insertNew(l, active: activeLayerID, in: &d)
        }
        if let newID { selectedLayerIDs = [newID]; targetsMask = true }
        return newID
    }

    /// Changes a pattern fill layer's pattern settings (embedding a newly chosen pattern).
    func setPattern(_ id: UUID, _ p: PatternFill, label: String = "Modify Pattern Fill Layer", live: Bool = false) {
        guard let embedded = try? PatternLibrary.shared.embed(p, into: package) else { NSSound.beep(); return }
        let body: (inout PhotonDocument) -> Void = { d in d.update(id) { $0.content = .fill(FillContent(.pattern(embedded))) } }
        if live { self.live(body) } else { coalescedChange(label, body) }
    }

    /// Edit ▸ Fill ▸ Pattern (⇧F5): the pattern into the selection (or the whole layer) on the
    /// active pixel layer, or a new one above a layer that isn't paintable.
    func fillSelection(pattern p: PatternFill, opacity: Double = 1, preserveTransparency: Bool = false, how: FillMode = .normal) {
        if !targetsAlpha, let l = activeLayer, let why = l.locks.all ? "“\(l.name)” is locked." : Self.fillRefusal(l, label: "Fill") {
            DocumentSession.shared.alert = why; return
        }
        guard let embedded = try? PatternLibrary.shared.embed(p, into: package) else { NSSound.beep(); return }
        if targetsAlpha { fillAlphas(.black, pattern: embedded, opacity: opacity, mode: how.blend); PatternUI.shared.fillPattern = p; return }
        let sel = selection ?? DocumentSelection.all
        if let l = activeLayer, paintsMask(l) {
            fillMask(l, "Fill", .black, pattern: embedded, opacity: opacity, mode: how.blend, area: sel)
            PatternUI.shared.fillPattern = p
            return
        }
        let active = activeLayerID, channels = partialColors
        let pkg = package
        var target: UUID?
        var failure: Error?
        change(label: "Fill") { d in
            do { target = try DocumentSelection.paintFill(sel, color: .black, opacity: opacity, layer: active, in: &d, package: pkg, pattern: embedded,
                                                          preserveTransparency: preserveTransparency, channels: channels, how: how) }
            catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = failure.localizedDescription; return }
        if let target, target != active { selectedLayerIDs = [target]; targetsMask = false }
        PatternUI.shared.fillPattern = p
    }
}

// MARK: - Presenting dialogs

/// Shows a SwiftUI dialog as a sheet on the main window (the patterns and smart-object dialogs
/// don't need a host in the view tree).
@MainActor enum PSDialog {
    private static var current: NSWindow? { didSet { MenuConditions.changed() } }

    @discardableResult
    static func present<V: View>(_ make: (_ close: @escaping () -> Void) -> V) -> Bool {
        guard current == nil, let host = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            NSSound.beep(); return false
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let close: () -> Void = {
            if let w = current { host.endSheet(w) }
            current = nil
        }
        w.appearance = host.effectiveAppearance
        w.contentViewController = NSHostingController(rootView: make(close).padding(20).fixedSize()
            .background(Color(nsColor: .windowBackgroundColor)))
        current = w
        host.beginSheet(w)
        return true
    }

    static var isOpen: Bool { MenuConditions.read(); return current != nil }

    /// Closes the open dialog as Cancel would (the harness).
    static func closeCurrent() {
        guard let w = current else { return }
        w.sheetParent?.endSheet(w)
        current = nil
    }
}
