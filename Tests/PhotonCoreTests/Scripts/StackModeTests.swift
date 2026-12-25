import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layer ▸ Smart Objects ▸ Stack Mode.
@Suite struct StackModeTests {
    /// One channel's 8-bit value for five layers' (nil: transparent there).
    func px(_ m: StackMode, _ v: [Double?]) -> Int { Int((StackMath.value(m, v.map { $0.map { $0 / 255 } }, bits: 8) * 255).rounded()) }

    @Test func valuesByHand() {
        let a: [Double?] = [10, 20, 30, 40, 200]
        #expect(px(.minimum, a) == 10 && px(.maximum, a) == 200 && px(.range, a) == 190)
        #expect(px(.mean, a) == 60 && px(.median, a) == 30 && px(.summation, a) == 255)
        #expect(px(.median, [10, 40, 20, 200]) == 30)                          // the two in the middle
        #expect(px(.summation, [10, 20, nil, 5]) == 35)
        // transparent layers don't count
        let c: [Double?] = [60, 90, 120, nil, nil]
        #expect(px(.mean, c) == 90 && px(.median, c) == 90 && px(.minimum, c) == 60 && px(.range, c) == 60)
        for m in StackMode.allCases { #expect(px(m, [nil, nil, nil]) == 0) }
        // the plain numbers of 32 bits: 1, 2, 3, 4, 10 → mean 4, variance 50/4, skewness (−27−8−1+216)/4/s³, kurtosis (81+16+1+0+1296)/4/s⁴
        let v: [Double?] = [1, 2, 3, 4, 10], s = 12.5.squareRoot()
        func near(_ m: StackMode, _ x: Double, _ v: [Double?]) -> Bool { abs(StackMath.value(m, v) - x) < 1e-4 * max(1, abs(x)) }
        #expect(near(.variance, 12.5, v) && near(.standardDeviation, s, v))
        #expect(near(.skewness, 180 / 4 / (s * s * s), v) && near(.kurtosis, 1394 / 4 / (12.5 * 12.5), v))
        #expect(near(.entropy, log2(5), v) && near(.entropy, 0.8 * log2(1.25) + 0.2 * log2(5), [0, 0, 0, 0, 1]))
        #expect(near(.summation, 20, v) && near(.maximum, 10, v))
    }

    /// Photoshop's own numbers for these stacks, 8 bits, as measured and published by others.
    @Test func statisticsAsPhotoshopShowsThem() {
        func check(_ v: [Double?], _ want: [Int]) {
            for (m, w) in zip([StackMode.variance, .standardDeviation, .entropy, .skewness, .kurtosis], want) {
                #expect(abs(px(m, v) - w) <= 1, "\(m) of \(v): \(px(m, v)), not \(w)")
            }
        }
        check([10, 20, 30, 40, 200], [87, 151, 255, 255, 255])
        check([0, 50, 100, 150, 200], [88, 151, 255, 0, 255])
        check([60, 90, 120, nil, nil], [31, 96, 255, 0, 255])
        check([100, 100, 100, 100, 100], [0, 0, 0, 0, 0])
        check([0, 0, 0, 0, 255], [124, 179, 221, 255, 255])
        #expect(abs(px(.skewness, [100, 110, 120, 130, 160]) - 206) <= 1)
        #expect(px(.skewness, [155, 145, 135, 125, 95]) == 0)
    }

    @Test func theNetworkSorts() {
        for n in 1...12 {
            for seed in 0..<40 {
                var v = (0..<n).map { ($0 * 7919 + seed * 104_729) % 23 }
                for (a, b) in StackMath.network(n) where v[a] > v[b] { v.swapAt(a, b) }
                #expect(v == v.sorted())
            }
        }
    }

    // MARK: In a document

    static func flat(_ w: Int, _ h: Int, _ grey: Int, rows: ClosedRange<Int>? = nil, bits: Int = 8) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: CGFloat(grey) / 255, green: CGFloat(grey) / 255, blue: CGFloat(255 - grey) / 255, alpha: 1))
        let r = rows ?? 0...(h - 1)
        c.fill(CGRect(x: 0, y: h - 1 - r.upperBound, width: w, height: r.count))
        return c.makeImage()!
    }

    /// Layers of plain greys as one smart object; the last covers the top half only.
    static func stack(_ greys: [Int], bits: Int = 8, _ pkg: DocumentPackage, w: Int = 40, h: Int = 20) throws -> (PhotonDocument, UUID) {
        try pkg.ensureFolders()
        var d = DocumentFactory.blank(width: w, height: h, background: .transparent, bitDepth: bits)
        d.layers = try greys.enumerated().map { i, g in
            try DocumentFactory.imageLayer(for: flat(w, h, g, rows: i == greys.count - 1 ? 0...(h / 2 - 1) : nil), name: "Shot \(i + 1)", canvas: d.canvas, into: pkg)
        }
        let id = try #require(try LinkedAssets.convertToSmartObject(d.layers.map(\.id), in: &d, package: pkg))
        return (d, id)
    }

    static func set(_ m: StackMode?, _ id: UUID, _ d: inout PhotonDocument) {
        d.update(id) { if case .image(var i) = $0.content { i.stackMode = m; $0.content = .image(i) } }
    }

    static func pixel(_ d: PhotonDocument, _ pkg: DocumentPackage, _ x: Int, _ y: Int, scale: CGFloat = 1) throws -> [Int] {
        let r = DocumentRenderer(package: pkg)
        let cg = try #require(r.cgImage(r.render(d, scale: scale), format: DocPixelFormat(space: .sRGB, bits: 8)))
        let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(try #require(cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(p[$0]) }
    }

    @Test(arguments: [8, 16]) func aSmartObjectShowsItsStack(bits: Int) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stack-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir)
        var (d, id) = try Self.stack([20, 60, 40, 200], bits: bits, pkg)
        #expect(LayerStack.applies(to: d.layer(id)))
        #expect(try Self.pixel(d, pkg, 5, 3) == [200, 200, 55, 255])                 // None: the top one
        func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 1 } }
        // top half: 20 60 40 200 and their blues; below, the last is transparent: 20 60 40
        for (m, top, below) in [(StackMode.maximum, [200, 200, 235, 255], [60, 60, 235, 255]), (.minimum, [20, 20, 55, 255], [20, 20, 195, 255]),
                                (.mean, [80, 80, 175, 255], [40, 40, 215, 255]), (.median, [50, 50, 205, 255], [40, 40, 215, 255]),
                                (.range, [180, 180, 180, 255], [40, 40, 40, 255]), (.summation, [255, 255, 255, 255], [120, 120, 255, 255])] {
            Self.set(m, id, &d)
            let a = try Self.pixel(d, pkg, 5, 3), b = try Self.pixel(d, pkg, 5, 15), small = try Self.pixel(d, pkg, 3, 2, scale: 0.5)
            #expect(near(a, top) && near(b, below) && near(small, top), "\(m): \(a), \(b), \(small)")
        }
        // kept with the document, and None again
        try pkg.write(d, preview: nil)
        guard case .image(let i)? = try pkg.read().layer(id)?.content else { Issue.record("no smart object"); return }
        #expect(i.stackMode == .summation)
        Self.set(nil, id, &d)
        #expect(try Self.pixel(d, pkg, 5, 3) == [200, 200, 55, 255])
    }

    /// A hidden layer isn't in the stack, a clipped one goes with the layer under it, a Curves layer is none.
    @Test func whatALayerIs() {
        var d = DocumentFactory.blank(width: 10, height: 10, background: .transparent)
        let p = d.layers[0]
        func layer(_ n: String, _ f: (inout DocLayer) -> Void = { _ in }) -> DocLayer { var l = DocLayer(p.content, name: n); f(&l); return l }
        let a = layer("a"), b = layer("b") { $0.clipped = true }, c = layer("c") { $0.visible = false }, e = layer("e") { $0.clipped = true }
        let f = DocLayer(.adjustment(Adjustment.Kind.invert.defaultAdjustment), name: "f"), g = layer("g")
        d.layers = [a, b, c, e, f, g]
        #expect(LayerStack.pictures(d) == [[a.id, b.id], [g.id]])
    }

    /// Seven 24 MP layers: right, and without the layers piling up in memory.
    @Test func sevenBigLayers() throws {
        let w = 6000, h = 4000, n = 7
        let store = try MappedFile.make(w * h * 4 * n), out = try MappedFile.make(w * h * 4)
        for l in 0..<n {                                                        // layer l is (l·37 + x) mod 251, so every pixel's order differs
            let p = (store.base + l * w * h * 4).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w { p[x * 4] = UInt8((l * 37 + x) % 251); p[x * 4 + 1] = UInt8(l); p[x * 4 + 2] = 9; p[x * 4 + 3] = 255 }
            for y in 1..<h { memcpy(p + y * w * 4, p, w * 4) }
        }
        let t = Date()
        StackMath.run(.median, layers: (0..<n).map { UnsafeRawPointer(store.base + $0 * w * h * 4) }, width: w, height: h, bits: 8, plain: false, out: out.base)
        print("median of 7 × 24 MP: \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
        let o = out.base.assumingMemoryBound(to: UInt8.self)
        for x in stride(from: 0, to: w, by: 97) {
            let want = (0..<n).map { ($0 * 37 + x) % 251 }.sorted()[3], at = ((h - 3) * w + x) * 4
            #expect(Int(o[at]) == want && o[at + 1] == 3 && o[at + 2] == 9 && o[at + 3] == 255)
        }
    }
}
