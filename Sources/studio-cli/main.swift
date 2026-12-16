import CoreImage
import Foundation
import StudioCore

// Headless helper for Infocus Studio: tuning, rendering and exporting without the UI.
let ctx = CIContext()
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func pixels8(_ img: CIImage) -> (Int, Int, [UInt8]) {
    let w = Int(img.extent.width), h = Int(img.extent.height)
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    ctx.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: img.extent, format: .RGBA8, colorSpace: srgb)
    return (w, h, buf)
}

func mae(_ a: (Int, Int, [UInt8]), _ b: (Int, Int, [UInt8])) -> Double {
    let w = min(a.0, b.0), h = min(a.1, b.1)
    var s = 0.0
    for y in 0..<h { for x in 0..<w { for c in 0..<3 {
        s += abs(Double(a.2[(y * a.0 + x) * 4 + c]) - Double(b.2[(y * b.0 + x) * 4 + c]))
    } } }
    return s / Double(w * h * 3)
}

func tuneRaw(_ pairs: [(URL, URL)]) throws {
    let edge: CGFloat = 800
    var refSmall: [(Int, Int, [UInt8])] = []
    for (_, jpg) in pairs {
        let full = CIImage(contentsOf: jpg, options: [.applyOrientationProperty: true])!
        let s = edge / max(full.extent.width, full.extent.height)
        refSmall.append(pixels8(full.transformed(by: CGAffineTransform(scaleX: s, y: s))))
    }
    let sources = try pairs.map { try SourceImage(url: $0.0, isRAW: true) }
    var results: [(Double, Float, Float, Float)] = []
    for boost: Float in [0, 0.25, 0.5, 0.75, 1] {
        for ltm: Float in [0, 0.5, 1] {
            for ev: Float in [-0.5, -0.25, 0, 0.25, 0.5] {
                RAWDefaults.boostAmount = boost; RAWDefaults.localToneMapAmount = ltm; RAWDefaults.exposureOffset = ev
                var total = 0.0
                for (i, src) in sources.enumerated() {
                    total += mae(pixels8(src.image(light: LightParams(), maxDimension: edge)), refSmall[i])
                }
                let m = total / Double(sources.count)
                results.append((m, boost, ltm, ev))
            }
        }
    }
    results.sort { $0.0 < $1.0 }
    for r in results.prefix(8) { print(String(format: "MAE %.2f  boost %.2f  localToneMap %.2f  exposure %+.2f", r.0, r.1, r.2, r.3)) }
    let worst = results.last!
    print(String(format: "worst: MAE %.2f (boost %.2f ltm %.2f ev %+.2f)", worst.0, worst.1, worst.2, worst.3))
}

func rawDirection(_ url: URL) throws {
    let src = try SourceImage(url: url, isRAW: true)
    func mean(_ l: LightParams) -> (Double, Double, Double) {
        let (w, h, p) = pixels8(src.image(light: l, maxDimension: 400))
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<(w * h) { r += Double(p[i * 4]); g += Double(p[i * 4 + 1]); b += Double(p[i * 4 + 2]) }
        let n = Double(w * h); return (r / n, g / n, b / n)
    }
    let base = mean(LightParams())
    var warm = LightParams(); warm.temperature = 50
    var mag = LightParams(); mag.tint = 50
    let w = mean(warm), m = mean(mag)
    print("R/B base \(base.0 / base.2)  +temp \(w.0 / w.2)  (should rise)")
    print("(R+B)/2G base \((base.0 + base.2) / 2 / base.1)  +tint \((m.0 + m.2) / 2 / m.1)  (should rise)")
}

func export(_ a: [String]) async throws {
    var a = a
    var out: URL?
    var logo = LogoStore.ensureInstalled()
    var maxKB = 2000
    if let i = a.firstIndex(of: "--out") { out = URL(fileURLWithPath: a[i + 1]); a.removeSubrange(i...i + 1) }
    if let i = a.firstIndex(of: "--logo") { logo = URL(fileURLWithPath: a[i + 1]); a.removeSubrange(i...i + 1) }
    if let i = a.firstIndex(of: "--max-kb") { maxKB = Int(a[i + 1])!; a.removeSubrange(i...i + 1) }
    let folder = URL(fileURLWithPath: a[0])
    let preset: ExportPreset = a[1] == "mls" ? .mls : .fullRes
    let items = try PhotoScanner.scan(folder)
    let plan = ExportNaming.plan(items)
    for (item, why) in plan.skipped { print("skip \(item.master.lastPathComponent): \(why)") }
    let jobs = plan.keep.map { ExportJob(item: $0, settings: (try? Sidecar.load(for: $0.master)) ?? EditSettings()) }
    let dest = out ?? ExportNaming.exportFolder(for: folder, preset: preset)
    let ex = try Exporter(preset: preset, logoURL: logo, maxBytes: maxKB * 1000)
    let t0 = Date()
    let results = await ex.run(jobs, to: dest) { done, total in
        FileHandle.standardError.write("\r\(done)/\(total)".data(using: .utf8)!)
    }
    print("")
    for r in results {
        if let e = r.error { print("\(r.name)  ERROR \(e)"); continue }
        print("\(r.name)  \(Int(r.size.width))x\(Int(r.size.height))  q\(r.quality)  \(r.bytes / 1000) KB\(r.shrunk ? "  (shrunk)" : "")")
    }
    print(String(format: "Done: %d photos -> %@ in %.1fs", results.count, dest.path, Date().timeIntervalSince(t0)))
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "tune-raw":
    // tune-raw a.ARW a.JPG [b.ARW b.JPG ...]
    let files = args.dropFirst().map { URL(fileURLWithPath: $0) }
    try tuneRaw(stride(from: 0, to: files.count - 1, by: 2).map { (files[$0], files[$0 + 1]) })
case "raw-direction":
    try rawDirection(URL(fileURLWithPath: args[1]))
case "debug-raw":
    let src = try SourceImage(url: URL(fileURLWithPath: args[1]), isRAW: true)
    for (name, dim) in [("proxy", CGFloat(2560)), ("full", CGFloat(0))] {
        let img = src.image(light: LightParams(), maxDimension: dim > 0 ? dim : nil)
        print(name, "extent", img.extent, "size", src.size)
        let small = img.transformed(by: CGAffineTransform(scaleX: 800 / img.extent.width, y: 800 / img.extent.width))
        try ctx.writePNGRepresentation(of: small, to: URL(fileURLWithPath: args[2] + "-\(name).png"), format: .RGBA8, colorSpace: srgb)
    }
case "export":
    try await export(Array(args.dropFirst()))
default:
    print("""
    studio-cli export <folder> <mls|fullres> [--out dir] [--logo png] [--max-kb 2000]
    studio-cli tune-raw <a.ARW> <a.JPG> [...]
    studio-cli raw-direction <file.ARW>
    """)
}
