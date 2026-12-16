import CoreImage
import Foundation
import Testing
@testable import PhotonCore

// TEMP: visual dump, driven by env AIMASK_DEBUG="<out dir>|<photo>|<spec>;<photo>|<spec>"
@Test func aiMaskDebugDump() throws {
    guard let env = ProcessInfo.processInfo.environment["AIMASK_DEBUG"] else { return }
    let parts = env.split(separator: "|", maxSplits: 1).map(String.init)
    let out = URL(fileURLWithPath: parts[0])
    for job in parts[1].split(separator: ";") {
        let js = job.split(separator: "|").map(String.init)
        let url = URL(fileURLWithPath: js[0])
        let src = try SourceImage(url: url, isRAW: url.pathExtension.uppercased() == "ARW")
        let base = Pipeline.develop(src, EditSettings(), maxDimension: js.count > 2 ? CGFloat(Double(js[2])!) : 2560)
        let spec = js[1]
        let shape: MaskShape
        let sp = spec.split(separator: ":").map(String.init)
        switch sp[0] {
        case "sky": shape = .sky
        case "background": shape = .background
        case "people":
            let ps = sp.count > 1 ? sp[1].split(separator: "+").compactMap { PersonPart(rawValue: String($0)) } : [.body]
            let idx = sp.count > 2 ? sp[2].split(separator: ",").compactMap { Int($0) } : nil
            shape = .people(PeopleSelection(people: idx, parts: ps))
        default:
            let n = sp[1].split(separator: ",").compactMap { Double($0) }
            shape = .object(x: n[0], y: n[1], w: n[2], h: n[3])
        }
        let t0 = Date()
        let m = AIMasks.render(shape, base: base, key: url.path)
        let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.1)).cropped(to: base.extent)
        let ov = red.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: base, kCIInputMaskImageKey: m.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.6, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.6, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0.6, y: 0, z: 0, w: 0)])])
        let ctx = CIContext()
        let name = url.deletingPathExtension().lastPathComponent + "-" + spec.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: ",", with: "_").replacingOccurrences(of: "+", with: "_")
        try ctx.writePNGRepresentation(of: ov, to: out.appendingPathComponent(name + ".png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        try ctx.writePNGRepresentation(of: m, to: out.appendingPathComponent(name + ".mask.png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        print("DUMP \(name) \(Date().timeIntervalSince(t0))s extent \(m.extent)")
    }
}
