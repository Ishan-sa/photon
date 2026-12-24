import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// The Channels panel's core: alpha channels as saved selections, what they show, edits to one,
/// edits to some colour channels, which rows are selected, and alpha channels in a PSD.
struct ChannelsTests {
    let base: ApplyImageTests
    init() throws { base = try ApplyImageTests() }
    var package: DocumentPackage { base.package }

    /// Red, green and blue everywhere, on `space`.
    func doc(_ space: DocColorSpace = .sRGB, bits: Int = 8, size: (Int, Int) = (40, 20)) throws -> PhotonDocument {
        let canvas = DocCanvas(width: size.0, height: size.1, colorSpace: space, bitDepth: bits)
        return PhotonDocument(canvas: canvas, layers: [try base.layer(canvas, "Photo") { _, _ in (0.8, 0.4, 0.2) }])
    }
    func left(_ d: PhotonDocument) -> Mask { DocumentSelection.rect(CGRect(x: 0, y: 0, width: d.canvas.width / 2, height: d.canvas.height), canvas: d.size) }
    func values(_ d: PhotonDocument, _ id: UUID) throws -> SelectionBitmap { DocumentChannels.values(try #require(d.alpha(id)), in: d, package: package) }

    /// Dodge and Burn on a channel: each Range's formula, and what it leaves alone.
    @Test(arguments: DodgeBurn.Range.allCases, [true, false])
    func dodgeAndBurn(_ range: DodgeBurn.Range, _ dodge: Bool) throws {
        var d = try doc(size: (256, 40))
        var ramp = SelectionBitmap(CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 40)), width: 256, height: 40)
        for y in 0..<40 { for x in 0..<256 { ramp.pixels[y * 256 + x] = UInt8(x) } }
        let id = DocumentChannels.add(try DocumentChannels.mask(ramp, into: package), in: &d)
        let t = DodgeBurn.stroke(dodge: dodge, range: range, exposure: 0.4)
        let s = PaintOps.stroke([CGPoint(x: 0, y: 20), CGPoint(x: 256, y: 20)], layer: DocLayer(.paint(PaintContent(width: 256, height: 40, transform: .centred(in: d.canvas)))), in: d,
                                color: t.color, diameter: 20, hardness: 1, opacity: t.opacity, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil, mode: t.mode)
        try DocumentChannels.paint([.stroke(s)], on: id, in: &d, package: package)
        let out = try values(d, id)
        for x in [0, 1, 20, 64, 128, 200, 254, 255] {
            let v = Double(x) / 255
            let want: Double = switch (range, dodge) {
            case (.highlights, true): min(1, v * 1.2)
            case (.highlights, false): v * 0.8
            case (.shadows, true): 0.2 + v * 0.8
            case (.shadows, false): max(0, (v - 0.2) / 0.8)
            case (.midtones, true): v + 0.4 * (v.squareRoot() - v)
            case (.midtones, false): v + 0.4 * (v * v - v)
            }
            #expect(abs(Double(out[x, 20]) - want * 255) <= 2.5, "\(range) \(dodge) at \(x): \(out[x, 20]), not \(want * 255)")
            #expect(Int(out[x, 2]) == x)                                    // not under the brush
        }
        if range != .shadows || !dodge { #expect(out[0, 20] == 0) }         // black stays black
        if range != .highlights || dodge { #expect(out[255, 20] == 255) }   // white stays white
    }

    /// Blur, Sharpen and Smudge on a channel with a hard edge at x = 60.
    @Test func blurSharpenSmudge() throws {
        var d = try doc(size: (120, 60))
        var edge = SelectionBitmap(width: 120, height: 60, value: 50)
        for y in 0..<60 { for x in 60..<120 { edge.pixels[y * 120 + x] = 200 } }
        let mask = try DocumentChannels.mask(edge, into: package)
        func run(_ kind: PixelBrush.Kind, _ pts: [CGPoint], selection: Mask? = nil, finger: RGB? = nil) throws -> SelectionBitmap {
            let id = DocumentChannels.add(mask, in: &d)
            var j = PixelBrush.Job(kind: kind, points: pts, radius: 10)
            j.hardness = 100; j.strength = 100; j.finger = finger
            #expect(try DocumentChannels.brush(j, on: id, selection: selection, in: &d, package: package))
            return try values(d, id)
        }
        let down = [CGPoint(x: 60, y: 15), CGPoint(x: 60, y: 45)], across = [CGPoint(x: 40, y: 30), CGPoint(x: 80, y: 30)]
        let layers = d.layers
        let blur = try run(.blur, down)
        #expect(blur[58, 30] > 60 && blur[61, 30] < 190 && blur[58, 30] < blur[61, 30])
        #expect(blur[58, 1] == 50 && blur[61, 1] == 200 && blur[20, 30] == 50 && blur[100, 30] == 200)     // away from the brush
        let sharp = try run(.sharpen, down)
        #expect(sharp[59, 30] < 50 && sharp[60, 30] > 200)
        let smudge = try run(.smudge, across)
        #expect(smudge[66, 30] < 190 && smudge[66, 5] == 200)                // the dark side is dragged over
        let finger = try run(.smudge, [CGPoint(x: 20, y: 30), CGPoint(x: 40, y: 30)], finger: RGB(1, 1, 1))
        #expect(finger[24, 30] > 100)                                        // starts with the colour's grey
        let half = try run(.blur, down, selection: left(d))
        #expect(half[58, 30] > 60 && half[61, 30] == 200)                    // only in the selection
        #expect(d.layers == layers)
        let id = DocumentChannels.add(mask, in: &d)
        #expect(try DocumentChannels.brush(PixelBrush.Job(kind: .blur, points: [CGPoint(x: 500, y: 500)], radius: 10), on: id, in: &d, package: package) == false)
        #expect(throws: (any Error).self) { try DocumentChannels.brush(PixelBrush.Job(kind: .mixer, points: down, radius: 10), on: id, in: &d, package: package) }
    }

    /// The Move tool and Free Transform on a channel: a 20 × 20 white square on grey 50.
    @Test func moveAndTransform() throws {
        var d = try doc(size: (100, 80))
        var v = SelectionBitmap(width: 100, height: 80, value: 50)
        for y in 10..<30 { for x in 10..<30 { v.pixels[y * 100 + x] = 255 } }
        let mask = try DocumentChannels.mask(v, into: package), layers = d.layers
        func run(_ H: Matrix3, _ sel: CGRect? = nil, keep: Bool = false, _ bg: RGB = .black) throws -> SelectionBitmap {
            let id = DocumentChannels.add(mask, in: &d)
            try DocumentChannels.transform(id, by: H, selection: sel.map { DocumentSelection.rect($0, canvas: d.size) }, background: bg, keep: keep, in: &d, package: package)
            return try values(d, id)
        }
        let square = CGRect(x: 10, y: 10, width: 20, height: 20)
        let all = try run(.translate(40, 20))
        #expect(all[50, 30] == 255 && all[69, 49] == 255 && all[49, 40] == 50 && all[70, 40] == 50 && all[39, 40] == 0 && all[60, 19] == 0)
        let part = try run(.translate(40, 20), square, RGB(1, 1, 1))
        #expect(part[50, 30] == 255 && part[70, 40] == 50 && part[5, 5] == 50 && part[20, 20] == 255)       // the hole is white here
        let hole = try run(.translate(40, 20), square)
        #expect(hole[20, 20] == 0 && hole[9, 20] == 50 && hole[60, 40] == 255)
        let copy = try run(.translate(40, 20), square, keep: true)
        #expect(copy[20, 20] == 255 && copy[60, 40] == 255)
        let off = try run(.translate(-500, 0))
        #expect(!off.pixels.contains { $0 != 0 })
        // about the canvas's centre: turned round, twice the size, in perspective
        func about(_ H: Matrix3) -> Matrix3 { .translate(50, 40) * H * .translate(-50, -40) }
        let turned = try run(about(.scale(-1, -1)))
        #expect(turned.pixels == v.pixels.reversed())
        let quarter = try run(.translate(20, 20) * Matrix3([0, -1, 0, 1, 0, 0, 0, 0, 1]) * .translate(-20, -20), square)
        #expect(quarter == v)                                                // a square turned on the spot
        let big = try run(.translate(20, 20) * .scale(2, 2) * .translate(-20, -20), square)
        #expect(big[2, 2] == 255 && big[37, 37] == 255 && big[43, 20] == 50)
        let quad = try #require(Matrix3.quad([CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 30), CGPoint(x: 10, y: 30)],
                                             to: [CGPoint(x: 50, y: 10), CGPoint(x: 90, y: 10), CGPoint(x: 80, y: 50), CGPoint(x: 60, y: 50)]))
        let bent = try run(quad, square)
        #expect(bent[70, 30] == 255 && bent[53, 12] == 255 && bent[53, 47] == 50 && bent[20, 20] == 0)
        #expect(d.layers == layers)
        let id = DocumentChannels.add(mask, in: &d)
        #expect(throws: (any Error).self) { try DocumentChannels.transform(id, by: .identity, selection: Mask(base: 0), background: .black, in: &d, package: package) }
    }

