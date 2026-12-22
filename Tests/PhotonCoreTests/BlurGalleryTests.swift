import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

struct BlurGalleryTests {
    static let W = 240, H = 160
    static var ext: CGRect { CGRect(x: 0, y: 0, width: W, height: H) }

    /// Rows top to bottom, 4 floats a pixel.
    static func pixels(_ i: CIImage) -> [Float] {
        var b = [Float](repeating: 0, count: W * H * 4)
        DocumentRenderer.context.render(i, toBitmap: &b, rowBytes: W * 16, bounds: ext, format: .RGBAf, colorSpace: nil)
        return b
    }
    static func image(_ f: (Int, Int) -> Float) -> CIImage {
        var b = [Float](repeating: 1, count: W * H * 4)
        for y in 0..<H { for x in 0..<W { let v = f(x, y); for k in 0..<3 { b[(y * W + x) * 4 + k] = v } } }
        return CIImage(bitmapData: b.withUnsafeBytes { Data($0) }, bytesPerRow: W * 16, size: CGSize(width: W, height: H), format: .RGBAf, colorSpace: nil)
    }
    static func run(_ g: BlurGallery, _ i: CIImage, _ values: [String: Double] = [:]) -> [Float] {
        var f = SmartFilter(.blurGallery, values); f.blurGallery = g
        return pixels(SmartFilterEngine.apply(f, to: i, SmartFilterContext(scale: 1, extent: ext, bounds: ext)))
    }

    static let galleries: [BlurGallery] = [
        BlurGallery(fields: [.init(blur: 20)]),
        BlurGallery(fields: [.init(x: 0.1, y: 0.2, blur: 0), .init(x: 0.9, y: 0.7, blur: 40), .init(x: 0.5, y: 0.9, blur: 12)]),
        BlurGallery(irises: [.init(x: 0.4, y: 0.6, blur: 30, rx: 0.25, ry: 0.12, angle: 30, roundness: 0.5, inner: 0.4)]),
        BlurGallery(tilts: [.init(x: 0.5, y: 0.3, blur: 25, angle: -20, sharp: 0.05, fade: 0.2)]),
        BlurGallery(fields: [.init(blur: 6)], irises: [.init(blur: 30)], tilts: [.init(blur: 18, angle: 90)]),
    ]

    /// The kernels' map is what the pins say, the right way up and turned the right way.
    @Test(arguments: galleries.indices) func theMapIsWhatThePinsSay(_ i: Int) {
        let g = Self.galleries[i]
        let p = Self.pixels(BlurGalleryRender.map(g, frame: Self.ext, extent: Self.ext))
        var worst = 0.0
        for y in stride(from: 0, to: Self.H, by: 7) { for x in stride(from: 0, to: Self.W, by: 7) {
            let want = g.blur(x: (Double(x) + 0.5) / Double(Self.W), y: (Double(y) + 0.5) / Double(Self.H), aspect: Double(Self.H) / Double(Self.W))
            worst = max(worst, abs(Double(p[(y * Self.W + x) * 4]) * g.strongest - want))
        } }
        #expect(worst < 0.15, "off by \(worst) px")
    }

    /// One bright dot becomes an even disc of the pin's radius, and no light is lost.
    @Test(arguments: [6.0, 15, 40]) func aDotBecomesADisc(_ r: Double) {
        let p = Self.run(BlurGallery(fields: [.init(blur: r)]), Self.image { x, y in (118...121).contains(x) && (78...81).contains(y) ? 1 : 0 })
        var sum = 0.0, far = 0.0, inside: [Double] = []
        for y in 0..<Self.H { for x in 0..<Self.W {
            let v = Double(p[(y * Self.W + x) * 4]), d = hypot(Double(x) - 119.5, Double(y) - 79.5)
            sum += v
            if d < r * 0.6 { inside.append(v) }
            if d > r * 1.3 + 4 { far = max(far, v) }
        } }
        let even = 16 / (Double.pi * r * r), mean = inside.reduce(0, +) / Double(inside.count)
        #expect(abs(sum - 16) < 0.8, "light \(sum) of 16")
        #expect(abs(mean / even - 1) < 0.15, "inside \(mean), an even disc has \(even)")
        #expect(inside.max()! < even * 1.6 && inside.min()! > even * 0.5, "patchy: \(inside.min()! / even) … \(inside.max()! / even)")
        #expect(far < even * 0.05, "light past the disc: \(far / even)")
    }

