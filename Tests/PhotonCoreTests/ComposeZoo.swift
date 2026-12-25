import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// One small document per thing Compose can put in a document (layer kinds, masks, styles, smart
/// filters, blending…), for the checks that must hold for all of them: undo, save and reopen, PSD.
struct ComposeZoo {
    static let formats: [DocPixelFormat] = [
        DocPixelFormat(space: .sRGB, bits: 8), DocPixelFormat(space: .sRGB, bits: 16),
        DocPixelFormat(space: .proPhotoRGB, bits: 8), DocPixelFormat(space: .proPhotoRGB, bits: 16),
        DocPixelFormat(space: .grayGamma22, bits: 8), DocPixelFormat(space: .grayGamma22, bits: 16),
    ]

    let package: DocumentPackage
    let format: DocPixelFormat
    let W = 72, H = 48

    init(_ format: DocPixelFormat) throws {
        self.format = format
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Zoo.photon", isDirectory: true))
        try package.ensureFolders()
    }

    var canvas: DocCanvas { DocCanvas(width: W, height: H, ppi: 72, colorSpace: format.space, bitDepth: format.bits) }

    /// A colour the document's profile holds and sRGB may not (a saturated green in ProPhoto).
    var vivid: RGB { DocumentPixels.compositorColor(RGB(0.15, 0.75, 0.2), from: format.space) }

    // MARK: Parts

    static func picture(_ w: Int, _ h: Int) -> CGImage {
        TestImages.cgImage(w, h) { x, y in
            (UInt8(20 + 215 * x / max(w - 1, 1)), UInt8(20 + 215 * y / max(h - 1, 1)), UInt8((x / 6 + y / 6) % 2 == 0 ? 200 : 40))
        }
    }

