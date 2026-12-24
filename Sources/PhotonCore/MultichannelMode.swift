import CoreGraphics
import Foundation

// Image ▸ Mode ▸ Multichannel: every colour channel becomes a channel of its own with an ink (Cyan,
// Magenta and Yellow from RGB; Black too from CMYK; a Duotone's inks; Lab's become alpha channels), and
// there is no composite any more. The numbers stay: a channel's grey is the grey it was.
//
// Photon keeps them as spot channels over a white paper layer, so they hold 8 bits.

public enum Multichannel {
    static let paperName = "Paper"
    /// The one layer a Multichannel document has: white, and nobody's to paint on.
    static func paper(_ c: DocCanvas, id: UUID? = nil) -> DocLayer {
        var l = DocLayer(.fill(FillContent(.solid(.white))), name: paperName)
        if let id { l.id = id } else { l.id = UUID(uuidString: "5E5A1A5E-0000-4000-8000-000000000007")! }
        l.isBackground = true
        return l
    }

    public static func convert(_ doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let c = doc.canvas
        guard !c.isMultichannel else { return }
        guard SpecialModes.available(.multichannel, for: c) else { throw SpecialModeError.from(.multichannel, "an RGB, CMYK, Lab, Grayscale or Duotone document") }
        var d = doc
        d.canvas.special = nil
        try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        let px = try ChannelDocuments.greys(d, renderer), package = renderer.package
        let ink = c.colorSpace.isCMYK ? c.colorSpace.ink! : .working
        func add(_ v: [UInt8], _ name: String, _ color: RGB?) throws -> NamedSelection {
            // an ink is what the channel holds, so it is kept the other way round
            let held = SelectionBitmap(width: c.width, height: c.height, pixels: color == nil ? v : v.map { 255 - $0 })
            var s = NamedSelection(name: name, mask: try DocumentChannels.mask(held, into: package))
            if let color { s.shown = .spot(color) }
            return s
        }
        let four: [(String, Ink)] = [("Cyan", Ink(1, 0, 0, 0)), ("Magenta", Ink(0, 1, 0, 0)), ("Yellow", Ink(0, 0, 1, 0)), ("Black", Ink(0, 0, 0, 1))]
        var out: [NamedSelection] = []
        if let t = c.duotone {
            for i in t.inks {
                let f = DuotoneInk.amount(i.curve), table = (0..<256).map { UInt8(((1 - f(1 - Double($0) / 255)) * 255).rounded()) }
                out.append(try add(px[0].map { table[Int($0)] }, i.name.isEmpty ? "Ink \(out.count + 1)" : i.name, i.color))
            }
        } else if c.isGray {
            out = [try add(px[0], "Black", .black)]
        } else if c.colorSpace.isLab {
            out = try px.enumerated().map { try add($1, "Alpha \($0 + 1)", nil) }
        } else {
            out = try px.enumerated().map { try add($1, four[$0].0, ink.color(four[$0].1)) }
        }
        d.savedSelections = out + d.savedSelections
        d.canvas.colorSpace = .workingGray; d.canvas.bitDepth = 8
        d.canvas.special = .multichannel; d.canvas.settled = nil
        d.layers = [paper(d.canvas)]
        d.comps = []; d.pruneLinks()
        package.inkProfile = nil
        renderer.invalidate()
        doc = d
    }

    /// Back to an ordinary mode: the first one, three or four channels are its colours, number for
    /// number, and the others stay as they are.
    static func leave(_ doc: inout PhotonDocument, for profile: DocColorSpace, renderer: DocumentRenderer) throws {
        guard doc.canvas.isMultichannel else { return }
        let n = profile.isGray ? 1 : profile.isCMYK ? 4 : 3
        let c = DocCanvas(width: doc.canvas.width, height: doc.canvas.height, ppi: doc.canvas.ppi, colorSpace: profile, bitDepth: 8)
        let first = Array(doc.savedSelections.prefix(n)), package = renderer.package
        guard !first.isEmpty else { throw SpecialModeError.option("The document has no channels.") }
        let v = first.map { DocumentChannels.values($0, in: doc, package: package).pixels }
        func at(_ i: Int, _ k: Int) -> UInt8 { k < v.count ? v[k][i] : 255 }
        let asset: String
        if profile.hasPlanes {
            guard let b = InkBitmap.make(c.width, c.height, bits: 8, ink: { i, k in 65535 - Int(at(i, k)) * 257 }, lab: profile.isLab) else { throw SpecialModeError.pixels }
            asset = try package.addAsset(ink: b)
        } else {
            var px = FlatPixels(width: c.width, height: c.height, rgba: [UInt8](repeating: 255, count: c.width * c.height * 4))
            for i in 0..<px.count { px.set(i, at(i, 0), at(i, n == 1 ? 0 : 1), at(i, n == 1 ? 0 : 2)) }
            guard let cg = px.image(profile) else { throw SpecialModeError.pixels }
            asset = try package.addAsset(image: cg, format: c.pixelFormat)
        }
        var bg = DocumentLayerOps.bitmapLayer(asset: asset, name: DocumentFactory.backgroundName, canvas: c)
        bg.isBackground = true
        doc.canvas = c
        doc.layers = [bg]
        doc.savedSelections.removeFirst(first.count)
        package.inkProfile = profile.ink
        renderer.invalidate()
    }
}

extension ChannelDocuments {
    /// A flattened document's channels as greys, 8 bits.
    static func greys(_ doc: PhotonDocument, _ renderer: DocumentRenderer) throws -> [[UInt8]] {
        let c = doc.canvas, px = try Pixels(doc, renderer), n = c.isGray ? 1 : c.isCMYK ? 4 : 3
        return (0..<n).map { k in (0..<(c.width * c.height)).map { i in let v = px[i % c.width, i / c.width, k]; return px.bits == 16 ? UInt8((Int(v) + 128) / 257) : UInt8(v) } }
    }
}
