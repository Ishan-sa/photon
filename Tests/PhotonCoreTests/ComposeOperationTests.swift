import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Compose's document operations against everything a document can hold (ComposeZoo): undo and
/// redo give the same picture, what an operation makes can be saved, and operations that must keep
/// the look (rasterize, merge, link, convert…) or only move pixels (crop, rotate…) do just that.
struct ComposeOperationTests {
    typealias Op = (inout PhotonDocument, UUID, DocumentRenderer) throws -> Void

    /// `PHOTON_ALL_CASES=1` tries every operation on every document (minutes); without it each
    /// document gets one in four, a different quarter from its neighbours, so all of them still run.
    static let allCases = ProcessInfo.processInfo.environment["PHOTON_ALL_CASES"] != nil
    static func due(_ op: Int, _ document: Int) -> Bool { allCases || (op + document) % 4 == 0 }

    static let every: [(String, Op)] = keepTheLook.map { ($0.0, $0.1) } + geometry.map { ($0.0, $0.1) } + others

    /// Operations that must leave the picture as it was (within `tolerance`, 0…255 worst pixel).
    static let keepTheLook: [(String, Op, Double)] = [
        ("16 bits", { d, _, r in try DocumentMode.setBitDepth(&d, to: 16, package: r.package) }, 3),
        ("8 bits", { d, _, r in try DocumentMode.setBitDepth(&d, to: 8, package: r.package) }, 8),
        ("rasterize layer", { d, id, r in try LayerRasterize.run(.layer, id, in: &d, renderer: r) }, 4),
        ("rasterize vector mask", { d, id, r in try LayerRasterize.run(.vectorMask, id, in: &d, renderer: r) }, 70),       // edges by a pixel
        ("rasterize shape", { d, id, r in try ShapeGeometry.rasterize(id, in: &d, renderer: r) }, 4),
        ("unlink then link the mask", { d, id, r in
            for on in [false, true] {
                guard var l = d.layer(id), l.mask != nil else { return }
                try DocumentMaskOps.setMaskLinked(on, layer: &l, in: d, package: r.package)
                d.update(id) { $0 = l }
            }
        }, 60),
        ("group", { d, id, _ in DocumentLayerOps.group([id], in: &d) }, 0.3),
        ("group then ungroup", { d, id, _ in
            if let g = DocumentLayerOps.group([id], in: &d) { DocumentLayerOps.ungroup([g], in: &d) }
        }, 0.05),
        ("stamp visible", { d, id, r in try DocumentLayerOps.stampVisible(active: d.layers.last?.id, in: &d, renderer: r) }, 3),
        ("flatten", { d, _, r in try DocumentLayerOps.flatten(in: &d, renderer: r) }, 3),
        ("label, lock, rename, link", { d, id, _ in
            d.update(id) { $0.colorLabel = .red; $0.locks.pixels = true; $0.name = "New name" }
            d.link(d.layers.map(\.id))
        }, 0),
    ]

    /// Operations that only move pixels: how a point of the new canvas maps back to the old one.
    static let geometry: [(String, Op, (CGPoint, CGSize) -> CGPoint)] = [
        ("crop", { d, _, _ in d = DocumentOps.crop(d, to: CGRect(x: 7, y: 5, width: 50, height: 36)) }, { p, _ in CGPoint(x: p.x + 7, y: p.y + 5) }),
        ("bigger canvas", { d, _, _ in d = DocumentOps.resizeCanvas(d, width: d.canvas.width + 20, height: d.canvas.height + 12, anchor: .bottomRight) },
         { p, _ in CGPoint(x: p.x - 20, y: p.y - 12) }),
        ("rotate 90° clockwise", { d, _, _ in d = DocumentOps.rotateCanvas(d, quarterTurns: 1) }, { p, s in CGPoint(x: p.y, y: s.height - 1 - p.x) }),
        ("rotate 180°", { d, _, _ in d = DocumentOps.rotateCanvas(d, quarterTurns: 2) }, { p, s in CGPoint(x: s.width - 1 - p.x, y: s.height - 1 - p.y) }),
        ("flip horizontal", { d, _, _ in d = DocumentOps.rotateCanvas(d, quarterTurns: 0, flipHorizontal: true) }, { p, s in CGPoint(x: s.width - 1 - p.x, y: p.y) }),
        ("flip vertical", { d, _, _ in d = DocumentOps.rotateCanvas(d, quarterTurns: 0, flipVertical: true) }, { p, s in CGPoint(x: p.x, y: s.height - 1 - p.y) }),
    ]