    /// The document's own pixels: a gradient with a soft transparent edge, in its profile and depth.
    func bitmap(_ w: Int, _ h: Int, seed: Int = 0) throws -> String {
        let ctx = DocumentPixels.workingContext(w, h, format)!
        let v = vivid
        var px = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let a = Float(min(1, Double(min(x, w - 1 - x) + 1) / 5))
            let t = Double((x + seed) % w) / Double(max(w - 1, 1)), u = Double(y) / Double(max(h - 1, 1))
            px[i] = Float(v.r * t + (1 - t) * 0.9) * a; px[i + 1] = Float(v.g * t + (1 - t) * u) * a
            px[i + 2] = Float(v.b * t + (1 - t) * 0.3) * a; px[i + 3] = a
        } }
        DocumentPixels.store(px, into: ctx)
        return try package.addAsset(image: ctx.makeImage()!, format: format)
    }

    func pixels(_ w: Int = 40, _ h: Int = 28, x: Double = 36, y: Double = 24, name: String = "Pixels", seed: Int = 0) throws -> DocLayer {
        DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: x, y: y), bitmapAssetID: try bitmap(w, h, seed: seed))), name: name)
    }

    func photo(_ t: LayerTransform = LayerTransform(x: 36, y: 24, scaleX: 0.9, scaleY: 0.9, rotation: 12)) throws -> DocLayer {
        let id = try package.addAsset(image: Self.picture(48, 32), format: .asGiven)
        return DocLayer(.image(ImageContent(assetID: id, originalName: "p.png", pixelWidth: 48, pixelHeight: 32, transform: t)), name: "Photo")
    }

    func rasterMask(_ w: Int, _ h: Int) throws -> String {
        try package.addMask({
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
            c.setFillColor(gray: 0.5, alpha: 1); c.fill(CGRect(x: w / 2, y: h / 2, width: w / 4, height: h / 2))
            return c.makeImage()!
        }())
    }

    var backdrop: DocLayer {
        var l = DocLayer(.fill(FillContent(.gradient({
            var g = GradientFill(); g.stops = [GradientStop(0, RGB(0.85, 0.8, 0.6)), GradientStop(1, RGB(0.3, 0.4, 0.7))]; g.angle = 0; return g
        }()))), name: "Backdrop")
        l.mask = nil
        return l
    }

    func document(_ layers: [DocLayer]) -> PhotonDocument { PhotonDocument(canvas: canvas, layers: [backdrop] + layers) }

    static func softPath(_ r: CGRect = CGRect(x: 8, y: 6, width: 30, height: 24)) -> VectorPath { .ellipse(in: r) }

    /// A brush stroke straight on a paint layer, normalised.
    static func dab(_ pts: [(Double, Double)], _ size: Double = 0.15, hardness: Double = 0.6, opacity: Double = 1) -> BrushStroke {
        BrushStroke(points: pts.map { CurvePoint($0.0, $0.1) }, size: size, hardness: hardness, opacity: opacity)
    }

    // MARK: The zoo

    struct Case: CustomTestStringConvertible {
        var name: String
        var doc: PhotonDocument
        /// The layer the case is about.
        var layer: UUID
        var testDescription: String { name }
    }

    func one(_ name: String, _ l: DocLayer) -> Case { Case(name: name, doc: document([l]), layer: l.id) }

    func kinds() throws -> [Case] {
        var out: [Case] = []
        out.append(one("photo", try photo()))
        var dev = try photo()
        if case .image(var i) = dev.content {
            i.settings.light.exposure = 0.5; i.settings.light.contrast = 20
            var local = Layer(.exposure({ var e = ExposureAdjust(); e.exposure = 1; return e }()))
            local.mask = Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(24, 16)))])
            i.settings.layers = [local]
            i.erase = [Self.dab([(0.2, 0.2), (0.6, 0.5)])]
            dev.content = .image(i)
        }
        out.append(one("photo, developed, erased", dev))
        out.append(one("pixels", try pixels()))
        out.append(one("pixels, scaled and turned", try {
            var l = try pixels(); l.content.transform = LayerTransform(x: 30, y: 26, scaleX: 1.3, scaleY: -0.8, rotation: 33); return l
        }()))
        out.append(one("pixels, distorted", try {
            var l = try pixels(); l.content.transform?.distortion = [2, 1, -6, 4, 3, -5, -2, 0]; return l
        }()))
        out.append(one("pixels, warped", try {
            var l = try pixels(); l.content.transform?.warp = LayerWarp(style: .flag, bend: 40); return l
        }()))
        out.append(one("paint", try paint()))
        // fills
        out.append(one("solid", { var l = DocLayer(.fill(FillContent(.solid(vivid)))); l.opacity = 0.7; return l }()))
        for st in GradientStyle.allCases {
            var g = GradientFill(); g.style = st; g.angle = 30; g.stops = [GradientStop(0, vivid), GradientStop(0.4, RGB(1, 0.9, 0.1)), GradientStop(1, RGB(0, 0, 0.3))]
            g.opacityStops = [GradientOpacityStop(0, 1), GradientOpacityStop(1, 0.3)]
            out.append(one("gradient \(st.rawValue)", DocLayer(.fill(FillContent(.gradient(g))))))
        }
        out.append(one("pattern", DocLayer(.fill(FillContent(.pattern(PatternFill(.checker, scale: 60, angle: 20)))))))
        out.append(one("pattern, embedded tile", DocLayer(.fill(FillContent(.pattern(try embeddedPattern()))))))
        // type
        out.append(one("type", { () -> DocLayer in
            var r = TextRun("Ag"); r.size = 26; r.color = vivid
            return DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: 34, y: 24, rotation: 5))))
        }()))
        out.append(one("paragraph type", { () -> DocLayer in
            var r = TextRun("one two three\nfour"); r.size = 9
            var t = TextContent(runs: [r], transform: LayerTransform(x: 36, y: 24)); t.boxWidth = 50; t.boxHeight = 34
            var p = ParagraphStyle(); p.alignment = .justify; p.indentFirst = 5; p.spaceBefore = 3
            var q = p; q.alignment = .right; q.spaceAfter = 2
            t.paragraphs = [p, q]
            return DocLayer(.text(t))
        }()))
        out.append(one("warped type", { () -> DocLayer in
            var r = TextRun("Wave"); r.size = 20
            var t = TextContent(runs: [r], transform: LayerTransform(x: 36, y: 24)); t.warp = LayerWarp(style: .arc, bend: 45)
            return DocLayer(.text(t))
        }()))
        // shapes
        out.append(one("shape", DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 36, height: 22), radii: [4, 4, 4, 4]),
                                                                live: .rectangle(width: 36, height: 22, radii: [4, 4, 4, 4]),
                                                                fill: FillContent(.solid(vivid)), transform: LayerTransform(x: 35, y: 23))))))
        out.append(one("stroked shape", { () -> DocLayer in
            var s = ShapeStroke(); s.width = 4; s.color = RGB(0.8, 0.1, 0.2); s.dash = [2, 1]; s.alignment = .center
            return DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 30, height: 26)), fill: FillContent(.gradient(GradientFill())), stroke: s,
                                                transform: LayerTransform(x: 35, y: 23, rotation: 10))))
        }()))
        out.append(one("pattern shape", DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 20)),
                                                                        fill: FillContent(.pattern(try embeddedPattern())), transform: LayerTransform(x: 30, y: 20))))))
        // smart object holding a document
        var smart = document([try pixels(), DocLayer(.adjustment(.invert), name: "Inv")])
        let so = try #require(try LinkedAssets.convertToSmartObject([smart.layers[1].id, smart.layers[2].id], in: &smart, package: package))
        out.append(Case(name: "smart object", doc: smart, layer: so))
        return out
    }

    func embeddedPattern() throws -> PatternFill {
        PatternFill(patternID: "zoo-tile", name: "Zoo", assetID: try package.addAsset(image: Self.picture(12, 12), format: .asGiven), scale: 80)
    }

    /// A paint layer with every kind of item, over a bitmap.
    func paint() throws -> DocLayer {
        var p = PaintContent(width: W, height: H, transform: .centred(in: canvas), bitmapAssetID: try bitmap(W, H, seed: 9))
        var press = PaintStroke(stroke: Self.dab([(0.1, 0.8), (0.9, 0.7)], 0.12), color: RGB(0.1, 0.1, 0.9), pressures: [0.2, 1])
        press.pressureOpacity = true
        var faded = PaintStroke(stroke: Self.dab([(0.2, 0.3), (0.8, 0.3)]), color: vivid); faded.fade = PaintFade(opacity: 0.5, mode: .multiply)
        var src = PaintStroke(stroke: Self.dab([(0.5, 0.1), (0.5, 0.9)], 0.2), color: .black, sourceAssetID: try bitmap(W, H, seed: 30))
        src.stroke.opacity = 0.8
        p.items = [
            .stroke(PaintStroke(stroke: Self.dab([(0.1, 0.2), (0.7, 0.6)]), color: vivid)),
            .fill(PaintFill(color: RGB(0.9, 0.2, 0.1), area: Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.6, y: 0.5, width: 0.3, height: 0.3))))]), opacity: 0.6)),
            .fill(PaintFill(color: .black, area: Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(36, 24)))]), opacity: 0.3, pattern: try embeddedPattern())),
            .stroke(PaintStroke(stroke: Self.dab([(0.3, 0.9), (0.6, 0.2)]), color: .black, erase: true)),
            .stroke(PaintStroke(stroke: Self.dab([(0.2, 0.5), (0.9, 0.5)]), color: RGB(0.9, 0.8, 0.2), mode: .multiply)),
            .stroke(PaintStroke(stroke: Self.dab([(0.2, 0.1), (0.9, 0.9)]), color: RGB(0.2, 0.8, 0.9), behind: true)),
            .gradient(PaintGradient(gradient: GradientFill(), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0.4, y: 0.2), opacity: 0.4,
                                    area: Mask(base: 0, items: [MaskItem(.add, .path(.ellipse(in: CGRect(x: 0, y: 0, width: 0.4, height: 0.5))))]))),
            .stroke(press), .stroke(faded), .stroke(src),
        ]
        return DocLayer(.paint(p), name: "Paint")
    }

    func adjustments() throws -> [Case] {
        try Adjustment.Kind.allCases.map { k in
            var a = k.defaultAdjustment
            switch a {
            case .brightnessContrast(var x): x.brightness = 30; x.contrast = 20; a = .brightnessContrast(x)
            case .levels(var x): x.rgb.gamma = 1.4; x.red.inBlack = 20; a = .levels(x)
            case .curves(var x): x.rgb = [CurvePoint(0, 10), CurvePoint(120, 150), CurvePoint(255, 245)]; a = .curves(x)
            case .exposure(var x): x.exposure = 0.7; x.offset = 0.02; x.gamma = 1.1; a = .exposure(x)
            case .vibrance(var x): x.vibrance = 40; x.saturation = -10; a = .vibrance(x)
            case .hueSaturation(var x): x.master.hue = 40; x.ranges[0].saturation = -50; a = .hueSaturation(x)
            case .colorBalance(var x): x.midtones = [20, -10, 30]; a = .colorBalance(x)
            case .channelMixer(var x): x.red = [70, 20, 10, 5]; a = .channelMixer(x)
            case .selectiveColor(var x): x.cmyk[7] = [10, -20, 15, 5]; a = .selectiveColor(x)
            case .gradientMap(var x): x.stops = [GradientStop(0, vivid), GradientStop(1, RGB(1, 0.9, 0.7))]; a = .gradientMap(x)
            case .develop(var x): x.light.exposure = 0.4; x.light.contrast = 25; a = .develop(x)
            case .solidColor: a = .solidColor(vivid)
            case .colorLookup:
                let swap = "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n"          // red and blue change places
                a = .colorLookup(try ColorLookup.load(Data(swap.utf8), format: .cube, name: "Swap", into: package))
            case .retouch:
                let file = try package.addAsset(image: Self.picture(10, 10), format: .asGiven)
                a = .retouch(Retouch(strokes: [RetouchStroke(heal: false, stroke: Self.dab([(0.3, 0.4)], 0.2), dx: 0.3, dy: 0.1)],
                                     fills: [FillPatch(file: file, x: 0.6, y: 0.5, w: 0.2, h: 0.3, engine: "zoo")]))
            default: break
            }
            var l = DocLayer(.adjustment(a))
            l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(36, 24)))]))
            return one("adjustment \(k)", l)
        }
    }

    func masks() throws -> [Case] {
        var shapes: [(String, MaskShape)] = [
            ("stroke", .stroke(Self.dab([(0.2, 0.2), (0.8, 0.7)], 0.3))), ("linear", .linear(x1: 0.2, y1: 0.1, x2: 0.8, y2: 0.8)),
            ("radial", .radial(cx: 0.5, cy: 0.4, rx: 0.3, ry: 0.4, feather: 0.5)), ("path", .path(Self.softPath(CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.7)))),
            ("luminance", .luminance(lo: 0.3, hi: 0.8, feather: 0.1)), ("colour range", .colorRange(color: RGB(0.7, 0.6, 0.3), range: 0.9)),
        ]
        shapes.append(("raster", .raster(id: try rasterMask(40, 28))))
        var out: [Case] = []
        for (n, s) in shapes {
            for linked in [true, false] {
                var l = try pixels(); l.content.transform?.rotation = 10
                var m = LayerMask(Mask(base: 0, items: [MaskItem(.add, s)]), linked: linked)
                m.feather = n == "path" ? 2 : 0; m.mask.density = n == "linear" ? 0.7 : 1; m.mask.invert = n == "radial"
                l.mask = m
                out.append(one("mask \(n), \(linked ? "linked" : "unlinked")", l))
            }
        }
        for linked in [true, false] {
            for invert in [true, false] {
                var l = try pixels()
                var v = VectorMask(path: Self.softPath()); v.linked = linked; v.invert = invert
                if invert { v.feather = 2; v.density = 0.8 }
                l.vectorMask = v
                out.append(one("vector mask, \(linked ? "linked" : "unlinked")\(invert ? ", inverted, feathered" : "")", l))
            }
        }
        out.append(one("both masks, off", try {
            var l = try pixels()
            l.mask = LayerMask(Mask(base: 0)); l.mask?.enabled = false
            l.vectorMask = VectorMask(path: Self.softPath()); l.vectorMask?.enabled = false
            return l
        }()))
        return out
    }

    func styles() throws -> [Case] {
        var out: [Case] = []
        for k in LayerStyleKind.allCases {
            for global in [false, true] {
                var s = k.defaultStyle
                switch s {
                case .dropShadow(var x): x.useGlobalLight = global; x.distance = 6; x.color = vivid; x.contour = .gaussian; s = .dropShadow(x)
                case .innerShadow(var x): x.useGlobalLight = global; x.distance = 4; s = .innerShadow(x)
                case .bevel(var x): x.useGlobalLight = global; x.size = 4; x.textureEnabled = global; s = .bevel(x)
                case .stroke(var x): x.width = 3; if global { x.fillType = .pattern; x.pattern = try embeddedPattern() }; s = .stroke(x)
                case .patternOverlay(var x): if global { x.pattern = try embeddedPattern() }; s = .patternOverlay(x)
                case .outerGlow(var x): x.noise = global ? 0.3 : 0; s = .outerGlow(x)
                case .gradientOverlay(var x): x.gradient.stops = [GradientStop(0, vivid), GradientStop(1, .white)]; x.opacity = 0.7; s = .gradientOverlay(x)
                case .colorOverlay(var x): x.color = vivid; x.opacity = global ? 1 : 0.5; x.blend = .multiply; s = .colorOverlay(x)
                default: break
                }
                var l = try pixels(24, 18); l.styles = [s]; l.fill = global ? 0.5 : 1
                var c = one("style \(k)\(global ? ", global light / pattern" : "")", l)
                c.doc.globalLightAngle = 45; c.doc.globalLightAltitude = 50
                out.append(c)
            }
        }
        return out
    }

    func filters() throws -> [Case] {
        try SmartFilterKind.allCases.map { k in
            var f = SmartFilter(k)
            for p in k.params where p.isPixels { f[p.key] = min(max(3, p.min), p.max) }
            // the same pattern every run, so chance can't fail a check
            if k.isRandom { f.seed = 1 }
            switch k {
            case .liquify:
                var m = LiquifyMesh(width: 48, height: 32)
                m.stroke(.forwardWarp, from: CGPoint(x: 12, y: 16), to: CGPoint(x: 30, y: 16), brush: LiquifyBrush(size: 24))
                f.liquify = m
            case .puppetWarp:
                f.puppet = PuppetWarp(width: 48, height: 32, shape: .full(cols: 12, rows: 8))
                f.puppet?.pins = [PuppetPin(at: CGPoint(x: 6, y: 16)), PuppetPin(at: CGPoint(x: 24, y: 16), to: CGPoint(x: 26, y: 22)), PuppetPin(at: CGPoint(x: 42, y: 16))]
            case .perspectiveWarp:
                var w = PerspectiveWarp(width: 48, height: 32)
                w.addPlane([CGPoint(x: 8, y: 6), CGPoint(x: 26, y: 4), CGPoint(x: 26, y: 28), CGPoint(x: 8, y: 26)])
                w.move([w.planes[0].pins[1]], by: CGPoint(x: 5, y: 3))
                f.perspectiveWarp = w
            case .lensCorrection: f["distortion"] = 30; f["vignette"] = -40
            case .adaptiveWideAngle: f["focal"] = 12; f.wideAngle = WideAngle(lines: [.init(.init(0.1, 0.1), .init(0.9, 0.12), .horizontal)])
            default: break
            }
            f.opacity = 0.9
            var l = try photo()
            l.filters = [f]
            var fm = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(48, 32)))]))
            fm.linked = true
            l.filterMask = fm
            return one("filter \(k.cliName)", l)
        }
    }

    func blending() throws -> [Case] {
        var out: [Case] = []
        for b in BlendMode.allCases {
            var l = try pixels(); l.blend = b; l.fill = 0.8; l.opacity = 0.9
            out.append(one("blend \(b.rawValue)", l))
        }
        out.append(one("blend if", try {
            var l = try pixels(); var b = BlendIf(); b.gray.this = BlendIfRange(40, 90, 200, 240); b.red.underlying = BlendIfRange(0, 60, 220, 255); l.blendIf = b; return l
        }()))
        for ko in [AdvancedBlending.Knockout.shallow, .deep] {
            var a = AdvancedBlending(); a.knockout = ko; a.red = ko == .deep
            var l = try pixels(name: "KO"); l.fill = 0.3; l.advancedBlending = a
            var g = DocLayer(.group(GroupContent(children: [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.6, 0.4))))), l]))); g.opacity = 0.9
            out.append(one("knockout \(ko.rawValue)", g))
        }
        return out
    }

    func trees() throws -> [Case] {
        var out: [Case] = []
        for pass in [true, false] {
            var adj = DocLayer(.adjustment(.invert), name: "Inv"); adj.opacity = 0.6
            var gc = GroupContent(children: [try pixels(name: "Child", seed: 3), adj]); gc.passThrough = pass
            var g = DocLayer(.group(gc), name: "Group"); g.opacity = 0.8; g.blend = pass ? .normal : .multiply
            g.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(36, 24)))]))
            g.vectorMask = VectorMask(path: Self.softPath(CGRect(x: 10, y: 8, width: 50, height: 34)))
            out.append(one("group, \(pass ? "pass through" : "multiply")", g))
        }
        var styled = GroupContent(children: [try pixels(20, 16)]); styled.passThrough = false
        out.append(one("group with a style", { var g = DocLayer(.group(styled)); g.styles = [LayerStyleKind.stroke.defaultStyle]; return g }()))
        var clip = try pixels(60, 40, name: "Clipped", seed: 12); clip.clipped = true; clip.blend = .multiply
        var adj = DocLayer(.adjustment({ var h = HueSaturation(); h.master.hue = 90; return .hueSaturation(h) }()), name: "Clipped Hue"); adj.clipped = true
        let base = try pixels(26, 20, x: 28, name: "Base")
        out.append(Case(name: "clipping set", doc: document([base, clip, adj]), layer: base.id))
        var hidden = document([try pixels(), { var l = DocLayer(.adjustment(.invert)); l.visible = false; return l }()])
        hidden.layers[1].locks.position = true; hidden.layers[1].colorLabel = .violet
        out.append(Case(name: "hidden, locked, labelled", doc: hidden, layer: hidden.layers[1].id))
        var linked = document([try pixels(20, 14, x: 16, name: "A"), try pixels(20, 14, x: 50, name: "B")])
        linked.link([linked.layers[1].id, linked.layers[2].id])
        out.append(Case(name: "linked layers", doc: linked, layer: linked.layers[1].id))
        // artboards
        var ab = PhotonDocument(canvas: canvas)
        let a1 = ArtboardOps.add(CGRect(x: 0, y: 0, width: 34, height: 48), name: "One", background: .other, color: vivid, to: &ab, grow: false)
        ArtboardOps.add(CGRect(x: 38, y: 4, width: 30, height: 40), name: "Two", background: .transparent, to: &ab, grow: false)
        let kid = try pixels(30, 20, x: 30, name: "Across")
        ab.setChildren(of: a1, [kid])
        out.append(Case(name: "artboards", doc: ab, layer: a1))
        // everything beside the layers
        var extras = document([try pixels()])
        extras.guides = [DocGuide(vertical: true, position: 10), DocGuide(vertical: false, position: 20.5)]
        extras.savedSelections = [NamedSelection(name: "Alpha 1", mask: Mask(base: 0, items: [MaskItem(.add, .raster(id: try rasterMask(36, 24)))]))]
        extras.paths = [NamedPath(name: "Path 1", path: Self.softPath())]
        extras.workPath = .rectangle(CGRect(x: 2, y: 3, width: 20, height: 10))
        extras.slices = [DocSlice(rect: CGRect(x: 4, y: 4, width: 20, height: 20), name: "S")]
        out.append(Case(name: "guides, channels, paths, slices", doc: extras, layer: extras.layers[1].id))
        var bg = try pixels(W, H, name: "Background"); DocumentFactory.lockAsBackground(&bg)
        let bd = PhotonDocument(canvas: canvas, layers: [bg, try pixels(20, 20, x: 20)])
        out.append(Case(name: "background", doc: bd, layer: bg.id))
        return out
    }

    func all() throws -> [Case] { try kinds() + adjustments() + masks() + styles() + filters() + blending() + trees() }
}

