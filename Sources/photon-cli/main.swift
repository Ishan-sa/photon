import CoreImage
import Foundation
import PhotonAgent
import PhotonCore

// Headless helper for Photon: tuning, rendering and exporting without the UI.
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
case "install-lama":
    // install-lama            download the default model from Hugging Face
    // install-lama <file>     install a .mlpackage / .mlmodel you already have
    if args.count > 1 {
        try await LaMaModel.install(package: URL(fileURLWithPath: args[1]))
    } else {
        try await LaMaModel.download { p in FileHandle.standardError.write(String(format: "\r%3.0f%%", p * 100).data(using: .utf8)!) }
    }
    print("\nInstalled:", LaMaModel.compiled.path, "input", LaMaModel.engine().map { "\($0.workingSize) px" } ?? "(failed to load)")
case "install-subject-model":
    // install-subject-model          download BiRefNet_lite (Core ML, MIT) from Hugging Face
    // install-subject-model <file>   install a .mlpackage / .mlmodel segmentation model you already have
    if args.count > 1 {
        try await SubjectModel.install(package: URL(fileURLWithPath: args[1]))
    } else {
        try await SubjectModel.download { p in FileHandle.standardError.write(String(format: "\r%3.0f%%", p * 100).data(using: .utf8)!) }
    }
    print("\nInstalled:", SubjectModel.compiled.path, SubjectModel.engine() == nil ? "(failed to load)" : "")
case ImageUnitHost.command:                      // Photon's own: an Image Unit's process (ImageUnitHost.swift)
    exit(ImageUnitHost.serve(Array(args.dropFirst())))
case let cmd? where Tools.command(cmd) != nil || cmd == "doc" || (cmd == "help" && args.count > 1):
    // agent commands: JSON out (export prints a summary unless --json)
    LibraryFile.onKept = { file, copy in
        FileHandle.standardError.write(Data("\(file.lastPathComponent) couldn't all be read, so a copy was kept as \(copy.path).\n".utf8))
    }
    CloudProvider.useAppSettings()
    Operations.exportProgress = { done, total in FileHandle.standardError.write("\r\(done)/\(total)".data(using: .utf8)!) }
    exit(await CLI.run(args))
default:
    print("""
    Photon command-line tool. Edits are saved in each photo's .photon.json sidecar, so the app shows them.
    Coordinates are fractions (0-1), top-left origin. `photon-cli <command> --help` for one command.

    \(CLI.help)

    photon-cli install-lama [model.mlpackage]
          Installs the LaMa model for on-device Remove (downloads about 220 MB without a file).
    photon-cli install-subject-model [model.mlpackage]
          Installs the BiRefNet model for on-device Select Subject (downloads \(SubjectModel.downloadSize) without a file).
    photon-cli tune-raw <a.ARW> <a.JPG> [...]
    photon-cli raw-direction <file.ARW>
    """)
}
