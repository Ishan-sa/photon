import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Animated GIF, animated PNG and HEICS, read back with ImageIO, which plays them as a viewer does.
@Suite struct WebAnimationTests {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    typealias P = (UInt8, UInt8, UInt8, UInt8)
    static let red: P = (255, 0, 0, 255), blue: P = (0, 0, 255, 255), green: P = (0, 255, 0, 255), clear: P = (0, 0, 0, 0)

    /// 40 × 30 with a 10 px square at `x`, `y`, on `ground`.
    func square(_ x: Int, _ y: Int, _ c: P, on ground: P) -> CGImage {
        WebOptimizeTests().rgba(40, 30) { px, py in (x..<(x + 10)).contains(px) && (y..<(y + 10)).contains(py) ? c : ground }
    }
    func bytes(_ i: CGImage) -> [UInt8] { WebOptimize.rgba(i, space: srgb).bytes }
    func gif(_ colors: Int = 32) -> WebSettings { var s = WebSettings(format: .gif); s.colors = colors; s.dither = .none; return s }
    func timing(_ d: [Double], _ x: FrameAnimation.Disposal = .automatic) -> [WebAnimation.Timing] { d.map { .init(delay: $0, disposal: x) } }

    /// The two optimizations change the file, never what shows.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)]) func gifShowsEveryFrame(_ box: Bool, _ redundant: Bool) throws {
        for ground in [Self.green, Self.clear] {
            let frames = [square(0, 0, Self.red, on: ground), square(20, 5, Self.blue, on: ground), square(20, 5, Self.blue, on: ground), square(5, 15, Self.red, on: ground)]
            let a = WebAnimation(frames: frames, timing: timing([0.1, 0.25, 0, 1]), loops: 0, boundingBox: box, redundantPixels: redundant)
            let out = try WebOptimize.encode(a, gif())
            #expect(out.frames == 4 && out.palette.count == (ground.3 == 0 ? 2 : 3))
            let back = WebOptimize.decodeFrames(out.data)
            #expect(back.map(\.delay) == [0.1, 0.25, 0, 1])
            #expect(back.count == 4 && zip(back, frames).allSatisfy { bytes($0.image) == bytes($1) }, "\(ground) \(box) \(redundant)")
        }
    }

    @Test func gifLoops() throws {
        let f = [square(0, 0, Self.red, on: Self.green), square(9, 9, Self.red, on: Self.green)]
        func again(_ loops: Int) throws -> Int? {
            let d = try WebOptimize.encode(WebAnimation(frames: f, timing: timing([0.1, 0.1]), loops: loops), gif()).data
            guard let r = d.range(of: Data("NETSCAPE2.0".utf8)) else { return nil }
            return Int(d[r.upperBound + 2]) | Int(d[r.upperBound + 3]) << 8
        }
        #expect(try again(0) == 0)
        #expect(try again(1) == nil)
        #expect(try again(3) == 2)                                              // twice more after the first
    }

    @Test func optimizingMakesItSmaller() throws {
        // a busy picture that stays, with a small square moving over it
        func frame(_ x: Int) -> CGImage { WebOptimizeTests().rgba(120, 90) { px, py in (x..<(x + 8)).contains(px) && (40..<48).contains(py) ? Self.red : (UInt8((px * 37 + py * 91) % 256), UInt8((px * py) % 256), 60, 255) } }
        let f = (0..<5).map { frame($0 * 10) }
        func size(_ box: Bool, _ r: Bool) throws -> Int { try WebOptimize.encode(WebAnimation(frames: f, timing: timing([Double](repeating: 0.1, count: 5)), loops: 0, boundingBox: box, redundantPixels: r), gif(256)).bytes }
        let none = try size(false, false), both = try size(true, true)
        #expect(both * 3 < none, "\(both) \(none)")
        #expect(try size(true, false) < none)
    }

    /// Do Not Dispose: what a frame has stays under the next ones.
    @Test func framesPileUpWithoutDisposal() throws {
        let f = [square(0, 0, Self.red, on: Self.clear), square(20, 5, Self.blue, on: Self.clear)]
        let both = WebOptimizeTests().rgba(40, 30) { x, y in x < 10 && y < 10 ? Self.red : (20..<30).contains(x) && (5..<15).contains(y) ? Self.blue : Self.clear }
        var png = WebSettings(format: .png24); png.animated = true
        for s in [gif(), png] {
            let back = WebOptimize.decodeFrames(try WebOptimize.encode(WebAnimation(frames: f, timing: timing([0.1, 0.1], .doNotDispose), loops: 0), s).data)
            #expect(back.count == 2 && bytes(back[1].image) == bytes(both), "\(s.format)")
            let gone = WebOptimize.decodeFrames(try WebOptimize.encode(WebAnimation(frames: f, timing: timing([0.1, 0.1], .dispose), loops: 0), s).data)
            #expect(gone.count == 2 && bytes(gone[1].image) == bytes(f[1]), "\(s.format)")
        }
    }

    @Test func animatedPNGKeepsSoftEdges() throws {
        let half: P = (200, 40, 90, 120)
        let f = [square(0, 0, half, on: Self.clear), square(4, 4, half, on: Self.clear), square(4, 4, half, on: Self.clear)]
        var s = WebSettings(format: .png24); s.animated = true
        let out = try WebOptimize.encode(WebAnimation(frames: f, timing: timing([0.05, 0.5, 2]), loops: 3), s)
        let back = WebOptimize.decodeFrames(out.data)
        #expect(back.count == 3 && zip(back.map(\.delay), [0.05, 0.5, 2]).allSatisfy { abs($0 - $1) < 1e-6 }, "\(back.map(\.delay))")
        #expect(out.frames == 3)
        #expect(zip(back, f).allSatisfy { a, b in zip(bytes(a.image), bytes(b)).allSatisfy { abs(Int($0) - Int($1)) <= 2 } })
        let src = try #require(CGImageSourceCreateWithData(out.data as CFData, nil))
        let png = (CGImageSourceCopyProperties(src, nil) as? [CFString: Any])?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        #expect(png?[kCGImagePropertyAPNGLoopCount] as? Int == 3)
        // Animated off, and formats without it: the first frame
        #expect(try WebOptimize.encode(WebAnimation(frames: f, timing: timing([0, 0, 0]), loops: 0), WebSettings(format: .jpeg)).frames == 1)
        #expect(try JSONDecoder().decode(WebSettings.self, from: JSONEncoder().encode(s)).animated)
        #expect(!String(decoding: try JSONEncoder().encode(WebSettings()), as: UTF8.self).contains("apng"))
    }

    @Test func heics() throws {
        let f = [square(0, 0, Self.red, on: Self.green), square(20, 5, Self.blue, on: Self.green)]
        let back = WebOptimize.decodeFrames(try WebOptimize.heics(WebAnimation(frames: f, timing: timing([0.1, 0.3]), loops: 0), quality: 0.9))
        // (macOS gives the last frame the time of the one before, so it's in there twice)
        #expect(back.count == 3 && zip(back.map(\.delay), [0.1, 0.15, 0.15]).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(WebOptimize.decodeFrames(try WebOptimize.heics(WebAnimation(frames: f, timing: timing([0.2, 0.2]), loops: 0), quality: 0.9)).map(\.delay) == [0.2, 0.2])
        #expect(back.first.map { bytes($0.image) }.map { zip($0, bytes(f[0])).filter { abs(Int($0) - Int($1)) > 40 }.count < 200 } == true)
    }

    /// From a document: its frames, at Image Size's percent, in a slice's file too.
    @Test func fromADocument() throws {
        var (d, p, red, _, _) = try LayerCompsTests.doc()
        let r = DocumentRenderer(package: p)
        #expect(try WebAnimation.of(d, renderer: r, colorSpace: .sRGB) == nil)
        d.createFrameAnimation()
        #expect(try WebAnimation.of(d, renderer: r, colorSpace: .sRGB) == nil)
        try d.newFrames()
        FrameAnimationTests.edit(&d) { $0.update(red) { $0.visible = false } }
        d.animation?.loops = 0; d.animation?.frames[0].delay = 0.5
        let a = try #require(try WebAnimation.of(d, renderer: r, colorSpace: .sRGB, percent: 50))
        #expect(a.frames.map(\.width) == [100, 100] && a.loops == 0 && a.timing[0].delay == 0.5)
        #expect(Array(bytes(a.frames[0])[((25 * 100 + 15) * 4)...].prefix(3)) == [255, 0, 0] && Array(bytes(a.frames[1])[((25 * 100 + 15) * 4)...].prefix(3)) == [255, 255, 255])
        let cg = try #require(r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB))
        let files = try WebExport.optimize(SliceOps.numbered(d), of: cg, doc: d, documentName: "a", base: gif(), percent: 50, animation: a)
        #expect(files.count == 1 && files[0].output.frames == 2 && WebOptimize.decodeFrames(files[0].output.data).count == 2)
    }
}
