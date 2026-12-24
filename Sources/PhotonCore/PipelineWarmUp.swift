import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// The colour kernels are compiled the first time they're used. After an update that's over a
/// second in all, and it happened on the main thread, at the first move of a slider. Drawing a
/// tiny picture with everything on, in the background as the app starts, gets it done before.
public enum PipelineWarmUp {
    /// Off the main thread. Returns whether the picture was drawn.
    @discardableResult public static func run(report: (@Sendable (String, Duration) -> Void)? = nil) -> Bool {
        let side = 64
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("photon-warmup-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        for i in 0..<side {
            let t = CGFloat(i) / CGFloat(side)
            g.setFillColor(red: t, green: 1 - t, blue: 0.5, alpha: 1)
            g.fill(CGRect(x: i, y: 0, width: 1, height: side))
        }
        guard let img = g.makeImage(), let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest), let src = try? SourceImage(url: file, isRAW: false) else { return false }
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh])
        func draw(_ i: Int) -> Bool {
            var e = EditSettings()
            steps[i].set(&e)
            let t = ContinuousClock.now
            let out = Pipeline.render(src, e, maxDimension: CGFloat(side), crop: true)
            let drawn = context.createCGImage(out, from: out.extent) != nil
            report?(steps[i].name, t.duration(to: .now))
            return drawn
        }
        // the Basic sliders first, then the sections side by side (each compiles kernels of its own)
        guard draw(0) else { return false }
        let lock = NSLock()
        nonisolated(unsafe) var all = true
        DispatchQueue.concurrentPerform(iterations: steps.count - 1) { i in
            guard !draw(i + 1) else { return }
            lock.lock(); all = false; lock.unlock()
        }
        return all
    }

    nonisolated(unsafe) static let steps: [(name: String, set: (inout EditSettings) -> Void)] = [
        ("light", { $0.light.exposure = 0.2; $0.light.contrast = 5; $0.light.highlights = -5; $0.light.shadows = 5; $0.light.whites = 5; $0.light.blacks = -5 }),
        ("colour", { $0.light.temperature = 5; $0.light.tint = 5; $0.light.vibrance = 5; $0.light.saturation = 5 }),
        ("texture", { $0.light.texture = 10 }),
        ("clarity", { $0.light.clarity = 10 }),
        ("dehaze", { $0.light.dehaze = 10 }),
        ("hsl", { $0.hsl.saturation[0] = 5 }),
        ("curve", { $0.toneCurve.lights = 5 }),
        ("sharpening", { $0.detail.sharpenAmount = 20 }),
        ("noise", { $0.detail.noiseLuminance = 10; $0.detail.noiseColor = 10 }),
        ("grading", { $0.colorGrading.shadows.saturation = 10 }),
        ("vignette", { $0.effects.vignetteAmount = -10 }),
        ("grain", { $0.effects.grainAmount = 10 }),
        ("calibration", { $0.calibration.redHue = 5 }),
        ("hdr", { $0.hdr.enabled = true; $0.light.exposure = 0.5 }),
    ]
}
