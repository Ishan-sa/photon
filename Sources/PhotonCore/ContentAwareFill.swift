import CoreGraphics
import Foundation

/// Content-Aware Fill without a model (the Remove tool's built-in engine): the multi-scale
/// PatchMatch completion of `CAPatchMatch`, sampling the whole working picture and preferring
/// what's near the hole.
public struct ContentAwareEngine: InpaintEngine {
    public let id = "content-aware"
    public let name = "Content-Aware (no AI)"
    public let acceptsPrompt = false
    public let needsExactSize = false
    public var workingSize: Int
    public var patchRadius = 3          // 7×7 patches

    public init(workingSize: Int = 1400) { self.workingSize = workingSize }

    public func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        let w = image.width, h = image.height
        let img = CAImage(cgImage: image)
        let m = CAMask.from(cgImage: mask, width: w, height: h)
        let hole = m.map { $0 > 0.5 }
        guard hole.contains(true) else { return image }
        guard hole.contains(false) else { throw InpaintError.engine("The selection covers the whole area: there's nothing to copy from.") }
        var o = ContentAwareSynth.Options()
        o.radius = patchRadius
        let out = ContentAwareSynth.fill(img, hole: hole, sample: hole.map { !$0 }, options: o)
        guard let cg = out.cgImage(mask: [Float](repeating: 1, count: w * h)) else { throw InpaintError.badResult }
        return cg
    }
}

/// Small fast deterministic RNG (so fills are repeatable).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
}
