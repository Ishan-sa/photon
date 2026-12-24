import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Split Channels and Merge Channels: number for number, at both depths and in any profile.
struct ChannelDocumentsTests {
    let base: ApplyImageTests
    init() throws { base = try ApplyImageTests() }

    static let w = 256, h = 40
    /// Every pixel different, all three channels too.
    static func number(_ x: Int, _ y: Int, _ c: Int, _ bits: Int) -> UInt16 {
        bits == 16 ? UInt16(truncatingIfNeeded: (x + y * w) * 6 + c * 2111 + 1) : UInt16((x * (c + 1) + y * 3 + c * 50) % 256)
    }

    func flat(_ space: DocColorSpace, _ bits: Int) throws -> PhotonDocument {
        let canvas = DocCanvas(width: Self.w, height: Self.h, ppi: 240, colorSpace: space, bitDepth: bits), row = Self.w * 4 * bits / 8
        var data = Data(count: row * Self.h)
        data.withUnsafeMutableBytes { raw in
            for y in 0..<Self.h { for x in 0..<Self.w { for c in 0..<4 {
                let v = c == 3 ? UInt16.max : Self.number(x, y, c, bits)
                if bits == 16 { raw.storeBytes(of: v, toByteOffset: y * row + (x * 4 + c) * 2, as: UInt16.self) } else { raw[y * row + x * 4 + c] = UInt8(truncatingIfNeeded: v) }
            } } }
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let cg = try #require(CGImage(width: Self.w, height: Self.h, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: row, space: space.cgSpace, bitmapInfo: CGBitmapInfo(rawValue: info),
                                      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        var bg = DocumentLayerOps.bitmapLayer(asset: try base.package.addAsset(image: cg, format: canvas.pixelFormat), name: "Background", canvas: canvas)
        bg.isBackground = true
        return PhotonDocument(canvas: canvas, layers: [bg])
    }

    /// The stored numbers of a flattened document, RGBA.
    func numbers(_ d: PhotonDocument, _ p: DocumentPackage) throws -> [UInt16] {
        guard case .paint(let c) = d.layers[0].content else { throw ChannelDocuments.Failure.failed }
        let id = try #require(c.bitmapAssetID), cg = try #require(p.bitmap(id)), space = try #require(cg.colorSpace), bits = d.canvas.bitDepth
        #expect(cg.bitsPerComponent == bits)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let ctx = try #require(CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let q = try #require(ctx.data), row = ctx.bytesPerRow
        return (0..<cg.height).flatMap { y in (0..<cg.width * 4).map { i in
            bits == 16 ? (q + y * row).assumingMemoryBound(to: UInt16.self)[i] : UInt16((q + y * row).assumingMemoryBound(to: UInt8.self)[i])
        } }
    }

    func split(_ d: PhotonDocument) throws -> [(doc: PhotonDocument, package: DocumentPackage)] {
        try ChannelDocuments.split(d, renderer: DocumentRenderer(package: base.package)) { _ in DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID().uuidString).photon")) }
    }
    func source(_ m: (doc: PhotonDocument, package: DocumentPackage), _ name: String = "x") -> ChannelDocuments.Source { (m.doc, DocumentRenderer(package: m.package), name) }

    @Test(arguments: [(DocColorSpace.sRGB, 8), (.sRGB, 16), (.proPhotoRGB, 16), (.displayP3, 8)])
    func thereAndBackIsTheSameNumbers(_ space: DocColorSpace, _ bits: Int) throws {
        let d = try flat(space, bits), all = try numbers(d, base.package)
        let made = try split(d)
        defer { for m in made { try? FileManager.default.removeItem(at: m.package.directory) } }
        #expect(made.count == 3)
        for (c, m) in made.enumerated() {
            #expect(m.doc.canvas.isGray && m.doc.canvas.bitDepth == bits && m.doc.canvas.ppi == 240 && ChannelDocuments.isFlat(m.doc))
            let n = try numbers(m.doc, m.package)
            #expect((0..<Self.w * Self.h).allSatisfy { i in (0..<3).allSatisfy { n[i * 4 + $0] == Self.number(i % Self.w, i / Self.w, c, bits) } })
        }
        let to = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString).photon"))
        defer { try? FileManager.default.removeItem(at: to.directory) }
        let back = try ChannelDocuments.merge(red: source(made[0]), green: source(made[1]), blue: source(made[2]), into: to)
        #expect(back.canvas.colorSpace == .sRGB && back.canvas.bitDepth == bits && back.canvas.ppi == 240)
        #expect(try numbers(back, to) == all)
    }

    /// A Background with something painted on it goes through the renderer; alpha channels come along.
    @Test func paintedAndWithAnAlphaChannel() throws {
        var d = try flat(.sRGB, 8)
        guard case .paint(var p) = d.layers[0].content else { return }
        p.items = [.fill(PaintFill(color: RGB(1, 0, 0.2), area: Mask(base: 1)))]
        d.layers[0].content = .paint(p)
        DocumentChannels.add(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 128, height: 40), canvas: d.size), name: "Red", in: &d)
        #expect(ChannelDocuments.names(ChannelDocuments.parts(of: d), of: "a") == ["a_Red", "a_Green", "a_Blue", "a_Red 2"])
        let made = try split(d)
        defer { for m in made { try? FileManager.default.removeItem(at: m.package.directory) } }
        let firsts = try made.map { try numbers($0.doc, $0.package)[0] }
        #expect(firsts == [255, 0, 51, 255])
        #expect(try numbers(made[3].doc, made[3].package)[200 * 4] == 0)
    }

    @Test func refusals() throws {
        var d = try flat(.sRGB, 8)
        let made = try split(d)
        defer { for m in made { try? FileManager.default.removeItem(at: m.package.directory) } }
        #expect(!ChannelDocuments.canSplit(made[0].doc) && ChannelDocuments.canMerge(made[0].doc) && !ChannelDocuments.canMerge(d))
        #expect(throws: ChannelDocuments.Failure.oneChannel) { try split(made[0].doc) }
        #expect(throws: ChannelDocuments.Failure.notGray("photo")) {
            try ChannelDocuments.merge(red: source(made[0]), green: (d, DocumentRenderer(package: base.package), "photo"), blue: source(made[2]), into: base.package)
        }
        var small = made[1]
        small.doc.canvas.width = 100
        #expect(throws: ChannelDocuments.Failure.sizes) { try ChannelDocuments.merge(red: source(made[0]), green: source(small), blue: source(made[2]), into: base.package) }
        d.layers.append(DocLayer(.group(GroupContent()), name: "Group"))
        #expect(!ChannelDocuments.canSplit(d))
        #expect(throws: ChannelDocuments.Failure.notFlat("Split Channels")) { try split(d) }
    }
}