    static var selection: Mask { Mask(base: 0, items: [MaskItem(.add, .path(.ellipse(in: CGRect(x: 0.2, y: 0.15, width: 0.5, height: 0.6))))]) }

    static let others: [(String, Op)] = [
        ("convert to ProPhoto", { d, _, r in try DocumentColorProfile.convert(&d, to: .proPhotoRGB, renderer: DocumentRenderer(package: r.package)) }),
        ("assign Adobe RGB", { d, _, r in try DocumentColorProfile.assign(&d, to: .adobeRGB, package: r.package) }),
        ("assign, then convert back", { d, _, r in
            let was = d.canvas.colorSpace
            try DocumentColorProfile.assign(&d, to: .adobeRGB, package: r.package)
            try DocumentColorProfile.convert(&d, to: was, renderer: DocumentRenderer(package: r.package))
        }),
        ("convert, absolute", { d, _, r in
            try DocumentColorProfile.convert(&d, to: d.canvas.colorSpace == .sRGB ? .proPhotoRGB : .sRGB, intent: .absoluteColorimetric, renderer: DocumentRenderer(package: r.package))
        }),
        ("rotated crop", { d, _, _ in d = DocumentOps.crop(d, to: CGRect(x: 10, y: 8, width: 44, height: 30), angle: 17) }),
        ("image size, uneven", { d, _, _ in d = DocumentOps.resizeImage(d, width: d.canvas.width * 3 / 2, height: d.canvas.height) }),
        ("reveal all", { d, _, _ in d = DocumentOps.revealAll(d) }),
        ("rasterize style", { d, id, r in try LayerRasterize.run(.layerStyle, id, in: &d, renderer: r) }),
        ("rasterize all", { d, id, r in try LayerRasterize.run(.allLayers, id, in: &d, renderer: r) }),
        ("apply mask", { d, id, r in _ = try? DocumentMaskOps.apply(id, in: &d, renderer: r) }),
        ("apply mask (panel)", { d, id, r in _ = try DocumentMasks.apply(id, in: &d, renderer: r) }),
        ("smart object", { d, id, r in try LinkedAssets.convertToSmartObject([id], in: &d, package: r.package) }),
        ("merge down", { d, id, r in try DocumentLayerOps.merge([id], in: &d, renderer: r) }),
        ("merge visible", { d, _, r in try DocumentLayerOps.mergeVisible(in: &d, renderer: r) }),
        ("duplicate, move back", { d, id, _ in
            let c = DocumentLayerOps.duplicate([id], in: &d)
            DocumentLayerOps.arrange(c, .back, in: &d)
        }),
        ("delete", { d, id, _ in DocumentLayerOps.delete([id], in: &d) }),
        ("clip", { d, id, _ in DocumentLayerOps.toggleClipping([id], in: &d) }),
        ("artboard from layers", { d, id, _ in ArtboardOps.fromLayers([id], in: &d) }),
        ("delete the selected area", { d, id, r in try DocumentSelection.clear(ComposeOperationTests.selection, layer: id, in: &d, package: r.package) }),
        ("layer via cut", { d, id, r in try DocumentSelection.layerVia(cut: true, layer: id, selection: ComposeOperationTests.selection, in: &d, package: r.package) }),
        ("fill the selection", { d, id, r in
            try DocumentSelection.paintFill(ComposeOperationTests.selection, color: RGB(0.2, 0.9, 0.4), opacity: 0.5, layer: id, in: &d, package: r.package)
        }),
        ("move selected pixels", { d, id, r in
            guard let l = d.layer(id), DocumentPixelMove.target(l) == .pixels else { return }
            let lift = try DocumentPixelMove.lift(id, selection: ComposeOperationTests.selection, rest: .cut, in: d, renderer: r, package: r.package)
            if let f = DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: 9, y: -4), in: &d, package: r.package) {
                try DocumentPixelMove.drop(f, onto: id, in: &d, renderer: r, package: r.package)
            }
        }),
        ("hide", { d, id, _ in d.update(id) { $0.visible.toggle() } }),
        ("opacity", { d, id, _ in d.update(id) { $0.opacity = 0.4 } }),
        ("global light", { d, _, _ in d.globalLightAngle = -70; d.globalLightAltitude = 20 }),
        ("paint", { d, id, r in
            guard let l = d.layer(id), case .paint = l.content else { return }
            let s = PaintOps.stroke([CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 30)], layer: l, in: d, color: RGB(0.9, 0.1, 0.5), diameter: 9, hardness: 0.5,
                                    opacity: 0.8, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil)
            PaintOps.append(.stroke(s), to: id, in: &d)
        }),
    ]

    /// Failures of one check, gathered so one run shows them all.
    static func report(_ failures: [String], _ what: String) {
        #expect(failures.isEmpty, "\(failures.count) \(what):\n\(failures.prefix(60).joined(separator: "\n"))")
    }

    // MARK: Undo and redo

    /// The app's undo puts the earlier document back; the renderer it shares, the package's files
    /// and the caches must then give the earlier picture, and redo the later one.
    @Test(arguments: [ComposeZoo.formats[0], ComposeZoo.formats[3]])
    func undoAndRedoGiveTheSamePictures(_ format: DocPixelFormat) throws {
        let zoo = try ComposeZoo(format)
        var bad: [String] = []
        let apart = ComposeFuzzTests.apart         // but for jumps (see there)
        for (n, c) in try (zoo.kinds() + zoo.trees() + zoo.masks().prefix(16) + zoo.filters().prefix(3) + zoo.styles().prefix(4)).enumerated() {
            let original = ZooPixels.shown(c.doc, DocumentRenderer(package: zoo.package))
            let shared = DocumentRenderer(package: zoo.package)
            _ = ZooPixels.shown(c.doc, shared)
            for (i, (name, op)) in Self.every.enumerated() where Self.due(i, n + format.bits / 8) {
                var after = c.doc
                do { try op(&after, c.layer, shared) } catch { bad.append("\(c.name) ▸ \(name): threw \(error.localizedDescription)"); continue }
                let applied = ZooPixels.shown(after, shared)
                let fresh = ZooPixels.shown(after, DocumentRenderer(package: zoo.package))
                let a = apart(applied, fresh, after)
                if a > 1 { bad.append("\(c.name) ▸ \(name): shown \(a) from what a new window shows") }
                let u = apart(ZooPixels.shown(c.doc, shared), original, c.doc)
                if u > 1 { bad.append("\(c.name) ▸ \(name): undo is \(u) from the original") }
                let e = apart(ZooPixels.shown(after, shared), fresh, after)
                if e > 1 { bad.append("\(c.name) ▸ \(name): redo is \(e) from the applied state") }
                do {
                    let data = try DocumentPackage.encode(after)
                    if try JSONDecoder().decode(PhotonDocument.self, from: data) != after { bad.append("\(c.name) ▸ \(name): doesn't read back the same") }
                } catch { bad.append("\(c.name) ▸ \(name): can't be saved: \(error.localizedDescription)") }
            }
        }
        Self.report(bad, "undo/redo failures at \(format.space)/\(format.bits)")
    }

    // MARK: The look

    @Test(arguments: [ComposeZoo.formats[0], ComposeZoo.formats[1], ComposeZoo.formats[3]])
    func operationsThatMustKeepTheLookDo(_ format: DocPixelFormat) throws {
        let zoo = try ComposeZoo(format)
        var bad: [String] = []
        for (n, c) in try zoo.all().enumerated() {
            let before = ZooPixels.shown(c.doc, DocumentRenderer(package: zoo.package))
            let opaque = ZooPixels.isOpaque(before)
            for (i, (name, op, tolerance)) in Self.keepTheLook.enumerated() where Self.due(i, n + format.bits / 8) {
                // these put a picture under or over itself: the same only where it is opaque
                if !opaque, name == "stamp visible" || name == "flatten" { continue }
                // a dissolve's and a noise's grain moves with the pixels; not what these check
                if c.name.contains("dissolve") || c.name == "filter add-noise" { continue }
                // these jump at a threshold, so a value rounded to 8 bits may land on its other side
                if name == "8 bits", ["darkerColor", "lighterColor", "hardMix", "vividLight", "pinLight", "blend if", "clipping set"].contains(where: c.name.contains) { continue }
                // a developed photo's values past white are cut when its pixels are baked
                if name == "rasterize layer", c.name.contains("developed") { continue }
                var after = c.doc
                let r = DocumentRenderer(package: zoo.package)
                do { try op(&after, c.layer, r) } catch { bad.append("\(c.name) ▸ \(name): threw \(error.localizedDescription)"); continue }
                if after == c.doc { continue }
                let px = ZooPixels.shown(after, DocumentRenderer(package: zoo.package))
                let w = ZooPixels.worst(px, before), m = ZooPixels.mean(px, before)
                // Mezzotint's vivid dots are far outside sRGB in ProPhoto: half floats round their nearly black
                // channel by up to 4 of 255 (measured over 200 patterns)
                var most = c.name == "filter mezzotint" && format.space == .proPhotoRGB ? max(tolerance, 5) : tolerance
                // type's edges mix at gamma 1.45 as in Photoshop, pixels' as they are: half cover on white is 36 levels apart
                let edges = name == "rasterize layer" && c.name.contains("type")
                if edges { most = 40 }
                if w > most || m > (edges ? 1.5 : max(tolerance / 8, 0.35)) {
                    bad.append("\(c.name) ▸ \(name): worst \(String(format: "%.1f", w)), mean \(String(format: "%.2f", m))")
                }
            }
        }
        Self.report(bad, "changed looks at \(format.space)/\(format.bits)")
    }

    // MARK: Geometry

    /// Crop, Canvas Size and Rotate move the pixels and nothing else, whatever the layers are.
    @Test func canvasChangesOnlyMovePixels() throws {
        let zoo = try ComposeZoo(ComposeZoo.formats[0])
        var bad: [String] = []
        // these depend on the canvas by design: gradients and patterns span it, filters and light have a direction
        let spans = ["gradient", "filter", "dissolve", "style", "stroked shape"]
        for c in try zoo.all() where !spans.contains(where: { c.name.contains($0) }) {
            // the backdrop gradient spans the canvas too: a flat one instead
            var doc = c.doc
            if let i = doc.layers.firstIndex(where: { $0.name == "Backdrop" }) { doc.layers[i].content = .fill(FillContent(.solid(RGB(0.7, 0.75, 0.6)))) }
            let r = DocumentRenderer(package: zoo.package)
            let before = ZooPixels.floats(doc, r)
            let old = doc.size, W = doc.canvas.width, H = doc.canvas.height
            for (name, op, back) in Self.geometry {
                // a pattern fill's tiles don't turn with the canvas
                if c.name.contains("pattern"), name.contains("rotate") || name.contains("flip") { continue }
                var after = doc
                try op(&after, c.layer, r)
                let px = ZooPixels.floats(after, DocumentRenderer(package: zoo.package))
                let nw = after.canvas.width, nh = after.canvas.height
                var sum = 0.0, n = 0
                for y in 0..<nh { for x in 0..<nw {
                    let p = back(CGPoint(x: x, y: y), old)
                    let ox = Int(p.x), oy = Int(p.y)
                    guard ox >= 0, oy >= 0, ox < W, oy < H else { continue }
                    for k in 0..<4 { sum += Double(abs(px[(y * nw + x) * 4 + k] - before[(oy * W + ox) * 4 + k])) }
                    n += 4
                } }
                let mean = sum / Double(max(n, 1)) * 255
                if mean > 0.8 { bad.append("\(c.name) ▸ \(name): mean \(String(format: "%.2f", mean))") }
            }
        }
        Self.report(bad, "canvas changes that didn't just move pixels")
    }
}
