import CoreImage
import Foundation
import Testing
@testable import PhotonCore

private let table: [Double] = [0, 96, 256, 512, 896, 1408, 2048, 2816, 3744, 4960, 6304, 7584, 8832, 9984, 11040, 12096]

/// The start of a Sony RAW: an IFD whose SubIFD holds the vignetting table.
private func arw(_ steps: [Double], little: Bool = true, count: Int = 17) -> Data {
    var d = Data()
    func u16(_ v: Int) { let x = UInt16(truncatingIfNeeded: v); d.append(contentsOf: little ? [UInt8(x & 255), UInt8(x >> 8)] : [UInt8(x >> 8), UInt8(x & 255)]) }
    func u32(_ v: Int) { if little { u16(v & 0xFFFF); u16(v >> 16) } else { u16(v >> 16); u16(v & 0xFFFF) } }
    d.append(contentsOf: little ? [0x49, 0x49] : [0x4D, 0x4D]); u16(42); u32(8)
    u16(1); u16(0x014A); u16(4); u32(1); u32(26); u32(0)                       // 8…26
    u16(1); u16(0x7032); u16(8); u32(count); u32(44); u32(0)                    // 26…44
    u16(16); steps.forEach { u16(Int($0)) }
    return d
}

@Suite struct LensShadingTests {
    @Test func theTableIsReadFromTheFile() {
        #expect(LensShading.sonySteps(arw(table)) == table)
        #expect(LensShading.sonySteps(arw(table, little: false)) == table)
    }

    @Test func aDamagedOrOtherFileHasNone() {
        #expect(LensShading.sonySteps(Data()) == nil)
        #expect(LensShading.sonySteps(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0])) == nil)
        #expect(LensShading.sonySteps(arw(table, count: 9)) == nil)
        let whole = arw(table)
        for n in stride(from: 0, to: whole.count, by: 3) { #expect(LensShading.sonySteps(whole.prefix(n)) == nil) }
        #expect(LensShading(steps: Array(repeating: 0, count: 16)) == nil)            // nothing to give back
        #expect(LensShading(steps: [1, 2, 3]) == nil)
    }

    @Test func theAmountGrowsTowardsTheCornerAndScales() throws {
        let s = try #require(LensShading(steps: table))
        #expect(s.stops(at: 0) == 0)
        // about what Lightroom's JPEGs of a 14 mm picture show: 0.4 stops at 0.59 of the way out, 0.92 at 0.81, 1.39 at 0.95
        #expect(abs(s.stops(at: 0.588) - 0.40) < 0.04)
        #expect(abs(s.stops(at: 0.81) - 0.92) < 0.06)
        #expect(abs(s.stops(at: 0.95) - 1.39) < 0.16)
        #expect(abs(s.stops(at: 0.8, amount: 200) - 2 * s.stops(at: 0.8)) < 1e-9)
        #expect(s.filter(amount: 0) == nil)
    }

    @Test func theFilterDoesWhatTheNumbersSay() throws {
        let s = try #require(LensShading(steps: table)), w = 300, h = 200
        let grey = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let f = try #require(s.filter(amount: 100))
        f.setValue(grey, forKey: kCIInputImageKey)
        let out = try #require(f.outputImage)
        #expect(out.extent == grey.extent)
        let p = TestImages.pixels(out), q = TestImages.pixels(grey)
        for (x, y) in [(150, 100), (75, 50), (20, 15), (299, 199), (0, 100)] {
            let r = hypot(Double(x) + 0.5 - 150, Double(y) + 0.5 - 100) / hypot(150, 100), i = (y * w + x) * 4
            #expect(abs(log2(Double(p.p[i] / q.p[i])) - s.stops(at: r)) < 0.02, "\(x),\(y)")
        }
    }

    @Test func editsSavedBeforeItKeepTheirLook() throws {
        #expect(LensParams().shading == 100)
        let old = try JSONDecoder().decode(LensParams.self, from: Data(#"{"profile":true,"vignetting":10}"#.utf8))
        #expect(old.shading == 0 && old.vignetting == 10)
        let new = try JSONDecoder().decode(LensParams.self, from: JSONEncoder().encode(LensParams()))
        #expect(new == LensParams())
        var off = LensParams(); off.profile = false
        #expect(off.shading == 0)
    }

    @Test func anOldPresetLeavesItOn() throws {
        struct K: CodingKey { var stringValue: String; var intValue: Int? { nil }; init(stringValue s: String) { stringValue = s }; init?(intValue: Int) { nil } }
        struct P: Decodable { let lens: LensParams; init(from d: Decoder) throws { lens = LensParams.inPreset(try d.container(keyedBy: K.self), K(stringValue: "lens")) } }
        func lens(_ s: String) throws -> LensParams { try JSONDecoder().decode(P.self, from: Data(s.utf8)).lens }
        #expect(try lens(#"{"lens":{"profile":true,"distortion":5}}"#).profileVignetting == 100)
        #expect(try lens(#"{"lens":{"profileVignetting":30}}"#).profileVignetting == 30)
        #expect(try lens("{}") == LensParams())
    }

    @Test func lightroomsOwnSettingsForItAreRead() throws {
        func xmp(_ a: String) -> Data {
            Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(a)/></rdf:RDF></x:xmpmeta>
            """.utf8)
        }
        let on = try #require(XMPDevelop.settings(xmp: xmp(#"crs:LensProfileEnable="1" crs:LensProfileVignettingScale="160""#), isRAW: true))
        #expect(on.lens.profile && on.lens.profileVignetting == 160)
        let off = try #require(XMPDevelop.settings(xmp: xmp(#"crs:LensProfileEnable="0""#), isRAW: true))
        #expect(!off.lens.profile)
    }
}