/// Pixels of a rendered document, and how far apart two are.
enum ZooPixels {
    /// Premultiplied linear extended-sRGB floats.
    static func floats(_ doc: PhotonDocument, _ r: DocumentRenderer, scale: CGFloat = 1) -> [Float] {
        floats(r.render(doc, scale: scale))
    }

    static func floats(_ img: CIImage) -> [Float] {
        let e = img.extent.integral
        let w = max(1, Int(e.width)), h = max(1, Int(e.height))
        var buf = [Float](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: e, format: .RGBAf,
                                        colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!)
        return buf
    }

    /// The largest difference (0…255 on the encoded numbers).
    static func worst(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return .infinity }
        var m: Float = 0
        for i in 0..<a.count {
            let d = abs(a[i] - b[i])
            if d.isNaN { return .infinity }
            m = max(m, d)
        }
        return Double(m) * 255
    }

    static func mean(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var m = 0.0
        for i in 0..<a.count { m += Double(abs(a[i] - b[i])) }
        return m / Double(a.count) * 255
    }

    /// As it can be shown or stored: the document's own numbers, clipped to its profile (developed
    /// photos carry values past white until they are baked).
    static func shown(_ doc: PhotonDocument, _ r: DocumentRenderer) -> [Float] {
        let img = r.render(doc, scale: 1), e = img.extent.integral
        var buf = [Float](repeating: 0, count: Int(e.width) * Int(e.height) * 4)
        DocumentRenderer.context.render(img, toBitmap: &buf, rowBytes: Int(e.width) * 16, bounds: e, format: .RGBAf, colorSpace: doc.canvas.colorSpace.cgSpace)
        for i in stride(from: 0, to: buf.count, by: 4) {
            let a = min(max(buf[i + 3], 0), 1)
            buf[i + 3] = a
            for k in 0..<3 { buf[i + k] = min(max(buf[i + k], 0), a) }
        }
        return buf
    }

    static func isOpaque(_ a: [Float]) -> Bool { stride(from: 3, to: a.count, by: 4).allSatisfy { a[$0] > 0.999 } }

    static func isBlank(_ a: [Float]) -> Bool { !a.contains { abs($0) > 0.002 } }
}
