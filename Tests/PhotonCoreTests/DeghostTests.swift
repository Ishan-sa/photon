import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Deghosting against the truth: brackets made from a scene with something moving through it, merged
/// and compared with what the reference frame alone would have seen without clipping.
/// PHOTON_DEGHOST_BENCH=<folder of photos> measures every photo there (and writes crops to
/// PHOTON_DEGHOST_OUT) instead of the drawn scenes.
@Suite(.serialized) struct DeghostTests {
    struct Case { var name: String; var mover: PhotoMergeSynth.Mover; var evs: [Double] }
    static let cases = [
        Case(name: "red", mover: .init(), evs: [-2, 0, 2]),
        Case(name: "dark", mover: .init(color: [0.02, 0.02, 0.025], radius: 0.05, step: 0.17), evs: [-2, 0, 2]),
        Case(name: "slow", mover: .init(color: [0.35, 0.3, 0.25], radius: 0.06, step: 0.05), evs: [-2, 0, 2]),
        Case(name: "five", mover: .init(color: [0.05, 0.10, 0.30], radius: 0.04, step: 0.12), evs: [-4, -2, 0, 2, 4]),
    ]

    /// Error against the truth in EV, by place.
    struct Score {
        /// Where the object was in the other frames: how much of it is left (the mean, and the worst one in a hundred).
        var ghost = 0.0, ghostWorst = 0.0
        /// The rim of those places only: the outline.
        var rim = 0.0
        /// The object itself, where the reference saw it.
        var kept = 0.0
        /// Everywhere else: damage.
        var rest = 0.0, restWorst = 0.0
        /// The furthest any frame's corner is from where it should be, in thousandths of the width, and any gain in EV.
        var corner = 0.0, gain = 0.0
        /// Share of the rest that deghosting replaced.
        var marked = 0.0
    }

