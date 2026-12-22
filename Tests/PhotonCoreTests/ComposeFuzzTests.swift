import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Random sequences of operations on random documents: groups, clipping, masks, links, artboards,
/// smart objects, locks and layers off the canvas, all at once. After every step the document must
/// be sound and show the same picture as a freshly opened one, and undo must give the last picture
/// back; at the end it saves, reopens and exports. Seeded: a failure prints its seed and the
/// shortest list of steps that still fails, and `PHOTON_FUZZ=first-last` runs a range of seeds.
struct ComposeFuzzTests {
    struct Dice: RandomNumberGenerator {
        var s: UInt64
        init(_ seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s &* 0x2545_F491_4F6C_DD1D }
        mutating func number(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &self) }
        mutating func pick<T>(_ a: [T]) -> T { a[Int.random(in: 0..<a.count, using: &self)] }
        mutating func chance(_ p: Double) -> Bool { number(0...1) < p }
    }

    typealias Step = (inout PhotonDocument, UUID, inout Dice, DocumentRenderer, ComposeZoo) throws -> Void

    static func random(_ d: inout Dice) -> CGRect {
        CGRect(x: d.number(-20...60), y: d.number(-20...40), width: d.number(1...70), height: d.number(1...50))
    }

    private static let steps: [(String, Step)] = {
        var all: [(String, Step)] = []
        for op in ComposeOperationTests.every { all.append((op.0, { d, id, _, r, _ in try op.1(&d, id, r) })) }
        func add(_ name: String, _ s: @escaping Step) { all.append((name, s)) }
        add("move") { d, id, k, _, _ in d.transformLayers(d.movableLayers(for: [id]), by: CGAffineTransform(translationX: k.number(-90...90), y: k.number(-60...60))) }
        add("scale and turn") { d, id, k, _, _ in
            let s = k.pick([0.02, 0.5, 1.7, -1, 3]), a = k.number(-3...3)
            d.transformLayers(d.movableLayers(for: [id]), by: CGAffineTransform(translationX: 30, y: 20).rotated(by: a).scaledBy(x: s, y: s).translatedBy(x: -30, y: -20))
        }
        add("distort") { d, id, k, _, _ in
            guard let l = d.layer(id), l.content.transform != nil, !l.isBackground, l.locks.canMove else { return }
            let q = (0..<8).map { _ in k.number(-9...9) }
            d.update(id) { $0.content.transform?.distortion = LayerTransform.validDistortion(q) }
        }
        add("warp") { d, id, k, _, _ in
            guard let l = d.layer(id), l.content.transform != nil, !l.isBackground else { return }
            let w = LayerWarp(style: k.pick([.arc, .flag, .fish, .bulge, .twist]), bend: k.number(-90...90))
            d.update(id) { $0.content.setWarp(w) }
        }
        add("crop anywhere") { d, _, k, _, _ in d = DocumentOps.crop(d, to: ComposeFuzzTests.random(&k), angle: k.chance(0.3) ? k.number(-40...40) : 0) }
        add("canvas size") { d, _, k, _, _ in d = DocumentOps.resizeCanvas(d, width: Int(k.number(1...120)), height: Int(k.number(1...90)), anchor: k.pick(CanvasAnchor.allCases)) }
        add("image size") { d, _, k, _, _ in d = DocumentOps.resizeImage(d, width: Int(k.number(20...110)), height: Int(k.number(20...90))) }
        add("group with another") { d, id, k, _, _ in DocumentLayerOps.group([id, k.pick(d.allLayers).id], in: &d) }
        add("move into a group") { d, id, k, _, _ in
            guard let g = d.allLayers.filter({ $0.isGroup }).randomElement(using: &k) else { return }
            DocumentLayerOps.move([id], into: g.id, at: Int(k.number(0...3)), in: &d)
        }
        add("move to the top level") { d, id, k, _, _ in DocumentLayerOps.move([id], into: nil, at: Int(k.number(0...6)), in: &d) }
        add("ungroup") { d, id, _, _, _ in DocumentLayerOps.ungroup([id], in: &d) }
        add("merge two") { d, id, k, r, _ in try DocumentLayerOps.merge([id, k.pick(d.allLayers).id], in: &d, renderer: r) }
        add("smart object of two") { d, id, k, r, _ in try LinkedAssets.convertToSmartObject([id, k.pick(d.allLayers).id], in: &d, package: r.package) }
        add("link with another") { d, id, k, _, _ in d.link([id, k.pick(d.allLayers).id]) }
        add("raster mask") { d, id, k, _, z in
            guard d.layer(id)?.isBackground == false else { return }
            let m = try z.rasterMask(36, 24), on = k.chance(0.5)
            d.update(id) { $0.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: m))]), linked: on) }
        }
        add("mask link") { d, id, k, r, _ in
            guard var l = d.layer(id), let m = l.mask else { return }
            try DocumentMaskOps.setMaskLinked(!m.linked, layer: &l, in: d, package: r.package)
            d.update(id) { $0 = l }
        }
        add("mask to another layer") { d, id, k, r, _ in try DocumentMasks.transfer(from: id, to: k.pick(d.allLayers).id, copy: k.chance(0.5), in: &d, package: r.package) }
        add("vector mask") { d, id, k, _, _ in
            guard let l = d.layer(id), !l.isBackground else { return }
            let vm = PathEditing.vectorMask(canvasPath: .ellipse(in: ComposeFuzzTests.random(&k)), for: l, in: d)
            d.update(id) { $0.vectorMask = vm }
        }
        add("style") { d, id, k, _, _ in let s = k.pick(LayerStyleKind.allCases).defaultStyle; d.update(id) { if !$0.isBackground { $0.styles.append(s) } } }
        add("filter") { d, id, k, _, _ in
            guard d.layer(id)?.canHaveSmartFilters == true else { return }
            let f = SmartFilter(k.pick([.gaussianBlur, .unsharpMask, .offset, .twirl, .mosaic]))
            d.update(id) { $0.filters.append(f); if $0.filterMask == nil { $0.filterMask = LayerMask(Mask(base: 1)) } }
        }
        add("blend") { d, id, k, _, _ in let b = k.pick(BlendMode.allCases.filter { $0 != .dissolve }), o = k.number(0...1); d.update(id) { if !$0.isBackground { $0.blend = b; $0.opacity = o; $0.fill = 1 - o / 2 } } }
        add("clip") { d, id, _, _, _ in if DocumentLayerOps.canToggleClipping([id], in: d) { DocumentLayerOps.toggleClipping([id], active: id, in: &d) } }
        add("arrange") { d, id, k, _, _ in DocumentLayerOps.arrange([id], k.pick([.forward, .backward, .front, .back]), in: &d) }
        add("duplicate somewhere") { d, id, k, _, _ in DocumentLayerOps.duplicate([id], into: nil, at: Int(k.number(0...5)), in: &d) }
        add("lock") { d, id, k, _, _ in let w = Int(k.number(0...3.9)); d.update(id) { switch w { case 0: $0.locks.all.toggle(); case 1: $0.locks.pixels.toggle(); case 2: $0.locks.position.toggle(); default: $0.locks.transparency.toggle() } } }
        add("new layer") { d, id, _, _, _ in DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: id, in: &d) }
        add("new adjustment") { d, id, k, _, _ in DocumentLayerOps.insertNew(DocumentLayerOps.makeAdjustmentLayer(k.pick([.invert, .curves, .hueSaturation]), in: d), active: id, in: &d) }
        add("artboard") { d, _, k, _, _ in ArtboardOps.add(ComposeFuzzTests.random(&k), background: k.pick(ArtboardBackgroundKind.allCases), to: &d) }
        add("artboard from group") { d, id, _, _, _ in ArtboardOps.fromGroup(id, in: &d) }
        add("artboard beside") { d, id, k, _, _ in if d.canvas.width < 400 { ArtboardOps.addAdjacent(to: id, side: k.pick(ArtboardOps.Side.allCases), duplicate: k.chance(0.5), in: &d) } }
        add("rasterize something") { d, id, k, r, _ in try LayerRasterize.run(k.pick(LayerRasterize.Kind.allCases), id, in: &d, renderer: r) }
        add("trim") { d, _, _, r, _ in if let t = DocumentOps.trimRect(d, renderer: r) { d = DocumentOps.crop(d, to: t) } }
        add("bits") { d, _, k, r, _ in try DocumentMode.setBitDepth(&d, to: k.pick([8, 16]), package: r.package) }
        add("profile") { d, _, k, r, _ in
            let p = k.pick(DocColorSpace.allCases)
            if k.chance(0.5) { try DocumentColorProfile.assign(&d, to: p, package: r.package) } else { try DocumentColorProfile.convert(&d, to: p, renderer: r) }
        }
        return all
    }()

    // MARK: One run

    /// A document picked from the zoo's parts.
    static func start(_ z: ComposeZoo, _ k: inout Dice) throws -> PhotonDocument {
        let cases = try z.kinds() + z.trees() + z.masks() + z.adjustments() + z.styles().prefix(6) + z.filters().prefix(6)
        var d = k.pick(cases).doc
        for _ in 0..<Int(k.number(1...4)) {
            let more = k.pick(cases).doc.layers.dropFirst().map(DocumentLayerOps.freshCopy).filter { !$0.isBackground && !$0.isArtboard }
            d.layers += more
        }
        DocumentLayerOps.normalizeClipping(in: &d)
        d.pruneLinks()
        return d
    }

    /// What's wrong with a document's structure, if anything.
    static func unsound(_ d: PhotonDocument, _ p: DocumentPackage) -> String? {
        let all = d.allLayers
        if Set(all.map(\.id)).count != all.count { return "two layers share an id" }
        if d.canvas.width < 1 || d.canvas.height < 1 { return "no canvas" }
        func lists(_ ls: [DocLayer], top: Bool) -> String? {
            for (i, l) in ls.enumerated() {
                if l.clipped, i == 0 || ls[i - 1].isBackground { return "“\(l.name)” is clipped to nothing" }
                if l.isBackground, !top || i != 0 { return "a Background that isn't at the bottom" }
                if l.isArtboard, !top { return "an artboard inside a group" }
                if let e = lists(l.children, top: false) { return e }
            }
            return nil
        }
        if let e = lists(d.layers, top: true) { return e }
        for l in all {
            if let g = l.link, all.filter({ $0.link == g }).count < 2 { return "“\(l.name)” is linked to nothing" }
            if let t = l.content.transform, ![t.x, t.y, t.scaleX, t.scaleY, t.rotation].allSatisfy(\.isFinite) { return "“\(l.name)” is placed at \(t)" }
        }
        for f in d.referencedFiles where !f.hasPrefix("/") {
            if !FileManager.default.fileExists(atPath: p.assetURL(f).path), !FileManager.default.fileExists(atPath: p.maskURL(f).path) { return "\(f) is missing" }
        }
        do {
            let back = try JSONDecoder().decode(PhotonDocument.self, from: DocumentPackage.encode(d))
            if back != d { return "doesn't read back the same" }
        } catch { return "can't be saved: \(error)" }
        return nil
    }

    /// The worst difference between two renders of `d`, but for two things a render can't promise:
    /// - under 1% of the pixels where a small difference is made a big one: after Threshold, Posterize
    ///   or Darker Color, where a quarter of a level below decides the side (measured: 1 to 13
    ///   pixels), and in a Color Range or Luminance mask on a turned layer, which reads slightly other
    ///   values along steep edges when what is below comes from the cache (1 to 24 pixels);
    /// - the canvas's outermost pixels: Core Image sometimes reads an enlarged picture that runs past
    ///   the canvas differently there while other documents render at the same time.
    static func apart(_ a: [Float], _ b: [Float], _ d: PhotonDocument) -> Double {
        let w = d.canvas.width, h = d.canvas.height
        guard a.count == b.count, a.count == w * h * 4 else { return .infinity }
        var off = 0, worst: Float = 0
        for y in 0..<h where h < 3 || (y > 0 && y < h - 1) {
            for x in 0..<w where w < 3 || (x > 0 && x < w - 1) {
                let i = (y * w + x) * 4
                let m = (0..<4).map { abs(a[i + $0] - b[i + $0]) }.max()!
                if m * 255 > 1.5 { off += 1 }
                worst = max(worst, m)
            }
        }
        let jumps = d.allLayers.contains { l in
            if [.darkerColor, .lighterColor, .hardMix].contains(l.blend) { return true }
            if case .adjustment(let k) = l.content { switch k { case .threshold, .posterize: return true; default: break } }
            return l.mask?.mask.items.contains { switch $0.shape { case .colorRange, .luminance: true; default: false } } ?? false
        }
        return jumps && off <= max(4, w * h / 100) ? 0 : Double(worst) * 255
    }

    /// Runs `seed`'s sequence (steps in `skip` left out); what went wrong, and the steps run.
    static func run(_ seed: UInt64, count: Int, skip: Set<Int> = []) throws -> (failure: String, at: Int, names: [String])? {
        var k = Dice(seed)
        let zoo = try ComposeZoo(k.pick(ComposeZoo.formats))
        defer { try? FileManager.default.removeItem(at: zoo.package.directory.deletingLastPathComponent()) }
        var d = try start(zoo, &k)
        let shared = DocumentRenderer(package: zoo.package)
        func shown(_ d: PhotonDocument, _ r: DocumentRenderer) -> [Float] { ZooPixels.shown(d, r) }
        var picture = shown(d, shared)
        var names: [String] = []
        func fail(_ s: String, _ i: Int) -> (String, Int, [String]) { (s, i, names) }
        if let e = unsound(d, zoo.package) { return fail("the start: " + e, -1) }
        for i in 0..<count {
            var dice = Dice(seed &* 1000 &+ UInt64(i) &+ 7)
            let (name, step) = dice.pick(steps)
            let target = Int(dice.number(0...0.9999) * Double(max(d.allLayers.count, 1)))
            if skip.contains(i) { continue }
            guard d.allLayers.indices.contains(target) else { return fail("no layers left", i) }
            let l = d.allLayers[target]
            names.append("\(name) on “\(l.name)”")
            var after = d
            do { try step(&after, l.id, &dice, shared, zoo) } catch { return fail("threw \(error.localizedDescription)", i) }
            if after == d { continue }
            if let e = unsound(after, zoo.package) { return fail(e, i) }
            if after.canvas.width * after.canvas.height > 1_000_000 { return nil }
            let now = shown(after, shared)
            if now.contains(where: { !$0.isFinite }) { return fail("pixels that aren't numbers", i) }
            let w = apart(now, shown(after, DocumentRenderer(package: zoo.package)), after)
            if w > 1.5 { return fail("shows \(w) from what a new window shows", i) }
            let u = apart(shown(d, shared), picture, d)
            if u > 1.5 { return fail("undo is \(u) off", i) }
            d = after; picture = now
        }
        let url = zoo.package.directory.deletingLastPathComponent().appendingPathComponent("Fuzz.photon")
        _ = try zoo.package.saveAs(to: url, d)
        let saved = DocumentPackage(directory: url)
        let s = apart(picture, shown(try saved.read(), DocumentRenderer(package: saved)), d)
        if s > 1.5 { return fail("saved and reopened: \(s) off", count) }
        do {
            let (data, _) = try PSDExport.data(d, renderer: shared)
            let back = try PSDImport.read(data: data, into: zoo.package).document
            if back.canvas != d.canvas { return fail("PSD: the canvas is \(back.canvas)", count) }
        } catch { return fail("PSD: \(error.localizedDescription)", count) }
        return nil
    }

    static var seeds: [UInt64] {
        if let r = ProcessInfo.processInfo.environment["PHOTON_FUZZ"]?.split(separator: "-").compactMap({ UInt64($0) }), let a = r.first { return Array(a...(r.last ?? a)) }
        return Array(1...8)
    }

    @Test(arguments: ComposeFuzzTests.seeds)
    func randomSequencesKeepTheDocumentSound(_ seed: UInt64) throws {
        let count = 12
        guard let f = try Self.run(seed, count: count) else { return }
        // leave out every step the failure doesn't need
        var skip = Set((0..<count).filter { $0 > f.at && f.at >= 0 && f.at < count })
        var short = f
        for i in (0..<count).reversed() where !skip.contains(i) && i != f.at {
            if let g = try Self.run(seed, count: count, skip: skip.union([i])), g.failure.prefix(12) == f.failure.prefix(12) { skip.insert(i); short = g }
        }
        Issue.record("▸ seed \(seed): \(short.failure)\n   after: \(short.names.joined(separator: ", then "))")
    }
}
