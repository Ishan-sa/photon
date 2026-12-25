import CoreGraphics
import CoreImage
import Foundation

// Running a plug-in's filter. The source has been through PlugInSource's check, so it ends and reads only the
// layer; what's left to guard against is Metal refusing it, or taking very long over it. Both end in words
// (`failure`), and the layer then shows as it does for a plug-in that isn't there.

enum PlugInEngine {
    final class Ready: @unchecked Sendable {
        let kernel: CIKernel?
        let table: ColorLookupRender.Prepared?
        init(kernel: CIKernel? = nil, table: ColorLookupRender.Prepared? = nil) { self.kernel = kernel; self.table = table }
    }

    private static let lock = NSCondition()
    nonisolated(unsafe) private static var done: [String: Result<Ready, PlugInError>] = [:]
    nonisolated(unsafe) private static var working: Set<String> = []
    /// For Metal's compiler, on a Mac with a lot to do.
    static let compileSeconds = 30.0
    /// For one picture.
    static let runSeconds = 60.0
    static let tooSlow = "it took too long to compile."

    static func failure(_ digest: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if case .failure(let e)? = done[digest] { return e.message }
        return nil
    }

    static func forget(_ digest: String) { lock.lock(); done[digest] = nil; lock.unlock() }
    static func fail(_ digest: String, _ why: String) { lock.lock(); done[digest] = .failure(PlugInError(why)); lock.unlock() }

    /// The compiled plug-in, made the first time it's asked for. Everybody waits for the one compile.
    /// `again`: try one that failed before.
    static func prepare(_ p: PlugInPackage, again: Bool = false) -> Result<Ready, PlugInError> {
        lock.lock(); defer { lock.unlock() }
        if let r = done[p.digest] {
            if case .failure = r, again { done[p.digest] = nil } else { return r }
        }
        if !working.contains(p.digest) {
            working.insert(p.digest)
            // a thread of its own: a compiler that never comes back holds up nothing else
            let t = Thread {
                let r = make(p)
                lock.lock()
                done[p.digest] = r; working.remove(p.digest)
                lock.broadcast(); lock.unlock()
            }
            t.stackSize = 8 << 20
            t.name = "plug-in compile"
            t.start()
        }
        let end = Date().addingTimeInterval(compileSeconds)
        while done[p.digest] == nil {
            guard lock.wait(until: end) else { return done[p.digest] ?? .failure(PlugInError(tooSlow)) }
        }
        return done[p.digest]!
    }

    private static func make(_ p: PlugInPackage) -> Result<Ready, PlugInError> {
        if p.manifest.kind == .unit { return .success(Ready()) }
        if p.manifest.kind == .lut {
            do { return .success(Ready(table: .init(try ColorLUT.read(p.payload, format: .cube)))) } catch { return .failure(PlugInError(error.localizedDescription)) }
        }
        guard let s = p.source else { return .failure(PlugInError("it has no source.")) }
        do {
            guard let k = try CIKernel.kernels(withMetalString: s.metal).first(where: { $0.name == "photonPlugIn" }) else { return .failure(PlugInError("Metal made nothing of it.")) }
            return .success(Ready(kernel: k))
        } catch { return .failure(PlugInError(words(error, file: p.manifest.file))) }
    }

    /// The first complaint of Metal's compiler, with the line of the plug-in's own file.
    static func words(_ error: Error, file: String) -> String {
        var all = "\(error)", e: NSError? = error as NSError
        while let n = e { all += "\n" + n.userInfo.values.map { "\($0)" }.joined(separator: "\n") + "\n" + n.localizedDescription; e = n.userInfo[NSUnderlyingErrorKey] as? NSError }
        let r = try! NSRegularExpression(pattern: #"filter:(\d+):\d+: error: ([^\n]{1,200})"#)
        if let m = r.firstMatch(in: all, range: NSRange(all.startIndex..., in: all)), let l = Range(m.range(at: 1), in: all), let w = Range(m.range(at: 2), in: all) { return "\(file), line \(all[l]): \(all[w])." }
        return "Metal can't compile \(file)."
    }

    // MARK: Running

    /// The filter over the layer, or nil when its plug-in can't run.
    static func run(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage? {
        let lib = PlugInLibrary.current
        guard let u = f.plugIn, lib.status(u) == .ready, let p = lib.find(u.identifier)?.package, case .success(let r) = prepare(p) else { return nil }
        let ext = ctx.extent
        if p.manifest.kind == .unit {
            guard let t = lib.unitFilter(u.identifier) else { return nil }
            do { return try lib.unitRunner.render(t.unit, t.className, Dictionary(uniqueKeysWithValues: f.params.map { ($0.key, f.value($0.key)) }), img, ext, scale: ctx.scale) }
            catch { fail(p.digest, error.localizedDescription); return nil }
        }
        if let t = r.table {
            let straight = img.unpremultiplyingAlpha()
            let out = ColorLookupRender.apply(t, to: straight, dither: false).premultiplyingAlpha()
            let a = f.value("amount") / 100
            return a >= 1 ? out : DocKernels.mix(img, out, mask: nil, opacity: a, extent: ext)
        }
        guard let k = r.kernel, let s = p.source else { return nil }
        let b = ctx.layerFrame ?? ctx.bounds, reach = CGFloat(p.manifest.reach ?? 0)
        let args: [Any] = [CISampler(image: img.cropped(to: ext).clampedToExtent(), options: [kCISamplerFilterMode: kCISamplerFilterLinear]), ctx.scale, reach,
                           CIVector(x: b.minX, y: b.minY, z: b.width, w: b.height)] + f.params.map { f.value($0.key) }
        let pad = reach * ctx.scale + 1
        guard let out = k.apply(extent: ext, roiCallback: { _, r in r.insetBy(dx: -pad, dy: -pad) }, arguments: args) else {
            fail(p.digest, "Core Image can't run it."); return nil
        }
        // a light one runs with everything else; a heavy one in small pieces, so that it can be given up
        guard Double(s.work) * Double(ext.width * ext.height) > 4e9 else { return out }
        guard let whole = pieces(out, ext, seconds: runSeconds) else { fail(p.digest, "it took more than \(Int(runSeconds)) seconds over one picture, so it was stopped."); return nil }
        return whole
    }

    /// Renders `img` in tiles into memory; nil when it takes longer than `seconds`.
    static func pieces(_ img: CIImage, _ ext: CGRect, seconds: Double, now: () -> Double = { ProcessInfo.processInfo.systemUptime }) -> CIImage? {
        let e = ext.integral, w = Int(e.width), h = Int(e.height), side = 512
        guard w > 0, h > 0, w * h <= 300_000_000 else { return nil }
        let buf = MappedBytes()
        buf.resize(to: w * h * 8)
        guard let base = buf.base else { return nil }
        let start = now()
        for y in stride(from: 0, to: h, by: side) {
            for x in stride(from: 0, to: w, by: side) {
                let tw = min(side, w - x), th = min(side, h - y)
                // memory runs from the top row down, Core Image from the bottom up
                DocumentRenderer.context.render(img, toBitmap: base + y * w * 8 + x * 8, rowBytes: w * 8, bounds: CGRect(x: e.minX + CGFloat(x), y: e.maxY - CGFloat(y + th), width: CGFloat(tw), height: CGFloat(th)), format: .RGBAh, colorSpace: nil)
                if now() - start > seconds { return nil }
            }
        }
        return CIImage(bitmapData: buf.data(), bytesPerRow: w * 8, size: e.size, format: .RGBAh, colorSpace: nil).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    }
}