    /// Moved in two goes, the piece doesn't cut what it was over between them; a small copy looks the same.
    @Test func aPieceStaysWhole() throws {
        var v = SelectionBitmap(width: 60, height: 40, value: 100), cover = SelectionBitmap(width: 60, height: 40)
        for y in 0..<40 { for x in 0..<20 { v.pixels[y * 60 + x] = 220; cover.pixels[y * 60 + x] = 255 } }
        let p = ChannelPiece(v, cover: cover, fill: 0), size = CGSize(width: 60, height: 40)
        let there = p.placed(ChannelPiece.unit(.translate(30, 0), canvas: size)), back = p.placed(ChannelPiece.unit(.translate(5, 0), canvas: size))
        #expect(there[40, 20] == 220 && there[10, 20] == 0 && back[40, 20] == 100 && back[10, 20] == 220)
        let stamped = p.stamped(ChannelPiece.unit(.translate(30, 0), canvas: size)).placed(ChannelPiece.unit(.translate(0, 0), canvas: size))
        #expect(stamped[40, 20] == 220 && stamped[10, 20] == 220)
        let half = p.scaled(maxEdge: 30).placed(ChannelPiece.unit(.translate(30, 0), canvas: size))
        #expect(half.width == 30 && half[20, 10] == 220 && half[5, 10] == 0 && half[27, 10] == 100)
    }

