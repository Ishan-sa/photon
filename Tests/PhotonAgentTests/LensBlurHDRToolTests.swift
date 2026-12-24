import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonAgent
@testable import PhotonCore

/// lens-blur, install-depth-model, hdr, save-xmp and HDR exports from the command line.
@Suite(.serialized) struct LensBlurHDRToolTests {
    /// A photo with a depth map of its own: the left half near, the right half far.
    static func portrait(_ d: URL) -> URL {
        let plain = Sandbox.photo(d, "p.jpg", w: 240, h: 160), url = d.appendingPathComponent("portrait.heic")
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(plain as CFURL, nil)!, 0, nil)!
        let map = DepthMap(width: 60, height: 40, values: (0..<2400).map { $0 % 60 < 30 ? 0.1 : 0.9 })
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeDisparity, map.fileInfo)
        precondition(CGImageDestinationFinalize(dest))
        return url
    }

    /// Light up to 4 × SDR white, as a floating-point TIFF.
    static func bright(_ d: URL) -> URL {
        let w = 200, h = 80, url = d.appendingPathComponent("bright.tif")
        var px = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) { let v = Float(i % w) / Float(w - 1) * 4; px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v }
        let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let img = CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space)
        let cg = CIContext(options: [.workingFormat: CIFormat.RGBAh]).createCGImage(img, from: img.extent, format: .RGBAf, colorSpace: space)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        precondition(CGImageDestinationFinalize(dest))
        return url
    }

    @Test func lensBlurFromTheFilesDepth() async throws {
        let d = Sandbox.dir(), p = Self.portrait(d)
        let look = try await Sandbox.call("lens_blur", ["photo": .string(p.path)])
        #expect(look["changed"] == false && look["depth"]?["source"]?.string?.contains("own depth map") == true)
        #expect(try Sidecar.load(for: p) == nil)                       // only looking saves nothing
        let out = d.appendingPathComponent("depth.png")
        let r = try await Sandbox.call("lens_blur", ["photo": .string(p.path), "amount": 70, "shape": "cat-eye", "focus": "0.8,0.5", "brush": "focus:0.1:0.1,0.1;0.2,0.1", "depth_out": .string(out.path)])
        #expect(r["changed"] == true && FileManager.default.fileExists(atPath: out.path))
        let e = try #require(try Sidecar.load(for: p)).lensBlur
        #expect(e.active && e.amount == 70 && e.shape == .catEye && e.strokes.count == 1 && e.strokes[0].kind == .focus)
        let range = try #require(e.range)
        #expect(range.near > 60 && range.far > 80, "\(range)")          // the far half
        _ = try await Sandbox.call("lens_blur", ["photo": .string(p.path), "off": true])
        #expect(try Sidecar.load(for: p)?.lensBlur.active == false && Sidecar.load(for: p)?.lensBlur.amount == 70)
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("lens_blur", ["photo": .string(p.path), "amount": 140]) }
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("lens_blur", ["photo": .string(p.path), "focus": "1.5,2"]) }
    }

    @Test func withoutDepthItSaysWhatIsNeeded() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let r = try await Sandbox.call("lens_blur", ["photo": .string(p.path), "amount": 40])
        #expect("\(r["warnings"] ?? .null)".contains("depth"))
        #expect(try Sidecar.load(for: p)?.lensBlur.amount == 40)
        let i = try await Sandbox.call("install_depth_model", [:])
        #expect(i["installed"] == false && i["howToInstall"] != nil)
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("install_depth_model", ["path": .string(d.appendingPathComponent("none.mlpackage").path)]) }
    }

    @Test func settingsByName() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["blurAmount": 65, "bokeh": "ring", "blur.active": true, "hdrLimit": 2, "hdr.enabled": true, "sdr.whites": -10]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.lensBlur.amount == 65 && e.lensBlur.shape == .ring && e.lensBlur.active)
        #expect(e.hdr.enabled && e.hdr.limit == 2 && e.hdr.sdr.whites == -10)
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["hdrLimit": 9]]) }
    }

    @Test func hdrEditsAndExports() async throws {
        let d = Sandbox.dir(), p = Self.bright(d)
        #expect(try await Sandbox.call("photo_info", ["photo": .string(p.path)])["hdrFile"] == "floatingPoint")
        let r = try await Sandbox.call("hdr", ["photo": .string(p.path), "on": true, "sdr_brightness": 10])
        #expect(r["fileHasHDR"] == true && r["hdr"]?["enabled"] == true)
        let h = try #require(r["histogram"])
        #expect(abs((h["aboveSDRWhitePercent"]?.number ?? 0) - 75) < 3 && abs((h["stopsAboveSDRWhite"]?.number ?? 0) - 2) < 0.15, "\(h)")
        #expect(try await Sandbox.call("histogram", ["photo": .string(p.path)])["hdr"] != nil)
        let v = d.appendingPathComponent("v.png")
        _ = try await Sandbox.call("render_preview", ["photo": .string(p.path), "view": "hdr", "format": "png", "out": .string(v.path)])
        #expect(FileManager.default.fileExists(atPath: v.path))
        for (f, compatible, kind) in [("jpeg", true, HDRFiles.Kind.gainMap), ("avif", true, .gainMap), ("heic", false, .hdrSpace)] {
            let out = d.appendingPathComponent("out-\(f)")
            _ = try await Sandbox.call("export", ["paths": [.string(p.path)], "format": .string(f), "hdr_output": true, "maximize_compatibility": .bool(compatible), "out": .string(out.path)])
            let made = try #require(try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first)
            #expect(HDRFiles.kind(made) == kind, "\(f)")
        }
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("export", ["paths": [.string(p.path)], "maximize_compatibility": true, "out": .string(d.path)]) }
        _ = try await Sandbox.call("hdr", ["photo": .string(p.path), "off": true])
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("render_preview", ["photo": .string(p.path), "view": "hdr"]) }
    }

    @Test func savesAnXMP() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        await #expect(throws: (any Error).self) { _ = try await Sandbox.call("save_xmp", ["photo": .string(p.path)]) }
        _ = try await Sandbox.call("hdr", ["photo": .string(p.path), "limit": 3])
        let r = try await Sandbox.call("save_xmp", ["photo": .string(p.path)])
        let x = try #require(r["xmp"]?.string)
        #expect(XMPDevelop.settings(xmp: try Data(contentsOf: URL(fileURLWithPath: x)), isRAW: false)?.hdr.limit == 3)
    }
}