    static func measure(_ scene: URL, _ c: Case, _ amount: HDRMergeOptions.Deghost, seed: UInt64 = 1, moving: Bool = true, shift: Bool = true, crop: URL? = nil) throws -> Score {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let set = try PhotoMergeSynth.bracket(from: scene, to: dir, evs: c.evs, maxEdge: 1500, shift: shift, movingObject: moving, mover: c.mover, seed: seed)
        var o = HDRMergeOptions(); o.deghost = amount; o.autoAlign = shift
        let mid0 = c.evs.count / 2
        let r = try HDRMerge.merge(try set.urls.map { try MergeSource(url: $0) }, options: o, maxDimension: nil)
        var corner = 0.0, gain = 0.0
        for (n, f) in r.frames.enumerated() {
            for (x, y) in [(0.0, 0.0), (r.alignedSize.width, 0), (0, r.alignedSize.height), (r.alignedSize.width, r.alignedSize.height)] {
                let p = f.homography.apply(x, y), q = set.transforms[n].apply(x, y)
                corner = max(corner, hypot(p.x - q.x, p.y - q.y) / r.alignedSize.width * 1000)
            }
            gain = max(gain, abs(log2(f.gain) + c.evs[n] - c.evs[mid0]))
        }
        let k = r.coveredArea, H = r.alignedSize.height
        let truthImage = set.truth!.cropped(to: CGRect(x: k.minX, y: H - k.maxY, width: k.width, height: k.height)).transformed(by: CGAffineTransform(translationX: -k.minX, y: -(H - k.maxY)))
        // a little blur: a resampled frame's sub-pixel differences and its grain aren't ghosts
        func small(_ i: CIImage) -> MergePixels { MergePixels(i.clampedToExtent().applyingGaussianBlur(sigma: 1.2).cropped(to: i.extent)) }
        let a = small(r.image), b = small(truthImage), m = r.ghostMask.map { MergePixels($0) }
        let w = min(a.w, b.w), h = min(a.h, b.h), rad = set.ballRadius, mid = c.evs.count / 2
        var g: [Double] = [], rim: [Double] = [], kept: [Double] = [], rest: [Double] = [], marked = 0
        for y in 4..<(h - 4) { for x in 4..<(w - 4) {
            let i = y * a.w + x, j = y * b.w + x
            let e = Double(max(abs(log2((a.px[i * 4] + 0.01) / (b.px[j * 4] + 0.01))), abs(log2((a.px[i * 4 + 1] + 0.01) / (b.px[j * 4 + 1] + 0.01))), abs(log2((a.px[i * 4 + 2] + 0.01) / (b.px[j * 4 + 2] + 0.01)))))
            let X = Double(x) + k.minX, Y = Double(y) + k.minY
            let d = set.ball.map { hypot(X - $0.0, Y - $0.1) / rad }
            let other = d.indices.filter { $0 != mid }.map { d[$0] }.min()!
            if d[mid] < 1.25 { kept.append(e) } else if other < 1.3 { g.append(e); if other > 0.85 { rim.append(e) } } else {
                rest.append(e)
                if let m, m.px[i * 4] > 0.5 { marked += 1 }
            }
        } }
        func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        func worst(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }
        if let crop {
            func png(_ i: CIImage, _ n: String) {
                let v = i.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.7])
                if let cg = PhotoMerge.context.createCGImage(v, from: v.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
                   let d = CGImageDestinationCreateWithURL(crop.appendingPathExtension(n + ".jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil) { CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d) }
            }
            png(r.image, "merge"); png(truthImage, "truth")
            if let gm = r.ghostMask { png(HDRMerge.overlay(r.image, mask: gm), "mask") }
        }
        return Score(ghost: mean(g), ghostWorst: worst(g, 0.99), rim: mean(rim), kept: mean(kept), rest: mean(rest), restWorst: worst(rest, 0.999), corner: corner, gain: gain, marked: Double(marked) / Double(max(1, rest.count)))
    }

    static func line(_ s: Score) -> String {
        String(format: "ghost %.3f (worst %.2f)  rim %.3f  kept %.3f  rest %.3f (worst %.2f)  marked %.2f%%  corner %.1f‰ gain %.2f", s.ghost, s.ghostWorst, s.rim, s.kept, s.rest, s.restWorst, s.marked * 100, s.corner, s.gain)
    }

    /// Drawn scenes, busy all over: nothing of the moving object is left where it was in the other
    /// photos, rim included; the one the reference saw is whole; nothing else changes; and a bracket
    /// in which nothing moved comes out as it does without deghosting.
    @Test(arguments: [11, 29] as [UInt64]) func onlyTheReferencesMomentIsLeft(seed: UInt64) throws {
        let scene = TestImages.dir().appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: scene, width: 900, height: 600, seed: seed)
        let still = try Self.measure(scene, Self.cases[0], .medium, seed: seed, moving: false), plain = try Self.measure(scene, Self.cases[0], .none, seed: seed, moving: false)
        #expect(still.marked < 0.002 && still.rest < plain.rest + 0.002 && still.ghost < plain.ghost + 0.002, "\(Self.line(still)) / \(Self.line(plain))")
        for c in Self.cases {
            // what noise, clipping and resampling alone leave of it, with nothing moving
            let plain = try Self.measure(scene, c, .none, seed: seed, moving: false)
            let s = try Self.measure(scene, c, .medium, seed: seed)
            print("deghost \(seed) \(c.name): \(Self.line(s))")
            #expect(s.ghost < plain.ghost + 0.02 && s.rim < plain.rim + 0.02, "\(c.name): \(Self.line(s))")
            #expect(s.kept < plain.kept + 0.03, "\(c.name): \(Self.line(s))")
            #expect(s.rest < plain.rest + 0.02 && s.marked < 0.03, "\(c.name): \(Self.line(s))")
            // the far exposures too are measured and lined up right (a +4 EV photo is mostly burnt out)
            #expect(s.gain < 0.05 && s.corner < 3, "\(c.name): \(Self.line(s))")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTON_DEGHOST_BENCH"] != nil)) func bench() throws {
        let env = ProcessInfo.processInfo.environment
        let photos = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: env["PHOTON_DEGHOST_BENCH"]!), includingPropertiesForKeys: nil).filter { $0.pathExtension == "jpg" }.sorted { $0.path < $1.path }
        let out = env["PHOTON_DEGHOST_OUT"].map { URL(fileURLWithPath: $0) }
        let amounts = (env["PHOTON_DEGHOST_AMOUNTS"] ?? "medium").split(separator: ",").compactMap { HDRMergeOptions.Deghost(rawValue: String($0)) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        for a in amounts {
            var all: [Score] = [], still: [Score] = [], plain: [Score] = []
            for p in photos {
                let n = p.deletingPathExtension().lastPathComponent
                for c in Self.cases {
                    let s = try Self.measure(p, c, a, crop: out?.appendingPathComponent("\(n)-\(c.name)-\(a.rawValue)"))
                    all.append(s)
                    print("\(a.rawValue) \(n) \(c.name): \(Self.line(s))")
                }
                let s = try Self.measure(p, Self.cases[0], a, moving: false), u = try Self.measure(p, Self.cases[0], .none, moving: false)
                still.append(s); plain.append(u)
                print("\(a.rawValue) \(n) still: \(Self.line(s))   without deghosting: rest \(String(format: "%.3f (worst %.2f)", u.rest, u.restWorst))")
            }
            func avg(_ v: [Score], _ k: KeyPath<Score, Double>) -> Double { v.reduce(0) { $0 + $1[keyPath: k] } / Double(v.count) }
            func total(_ v: [Score]) -> Score { Score(ghost: avg(v, \.ghost), ghostWorst: avg(v, \.ghostWorst), rim: avg(v, \.rim), kept: avg(v, \.kept), rest: avg(v, \.rest), restWorst: avg(v, \.restWorst), corner: avg(v, \.corner), gain: avg(v, \.gain), marked: avg(v, \.marked)) }
            print("MEAN \(a.rawValue) moving: \(Self.line(total(all)))")
            print("MEAN \(a.rawValue) still:  \(Self.line(total(still)))")
            print("MEAN no deghosting, still: \(Self.line(total(plain)))")
        }
    }
}
