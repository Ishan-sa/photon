import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// An exported file holds the photo's colours as its profile's numbers, says which profile that
/// is, and has the depth that was asked for.
struct PhotoExportTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var format: ExportOptions.Format, profile: ExportOptions.ColorProfile, bits: Int
        var testDescription: String { "\(format.label) \(profile.label) \(bits)" }
    }
    static let cases: [Case] = ExportOptions.Format.allCases.flatMap { f in
        ExportOptions.ColorProfile.allCases.flatMap { p in (f.isLossy ? [8] : [8, 16]).map { Case(format: f, profile: p, bits: $0) } }
    }
    /// ProPhoto numbers: a grey, two colours outside sRGB, one inside every profile.
    static let patches = [[0.5, 0.5, 0.5], [0.3, 0.7, 0.3], [0.7, 0.25, 0.15], [0.45, 0.4, 0.35]]

    /// The file's own numbers, 0…1, with no colour management, and its image.
    static func numbers(_ url: URL) throws -> (cg: CGImage, at: (Int, Int) -> [Double]) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = cg.width, h = cg.height
        var px = [Float](repeating: 0, count: w * h * 4)
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
            .render(CIImage(cgImage: cg, options: [.colorSpace: NSNull()]), toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: nil)
        return (cg, { x, y in (0..<3).map { Double(px[(y * w + x) * 4 + $0]) } })
    }

    static func export(_ src: SourceImage, _ o: ExportOptions, _ e: EditSettings = EditSettings(), dir: URL) async throws -> URL {
        let name = "out-\(UUID().uuidString).\(o.format.fileExtension)"
        let x = try Exporter(options: o), job = ExportJob(item: PhotoItem(master: src.url), settings: e)
        let r = await Exporter.onItsOwnThread { x.export(job, name: name, to: dir) }
        #expect(r.error == nil, "\(r.error ?? "")")
        return dir.appendingPathComponent(name)
    }

    @Test(arguments: cases)
    func numbersProfileAndDepth(_ c: Case) async throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = try PhotoColours.picture(256, 64, dir: dir) { x, _ in Self.patches[x / 64] }
        var o = ExportOptions(); o.format = c.format; o.colorProfile = c.profile; o.bitDepth = c.bits; o.quality = 100
        let (cg, at) = try Self.numbers(try await Self.export(src, o, dir: dir))
        #expect(DocColorSpace.matching(cg.colorSpace) == c.profile.space, "\(String(describing: cg.colorSpace))")
        #expect(cg.bitsPerComponent == c.bits)
        for (i, p) in Self.patches.enumerated() {
            // what Core Graphics says these ProPhoto numbers are in the file's profile
            let want = try #require(CGColor(colorSpace: PhotoColours.proPhoto, components: p.map { CGFloat($0) } + [1])?
                .converted(to: c.profile.space.cgSpace, intent: .relativeColorimetric, options: nil)?.components).prefix(3).map(Double.init)
            let got = at(i * 64 + 32, 32)
            let slack = c.format.isLossy ? 0.016 : c.bits == 16 ? 0.0025 : 0.0045
            #expect(zip(got, want).allSatisfy { abs($0 - $1) < slack }, "\(p) is \(got), not \(want)")
        }
    }

    /// A smooth sky in, a smooth sky out: every level the depth has, one step at a time.
    @Test(arguments: cases)
    func aSmoothSkyHasNoBands(_ c: Case) async throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = try PhotoColours.picture(1024, 64, dir: dir) { x, _ in let t = Double(x) / 1023; return [0.35 + 0.2 * t, 0.45 + 0.2 * t, 0.65 + 0.2 * t] }
        var o = ExportOptions(); o.format = c.format; o.colorProfile = c.profile; o.bitDepth = c.bits; o.quality = 95
        var e = EditSettings(); e.light.contrast = 10; e.light.exposure = 0.1
        let (_, at) = try Self.numbers(try await Self.export(src, o, e, dir: dir))
        let row = (0..<1024).map { at($0, 32)[2] }
        var jump = 0.0, levels = Set<Int>()
        for i in 1..<1024 { jump = max(jump, abs(row[i] - row[i - 1])); levels.insert(Int((row[i] * 65535).rounded())) }
        let range = row.max()! - row.min()!
        if c.bits == 16 {
            #expect(jump < 2.5 * range / 1023 && levels.count > 600, "\(levels.count) levels, a step of \(jump * 65535)")
        } else {
            #expect(jump < (c.format.isLossy ? 3.2 : 1.1) / 255, "a step of \(jump * 255) levels")
            #expect(Double(levels.count) > range * 255 * 0.85, "\(levels.count) of \(range * 255) levels")
        }
    }

    @Test func settingsSavedBeforeBitDepthStillLoad() throws {
        var o = ExportOptions(); o.quality = 77
        var j = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(o)) as? [String: Any])
        j["bitDepth"] = nil
        #expect(try JSONDecoder().decode(ExportOptions.self, from: JSONSerialization.data(withJSONObject: j)) == o)
    }
}