    /// Flat areas stay as they are up to the edges, at every size.
    @Test(arguments: [3.0, 30, 200, 500]) func aFlatPictureStaysFlat(_ r: Double) {
        let p = Self.run(BlurGallery(fields: [.init(blur: r)]), Self.image { _, _ in 0.4 })
        #expect(p.enumerated().allSatisfy { abs($1 - ($0 % 4 == 3 ? 1 : 0.4)) < 0.004 })
    }

    /// Iris and Tilt-Shift leave the part inside their line exactly as it was and blur outside.
    @Test func whatIsInFocusStaysExact() {
        let noise = Self.image { x, y in Float((x * 7919 + y * 104729) % 97) / 96 }, was = Self.pixels(noise)
        for g in [BlurGallery(irises: [.init(blur: 25, rx: 0.3, ry: 0.2, inner: 0.6)]), BlurGallery(tilts: [.init(blur: 25, sharp: 0.1, fade: 0.2)])] {
            let p = Self.run(g, noise)
            func change(_ x: Int, _ y: Int) -> Float { abs(p[(y * Self.W + x) * 4] - was[(y * Self.W + x) * 4]) }
            var near: Float = 0, far: Float = 0
            for x in 105...135 { for y in 72...88 { near = max(near, change(x, y)) } }
            for x in 105...135 { for y in 0...12 { far = max(far, change(x, y)) } }
            #expect(near < 0.001 && far > 0.2, "\(g.summary): in focus \(near), out of focus \(far)")
        }
    }

    /// Light Bokeh makes highlights in the Light Range stand out and changes nothing else.
    @Test func lightBokehLiftsHighlights() {
        let g = BlurGallery(fields: [.init(blur: 12)])
        let dots = Self.image { x, y in x > 120 && x % 24 < 3 && y % 24 < 3 ? 1 : 0.1 }
        let plain = Self.run(g, dots), lit = Self.run(g, dots, ["bokeh": 60])
        func mean(_ p: [Float], _ xs: Range<Int>) -> Float { var s: Float = 0; for y in 40..<120 { for x in xs { s += p[(y * Self.W + x) * 4] } }; return s / Float(80 * xs.count) }
        #expect(mean(lit, 150..<220) > mean(plain, 150..<220) * 1.5)
        #expect(abs(mean(lit, 20..<90) - mean(plain, 20..<90)) < 0.002)
    }

    /// The pins are saved with the filter, follow the layer, and a file without them still opens.
    @Test func thePinsAreSaved() throws {
        var f = SmartFilter(.blurGallery, ["bokeh": 20]); f.blurGallery = Self.galleries[4]
        let back = try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f))
        #expect(back == f && back.summary.hasPrefix("1 Field Blur pin, 1 Iris Blur pin, 1 Tilt-Shift pin"))
        let bare = try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"kind":"blurGallery"}"#.utf8))
        #expect(bare.blurGallery == nil && bare.summary.hasPrefix("no pins"))
        #expect(SmartFilterKind.named("blur-gallery") == .blurGallery)
    }

    /// The CLI's words make the pins they name, and listing them gives the same words back.
    @Test func pinsAsWords() throws {
        let f = try SmartFilterParams.apply([("field", "10%:20%:30"), ("iris", "40:60:25:50:30:15:100:70"), ("tilt", "50:50:12"), ("bokeh", "40")], to: SmartFilter(.blurGallery))
        let g = try #require(f.blurGallery)
        #expect(g.fields.count == 1 && g.fields[0].x == 0.1 && g.fields[0].y == 0.2 && g.fields[0].blur == 30)
        #expect(g.irises[0].rx == 0.25 && g.irises[0].ry == 0.15 && g.irises[0].angle == 15 && g.irises[0].roundness == 1 && g.irises[0].inner == 0.7)
        #expect(g.tilts[0].blur == 12 && g.tilts[0].sharp == 0.08 && f.value("bokeh") == 40)
        #expect(SmartFilterParams.describe(f)["iris"] == "40:60:25:50:30:15:100:70")
        #expect(try SmartFilterParams.apply([("pins", "none")], to: f).blurGallery == BlurGallery())
        #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilterParams.apply([("field", "1:2:3:4")], to: f) }
        #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilterParams.apply([("iris", "1:2:3")], to: SmartFilter(.gaussianBlur)) }
    }
}