    // MARK: The list

    @Test func theyAreTheSavedSelections() throws {
        var d = try doc()
        let one = DocumentChannels.new(in: &d), two = DocumentChannels.add(left(d), in: &d)
        #expect(d.savedSelections.map(\.name) == ["Alpha 1", "Alpha 2"])
        #expect(try values(d, one).pixels.allSatisfy { $0 == 0 })
        let copy = try #require(DocumentChannels.duplicate(two, in: &d)), inverse = try #require(DocumentChannels.duplicate(two, name: " Rest ", invert: true, in: &d))
        #expect(d.savedSelections.map(\.name) == ["Alpha 1", "Alpha 2", "Rest", "Alpha 2 copy"])
        #expect(try values(d, copy) == values(d, two))
        #expect(try values(d, inverse)[5, 5] == 0 && values(d, inverse)[35, 5] == 255)
        DocumentChannels.rename(one, to: "Sky", in: &d)
        DocumentChannels.rename(one, to: "  ", in: &d)
        DocumentChannels.move(one, to: 9, in: &d)
        #expect(d.savedSelections.map(\.name) == ["Alpha 2", "Rest", "Alpha 2 copy", "Sky"])
        DocumentChannels.move(copy, to: 0, in: &d)
        DocumentChannels.delete([two, inverse], in: &d)
        #expect(d.savedSelections.map(\.name) == ["Alpha 2 copy", "Sky"])
        #expect(DocumentChannels.new(in: &d) != one && d.savedSelections.last?.name == "Alpha 1")
    }

    @Test func anOldDocumentOpensAndANewOneKeepsTheOptions() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), name: "Sky", in: &d)
        let plain = try JSONEncoder().encode(d)
        #expect(!String(decoding: plain, as: UTF8.self).contains("\"options\""))          // as documents were written before
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: plain).alpha(id)?.shown == AlphaOptions())
        let o = AlphaOptions(color: RGB(0, 0.5, 1), opacity: 0.8, indicates: .selected)
        DocumentChannels.setOptions(id, o, in: &d)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(back == d && back.alpha(id)?.shown == o)
    }

    /// Selected Areas shows a channel the other way round; the selection it holds stays.
    @Test func colorIndicates() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), in: &d)
        #expect(try values(d, id)[5, 5] == 255 && values(d, id)[35, 5] == 0)
        DocumentChannels.setOptions(id, AlphaOptions(indicates: .selected), in: &d)
        #expect(try values(d, id)[5, 5] == 0 && values(d, id)[35, 5] == 255)
        #expect(try DocumentChannels.selection(.saved(id), in: d, renderer: base.renderer) == left(d))
        // black paint selects now
        try DocumentChannels.fill(id, with: .black, in: &d, package: package)
        #expect(d.alpha(id)?.mask == Mask(base: 1))
        // Apply Image and Calculations read what it shows
        #expect(try DocumentChannels.values(.saved(id), in: d, renderer: base.renderer).pixels.allSatisfy { $0 == 0 })
    }

    // MARK: Colour channels

    @Test(arguments: DocColorSpace.allCases) func aColourChannelAsASelection(_ space: DocColorSpace) throws {
        let d = try doc(space, bits: 16)
        let r = base.renderer
        let want: [(ApplyImage.Channel, Double)] = space.isGray ? [] : [(.red, 0.8), (.green, 0.4), (.blue, 0.2)]
        for (c, v) in want {
            let m = try DocumentChannels.selection(c, in: d, renderer: r)
            #expect(abs(DocumentSelection.value(m, at: CGPoint(x: 10, y: 10), canvas: d.size, rasters: DocumentSelection.rasters(package)) - v) < 0.005, "\(space) \(c)")
        }
    }

    @Test(arguments: [DocColorSpace.sRGB, .adobeRGB, .displayP3]) func whatTheCanvasShows(_ space: DocColorSpace) throws {
        let d = try doc(space, bits: 16)
        func px(_ c: ColorChannels) -> [Float] {
            let i = DocumentChannels.shown(c, of: base.renderer.render(d, scale: 1), in: d)
            return Array(CAImage(ciImage: i, rect: i.extent, format: DocPixelFormat(space: space, bits: 16)).rgb[0..<3])
        }
        func near(_ a: [Float], _ b: [Float]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 0.004 } }
        #expect(near(px(.all), [0.8, 0.4, 0.2]))
        #expect(near(px(.red), [0.8, 0.8, 0.8]) && near(px(.green), [0.4, 0.4, 0.4]) && near(px(.blue), [0.2, 0.2, 0.2]))
        #expect(near(px([.red, .blue]), [0.8, 0, 0.2]))
        #expect(near(px([]), [1, 1, 1]))
    }

    /// A stroke, a fill, a gradient and a filter on Red leave Green and Blue exactly as they were,
    /// in the document's own profile.
    @Test(arguments: [(DocColorSpace.sRGB, 8), (.sRGB, 16), (.adobeRGB, 8), (.displayP3, 16), (.proPhotoRGB, 16)])
    func editsOnRedOnly(_ space: DocColorSpace, _ bits: Int) throws {
        let d0 = try doc(space, bits: bits), l = d0.layers[0]
        let before = base.numbers(d0)
        func check(_ d: PhotonDocument, _ what: String, red: ClosedRange<Float>) {
            let n = base.numbers(d)
            var worst: Float = 0
            for i in 0..<(n.width * n.height) { worst = max(worst, abs(n.rgb[i * 3 + 1] - before.rgb[i * 3 + 1]), abs(n.rgb[i * 3 + 2] - before.rgb[i * 3 + 2])) }
            #expect(worst < (bits == 8 ? 0.006 : 0.002), "\(what) \(space) \(bits): other channels moved by \(worst)")
            let i = (10 * n.width + 10) * 3
            #expect(red.contains(n.rgb[i]), "\(what) \(space) \(bits): red is \(n.rgb[i])")
        }
        func with(_ item: PaintItem) -> PhotonDocument {
            var d = d0, i = item
            i.channels = .red
            PaintOps.append(i, to: l.id, in: &d)
            return d
        }
        check(with(.fill(PaintFill(color: .black, area: Mask(base: 1)))), "fill", red: -0.01...0.01)
        check(with(.fill(PaintFill(color: .black, area: Mask(base: 1), opacity: 0.5))), "half fill", red: 0.3...0.5)
        check(with(.stroke(PaintOps.stroke([CGPoint(x: 0, y: 10), CGPoint(x: 40, y: 10)], layer: l, in: d0, color: .black, diameter: 12, hardness: 1, opacity: 1,
                                           flow: 1, spacing: nil, aliased: false, erase: false, clip: nil))), "stroke", red: -0.01...0.01)
        check(with(.stroke(PaintOps.stroke([CGPoint(x: 0, y: 10), CGPoint(x: 40, y: 10)], layer: l, in: d0, color: .black, diameter: 12, hardness: 1, opacity: 1,
                                           flow: 1, spacing: nil, aliased: false, erase: false, clip: nil, mode: .multiply))), "multiply", red: -0.01...0.01)
        check(with(.gradient(PaintOps.gradient(GradientFill(), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 0), layer: l, in: d0, opacity: 1, area: nil))),
              "gradient", red: 0.1...0.5)
        var f = SmartFilter(.solarize)
        f.channels = .red
        var d = d0
        d.update(l.id) { $0.filters = [f] }
        check(d, "filter", red: 0.1...0.3)
        // Image ▸ Adjustments: a layer whose blending leaves the others out
        d = d0
        var a = DocLayer(.adjustment(.invert), name: "Invert")
        var b = AdvancedBlending(); b.channels = .red
        a.advancedBlending = b
        d.layers.append(a)
        check(d, "invert", red: 0.18...0.22)
        #expect(b.channels == .red && b.channelLetters == "r")
    }

    /// On an empty part of a layer the other channels are white, so the paint shows only in Red.
    @Test func redPaintOnAnEmptyLayer() throws {
        let canvas = DocCanvas(width: 20, height: 10)
        var fill = PaintFill(color: .black, area: Mask(base: 1))
        fill.channels = .red
        var p = PaintContent(width: 20, height: 10, transform: .centred(in: canvas))
        p.items = [.fill(fill)]
        let n = base.numbers(PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(p), name: "New")]))
        #expect(n.alpha[0] > 0.99 && n.rgb[0] < 0.01 && n.rgb[1] > 0.99 && n.rgb[2] > 0.99)
        let back = try JSONDecoder().decode(PaintContent.self, from: JSONEncoder().encode(p))
        #expect(back == p && back.items[0].channels == .red)
    }

    @Test func channelNames() {
        #expect(ColorChannels(parsing: "Red") == .red && ColorChannels(parsing: "g") == .green && ColorChannels(parsing: "green, blue") == [.green, .blue])
        #expect(ColorChannels(parsing: "rgb") == .all && ColorChannels(parsing: "alpha") == nil && ColorChannels(parsing: "") == nil)
        #expect(ColorChannels.all.label == "RGB" && ColorChannels([.red, .blue]).label == "Red, Blue")
        #expect(ColorChannels.red.paintColor(RGB(1, 1, 1)) == RGB(1, 1, 1) && ColorChannels([.red, .blue]).paintColor(RGB(1, 0, 0)) == RGB(1, 0, 0))
    }

    // MARK: Editing an alpha channel

    @Test func paintingOnOne() throws {
        var d = try doc()
        let id = DocumentChannels.new(in: &d)
        let l = DocLayer(.paint(PaintContent(width: 40, height: 20, transform: .centred(in: d.canvas))), name: "")
        func stroke(_ c: RGB, _ y: Double, opacity: Double = 1, erase: Bool = false, clip: Mask? = nil) -> PaintItem {
            .stroke(PaintOps.stroke([CGPoint(x: 0, y: y), CGPoint(x: 40, y: y)], layer: l, in: d, color: c, diameter: 6, hardness: 1, opacity: opacity, flow: 1,
                                    spacing: nil, aliased: false, erase: erase, clip: clip))
        }
        try DocumentChannels.paint([stroke(.white, 5)], on: id, in: &d, package: package)
        #expect(try values(d, id)[20, 5] == 255 && values(d, id)[20, 15] == 0)
        // a grey paints that grey, over white as over black
        let grey = RGB(0.4, 0.4, 0.4)
        try DocumentChannels.fill(id, with: grey, in: &d, package: package)
        #expect(try values(d, id).pixels.allSatisfy { $0 == 102 })
        try DocumentChannels.paint([stroke(.white, 5, opacity: 0.5), stroke(.black, 15, clip: left(d))], on: id, in: &d, package: package)
        #expect(try abs(Int(values(d, id)[20, 5]) - 179) <= 1)
        #expect(try values(d, id)[10, 15] == 0 && values(d, id)[30, 15] == 102)
        // the Eraser paints its colour (the background) and leaves no hole
        try DocumentChannels.paint([stroke(.black, 5, erase: true)], on: id, in: &d, package: package)
        #expect(try values(d, id)[20, 5] == 0)
    }

    @Test func fillInvertFilterAndAdjust() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), in: &d)
        try DocumentChannels.invert(id, in: &d, package: package)
        #expect(try values(d, id)[5, 5] == 0 && values(d, id)[35, 5] == 255)
        // through a selection, a partly selected pixel changes partly
        let half = try DocumentChannels.mask(SelectionBitmap(width: 40, height: 20, value: 128), into: package)
        try DocumentChannels.fill(id, with: .white, selection: half, in: &d, package: package)
        #expect(try abs(Int(values(d, id)[5, 5]) - 128) <= 1 && values(d, id)[35, 5] == 255)
        try DocumentChannels.fill(id, with: .black, selection: left(d), in: &d, package: package)
        // a blur softens the edge, inside the selection only
        try DocumentChannels.filter(SmartFilter(.gaussianBlur, ["radius": 3]), on: id, selection: left(d), in: &d, renderer: base.renderer)
        #expect(try (20...200).contains(values(d, id)[19, 10]) && values(d, id)[20, 10] == 255 && values(d, id)[2, 10] == 0)
        // the round trip through a document of its own is exact
        let ramp = SelectionBitmap(width: 40, height: 20, pixels: (0..<800).map { UInt8($0 * 255 / 799) })
        try DocumentChannels.set(id, to: ramp, in: &d, package: package)
        let own = try DocumentChannels.document(of: id, in: d, package: package)
        #expect(own.canvas.width == 40 && own.layers.count == 1)
        try DocumentChannels.take(own, into: id, in: &d, renderer: base.renderer)
        #expect(try values(d, id) == ramp)
        try DocumentChannels.adjust(.invert, on: id, in: &d, renderer: base.renderer)
        #expect(try zip(values(d, id).pixels, ramp.pixels).allSatisfy { abs(Int($0) + Int($1) - 255) <= 1 })
        #expect(throws: (any Error).self) { try DocumentChannels.filter(SmartFilter(.liquify), on: id, in: &d, renderer: base.renderer) }
    }

    /// A preset's own colours go into one channel, and into an alpha channel, as their greys.
    @Test func aColouredGradient() throws {
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(1, 0, 0)), GradientStop(1, RGB(0, 0, 1))]
        let grey = DocumentMasks.grey(RGB(1, 0, 0)), one = ColorChannels.red.paintGradient(g)
        #expect(one.stops[0].color == RGB(grey, grey, grey) && one.stops.map(\.location) == g.stops.map(\.location))
        #expect(ColorChannels([.red, .blue]).paintGradient(g) == g)
        var d = try doc()
        let id = DocumentChannels.new(in: &d), l = d.layers[0]
        let item = PaintItem.gradient(PaintOps.gradient(g, from: CGPoint(x: 10, y: 0), to: CGPoint(x: 30, y: 0), layer: l, in: d, opacity: 1, area: nil))
        try DocumentChannels.paint([item], on: id, in: &d, package: package)
        #expect(try abs(Int(values(d, id)[2, 5]) - Int((grey * 255).rounded())) <= 2)
    }

    /// Only the rows a stroke covers are drawn: the same values as drawing all of them (an empty
    /// fill beside it asks for every row).
    @Test func aStrokeOnlyTouchesItsRows() throws {
        let w = 240, h = 170
        let v = SelectionBitmap(width: w, height: h, pixels: (0..<w * h).map { UInt8(($0 * 7 + $0 / w * 13) % 256) })
        let nothing = PaintItem.fill(PaintFill(color: .white, area: Mask(base: 1), opacity: 0))
        let paths = [[(0.2, 0.5), (0.7, 0.55)], [(0.1, 0.0), (0.9, 0.02)], [(0.3, 1.0), (0.5, 0.97)], [(0.5, 0.1), (0.5, 0.9)], [(-0.2, -0.3), (-0.1, -0.2)], [(0.4, 1.02), (0.6, 1.1)]]
        for (i, path) in paths.enumerated() {
            for mode in [nil, BlendMode.multiply, .dissolve] {
                let item = PaintItem.stroke(PaintStroke(stroke: BrushStroke(points: path.map { CurvePoint($0.0, $0.1) }, size: 0.08, hardness: 0.3, flow: 1, opacity: 0.8), color: RGB(0.4, 0.4, 0.4), mode: mode))
                let rows = DocumentChannels.touchedRows([item], w: w, h: h), all = DocumentChannels.touchedRows([item, nothing], w: w, h: h)
                #expect(all == 0..<h && (i == 3 || rows.count < 60), "path \(i): \(rows)")
                let a = try DocumentChannels.painted([item], on: v, package: package), b = try DocumentChannels.painted([item, nothing], on: v, package: package)
                #expect(a == b, "path \(i) \(String(describing: mode))")
                #expect((a != v) == (i != 4), "path \(i)")          // the fifth is off the canvas
            }
        }
    }

    /// Partial edges survive ten edits elsewhere: nothing drifts.
    @Test func nothingDrifts() throws {
        var d = try doc()
        let ramp = SelectionBitmap(width: 40, height: 20, pixels: (0..<800).map { UInt8($0 * 255 / 799) })
        let id = DocumentChannels.add(try DocumentChannels.mask(ramp, into: package), in: &d)
        let corner = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 4, height: 4), canvas: d.size)
        for i in 0..<10 { try DocumentChannels.fill(id, with: i % 2 == 0 ? .black : .white, selection: corner, in: &d, package: package) }
        let now = try values(d, id)
        for y in 5..<20 { for x in 5..<40 { #expect(now[x, y] == ramp[x, y]) } }
    }

    @Test func theOverlay() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), in: &d)
        let i = DocumentChannels.overlay(DocumentChannels.picture(try #require(d.alpha(id)), width: 40, height: 20, package: package), AlphaOptions(color: RGB(0, 1, 0), opacity: 0.6))
        let px = MaskRasterProbe.rgba(i, 40, 20)
        #expect(px(5, 5).3 == 0 && abs(Int(px(35, 5).3) - 153) <= 1)
        #expect(px(35, 5).0 == 0 && abs(Int(px(35, 5).1) - 153) <= 1)          // premultiplied green
    }

    /// The picture over (or instead of) the canvas, with an edit that isn't made yet.
    @Test func theCanvasPicture() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), in: &d), pkg = package
        func at(_ v: ChannelsView, _ x: Int, live: ChannelLive? = nil) throws -> [UInt8] {
            let cg = try #require(DocumentChannels.canvasPicture(v, width: 40, height: 20, package: pkg, live: live, on: [id])), p = try #require(cg.dataProvider?.data as Data?)
            return Array(p[(10 * cg.bytesPerRow + x * 4)..<(10 * cg.bytesPerRow + x * 4 + 4)])
        }
        let one = try #require(d.alpha(id)), alone = ChannelsView(colors: [], grey: one), over = ChannelsView(overlays: [one])
        #expect(try at(alone, 5) == [255, 255, 255, 255] && at(alone, 35) == [0, 0, 0, 255])
        #expect(try at(over, 5)[3] == 0 && at(over, 35) == [128, 0, 0, 128])
        #expect(DocumentChannels.canvasPicture(ChannelsView(), width: 40, height: 20, package: pkg) == nil)
        let fill = PaintItem.fill(PaintFill(color: RGB(0.4, 0.4, 0.4), area: Mask(base: 1), opacity: 1))
        #expect(try at(alone, 35, live: .items([fill])) == [102, 102, 102, 255])
        // a filter's own document, through a selection
        var work = try DocumentChannels.document(of: id, in: d, package: pkg)
        work.layers.append(DocLayer(.adjustment(.invert), name: "Invert"))
        let live = ChannelLive.document(work, base.renderer, selection: left(d))
        #expect(try at(alone, 5, live: live) == [0, 0, 0, 255] && at(alone, 35, live: live) == [0, 0, 0, 255])
    }

    @Test func thumbnails() throws {
        var d = try doc()
        let id = DocumentChannels.add(left(d), in: &d)
        let t = DocumentChannels.thumbnails(d, renderer: base.renderer, maxEdge: 20)
        #expect(t.composite?.width == 20 && t.composite?.height == 10 && t.colors.count == 3 && t.colors.allSatisfy { $0 != nil } && t.alphas[id]?.width == 20)
        d = try doc(.grayGamma22)
        #expect(DocumentChannels.thumbnails(d, renderer: base.renderer, maxEdge: 20).colors.isEmpty)
    }

    @Test func copyPasteAndAutoTone() throws {
        var d = try doc()
        let from = DocumentChannels.add(Mask(base: 0), in: &d), to = DocumentChannels.new(in: &d)
        try DocumentChannels.fill(from, with: RGB(0.2, 0.2, 0.2), in: &d, package: package)
        try DocumentChannels.fill(from, with: RGB(0.6, 0.6, 0.6), selection: left(d), in: &d, package: package)
        let c = try #require(DocumentChannels.copied(from, selection: left(d), in: d, package: package))
        #expect(c.rect == CGRect(x: 0, y: 0, width: 20, height: 20) && c.image.width == 20)
        try DocumentChannels.paste(c.image, at: CGPoint(x: 10, y: 0), into: to, in: &d, package: package)
        #expect(try values(d, to)[5, 5] == 0 && values(d, to)[15, 5] == 153 && values(d, to)[29, 5] == 153 && values(d, to)[31, 5] == 0)
        // Auto Tone: 51 and 153 to black and white
        let a = try #require(DocumentChannels.autoTone(from, in: d, package: package))
        try DocumentChannels.adjust(a, on: from, in: &d, renderer: base.renderer)
        #expect(try values(d, from)[35, 5] <= 1 && values(d, from)[5, 5] >= 254)
    }

    @Test func copyingSomeColourChannels() throws {
        let cg = try #require(try base.renderer.cgImage(CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4)), colorSpace: .sRGB))
        func px(_ c: ColorChannels) throws -> [Int] {
            let i = try #require(DocumentChannels.only(c, of: cg)), ctx = try #require(LayerRaster.rgbaContext(4, 4))
            ctx.draw(i, in: CGRect(x: 0, y: 0, width: 4, height: 4))
            let p = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
            return (0..<4).map { Int(p[$0]) }
        }
        let all = try px(.all)
        #expect(try px(.red) == [all[0], all[0], all[0], 255])
        #expect(try px([.red, .blue]) == [all[0], 0, all[2], 255])
    }

    // MARK: Which are selected

    @Test func clicksAndEyes() throws {
        var d = try doc()
        let a = DocumentChannels.new(in: &d), b = DocumentChannels.new(in: &d)
        var s = ChannelsState()
        #expect(s.isDefault && s.isComposite && s.isSelected(.color(.green)) && s.view(in: d).isPlain)
        s.select(.color(.red))
        #expect(s.partialColors == .red && !s.isSelected(.composite) && s.isShown(.color(.red)) && !s.isShown(.color(.blue)))
        s.extend(.color(.blue))
        #expect(s.partialColors == [.red, .blue] && s.shownColors == [.red, .blue])
        s.extend(.color(.red)); s.extend(.color(.blue))                     // the last one stays
        #expect(s.partialColors == .blue)
        s.toggleEye(.composite)
        #expect(s.partialColors == .blue && s.shownColors == .all)          // eyes are apart from the selection
        s.select(.alpha(a))
        #expect(s.alpha == a && s.targetsAlpha && s.shownColors.isEmpty && s.view(in: d).grey?.id == a)
        s.toggleEye(.alpha(a))                                              // nothing else shows: it stays
        #expect(s.isShown(.alpha(a)))
        s.toggleEye(.composite)
        #expect(s.view(in: d) == ChannelsView(overlays: [d.savedSelections[0]]))
        s.select(.composite)                                                // the overlay stays until its eye goes
        #expect(s.isComposite && s.isShown(.alpha(a)))
        s.select(.alpha(a))
        #expect(s.alpha == a && s.shownColors == .all)
        s.extend(.alpha(b))
        #expect(s.alpha == nil && s.alphas == [a, b] && s.targetsAlpha)
        DocumentChannels.delete([a, b], in: &d)
        s.follow(d)
        #expect(s.isDefault)
        // a click on a layer goes back to the picture, but a selected colour channel stays
        s.select(.color(.green)); s.selectPicture()
        #expect(s.partialColors == .green)
        var g = d; g.canvas.colorSpace = .grayGamma22
        s.follow(g)
        #expect(s.isDefault)
    }

    // MARK: PSD

    func throughPSD(_ d: PhotonDocument, psb: Bool = false) throws -> (PhotonDocument, PSDExport.Report, PSDFile, URL) {
        let at = TestImages.dir().appendingPathComponent("ch-\(UUID().uuidString).\(psb ? "psb" : "psd")")
        let r = try PSDExport.write(d, renderer: base.renderer, to: at)
        let back = try PSDImport.read(at, into: package)
        #expect(!back.warnings.contains { $0.contains("alpha") })
        return (back.document, r, try PSDFile.parse(Data(contentsOf: at)), at)
    }

    @Test(arguments: [(DocColorSpace.sRGB, 8), (.adobeRGB, 16), (.grayGamma22, 8), (.grayGamma22, 16)], [false, true])
    func alphasGoThroughAPSD(_ kind: (DocColorSpace, Int), _ clear: Bool) throws {
        var d = try doc(kind.0, bits: kind.1)
        let half = left(d), photo = d.layers[0].id
        if clear { d.update(photo) { $0.mask = LayerMask(half) } }          // a merged transparency before them
        let ramp = SelectionBitmap(width: 40, height: 20, pixels: (0..<800).map { UInt8($0 * 255 / 799) })
        let soft = DocumentChannels.add(try DocumentChannels.mask(ramp, into: package), name: "Soft — ünïcode 😀", in: &d)
        let sky = DocumentChannels.add(left(d), name: "Sky", options: AlphaOptions(color: RGB(0, 0, 1), opacity: 0.25, indicates: .selected), in: &d)
        DocumentChannels.new(name: "Empty", in: &d)
        let (back, report, file, at) = try throughPSD(d, psb: clear)
        let colors = kind.0.isGray ? 1 : 3
        #expect(file.channels == colors + (clear ? 1 : 0) + 3 && file.mergedTransparency == clear)
        #expect(!report.notes.contains { $0.contains("aren't saved") })
        #expect(back.savedSelections.map(\.name) == ["Soft — ünïcode 😀", "Sky", "Empty"])
        #expect(back.savedSelections.map(\.shown) == d.savedSelections.map(\.shown))
        #expect(try values(back, back.savedSelections[0].id) == values(d, soft))
        #expect(try values(back, back.savedSelections[1].id) == values(d, sky))
        #expect(back.savedSelections[2].mask == Mask(base: 0))
        #expect(base.largest(base.numbers(d), base.numbers(back)) < 0.01)
        // the file's own pixels are what the channel shows, after the colours and the transparency
        let planes = try #require(try file.decodeComposite())
        #expect(planes[file.channels - 3] == ramp.pixels && planes[file.channels - 2][5] == 0 && planes[file.channels - 2][35] == 255)
        // other readers of the merged picture still open it, at the right colour
        let src = try #require(CGImageSourceCreateWithURL(at as CFURL, nil))
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
        #expect(cg?.width == 40 || clear, "ImageIO opens it")
    }

    /// A file with no layers (a flat PSD), and one whose names are only in the old resource.
    @Test func aFlatFileAndOldNames() throws {
        var d = try doc()
        DocumentChannels.add(left(d), name: "Sky", options: AlphaOptions(opacity: 0.7), in: &d)
        var (f, _) = try PSDExport.file(d, renderer: base.renderer)
        f.layers = []
        f.resources.removeAll { [PSDChannels.unicodeNames, PSDChannels.laterOptions].contains($0.id) }
        var back = try PSDImport.read(data: f.write(), into: package).document
        #expect(back.savedSelections.map(\.name) == ["Sky"] && back.savedSelections[0].shown == AlphaOptions(opacity: 0.7))
        #expect(back.layers.count == 1 && back.layers[0].isBackground)
        #expect(try values(back, back.savedSelections[0].id)[5, 5] == 255)
        // a writer that names nothing
        f.resources.removeAll { [PSDChannels.names, PSDChannels.options].contains($0.id) }
        back = try PSDImport.read(data: f.write(), into: package).document
        #expect(back.savedSelections.map(\.name) == ["Alpha 1"])
        // and damaged ones don't stop the file
        f.resources += [(PSDChannels.unicodeNames, Data([0, 0, 0, 9, 1])), (PSDChannels.laterOptions, Data([0, 0, 0, 1, 0]))]
        #expect(try PSDImport.read(data: f.write(), into: package).document.savedSelections.count == 1)
    }

    @Test func noMoreThanPhotoshopHas() throws {
        var d = try doc(size: (8, 8))
        for _ in 0..<60 { DocumentChannels.new(in: &d) }
        let (back, report, file, _) = try throughPSD(d)
        #expect(file.channels == 55 && back.savedSelections.count == 52)
        #expect(report.notes.contains { $0.contains("at most 56 channels") && $0.contains("Alpha 60") })
    }
}

enum MaskRasterProbe {
    /// The rendered premultiplied bytes of `i`, read by place (rows top first).
    static func rgba(_ i: CIImage, _ w: Int, _ h: Int) -> (Int, Int) -> (UInt8, UInt8, UInt8, UInt8) {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(i, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        return { x, y in let k = (y * w + x) * 4; return (buf[k], buf[k + 1], buf[k + 2], buf[k + 3]) }
    }
}
