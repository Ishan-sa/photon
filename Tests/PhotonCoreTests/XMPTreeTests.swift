import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// What an .xmp sidecar says beyond the sliders: read the way a catalog's settings are.
@Suite struct XMPTreeTests {
    private func packet(_ attributes: String, _ inside: String = "", orientation: Int? = nil) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:tiff="http://ns.adobe.com/tiff/1.0/" \(orientation.map { "tiff:Orientation=\"\($0)\"" } ?? "")
        \(attributes)>\(inside)</rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)
    }
    private func converted(_ d: Data, shown: Int = 1) throws -> LightroomDevelop.Result {
        let meta = try #require(CGImageMetadataCreateFromXMPData(d as CFData))
        return try #require(LightroomDevelop.convert(XMPDevelop.tree(meta), photo: .init(isRAW: true, width: 6000, height: 4000, shown: shown, file: shown)))
    }
    private let mask = """
    <crs:MaskGroupBasedCorrections><rdf:Seq><rdf:li><rdf:Description crs:What="Correction" crs:CorrectionAmount="1" crs:CorrectionActive="true" crs:CorrectionName="Sky"
     crs:LocalExposure2012="0.25" crs:LocalCurveRefineSaturation="100"><crs:CorrectionMasks><rdf:Seq><rdf:li crs:What="Mask/Gradient" crs:MaskActive="true" crs:MaskName="Linear Gradient 1"
     crs:MaskBlendMode="0" crs:MaskInverted="false" crs:MaskValue="1" crs:ZeroX="0.5" crs:ZeroY="0.4" crs:FullX="0.5" crs:FullY="0.1"/></rdf:Seq></crs:CorrectionMasks></rdf:Description></rdf:li></rdf:Seq></crs:MaskGroupBasedCorrections>
    """

    @Test func theTreeIsTheCatalogsTable() throws {
        let meta = try #require(CGImageMetadataCreateFromXMPData(packet(#"crs:Exposure2012="+0.50""#, mask) as CFData))
        let t = XMPDevelop.tree(meta)
        #expect(t["Exposure2012"]?.string == "+0.50")
        let c = try #require(t["MaskGroupBasedCorrections"]?.array.first)
        #expect(c["CorrectionActive"] == .bool(true) && c["CorrectionName"]?.string == "Sky")
        let m = try #require(c["CorrectionMasks"]?.array.first)
        #expect(m["What"]?.string == "Mask/Gradient" && m["MaskInverted"] == .bool(false) && m["ZeroX"]?.string == "0.5")
    }

    @Test func masksCurvesAndGradingCome() throws {
        let curve = "<crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>64, 50</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>"
        let s = try converted(packet(#"crs:Exposure2012="+0.50" crs:ProcessVersion="15.4" crs:SplitToningShadowHue="220" crs:SplitToningShadowSaturation="15" crs:ColorGradeBlending="50""#, mask + curve)).settings
        #expect(s.light.exposure == 0.5)
        #expect(s.layers.count == 1 && s.layers.first?.name == "Sky")
        #expect(s.toneCurve.rgb.count == 3 && s.toneCurve.rgb[1].x == 64 && s.toneCurve.rgb[1].y == 50)
        #expect(s.colorGrading.shadows.hue == 220 && s.colorGrading.shadows.saturation == 15)
        // the same settings written as a catalog's table give the same
        let same = try #require(LightroomDevelop.convert("""
        s = { Exposure2012 = 0.5, ProcessVersion = "15.4", SplitToningShadowHue = 220, SplitToningShadowSaturation = 15, ColorGradeBlending = 50, ToneCurvePV2012 = { 0, 0, 64, 50, 255, 255 } }
        """, photo: .init(isRAW: true, width: 6000, height: 4000))).settings
        #expect(same.toneCurve == s.toneCurve && same.colorGrading == s.colorGrading && same.light == s.light)
    }

    @Test func aSidecarBesideAPhotoBringsThem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xmptree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("a.jpg")
        let d = try #require(CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(d, TestImages.cgImage(60, 40) { _, _ in (90, 90, 90) }, nil)
        #expect(CGImageDestinationFinalize(d))
        try packet(#"crs:Exposure2012="+0.50" crs:HasCrop="True" crs:CropLeft="0.1" crs:CropTop="0.1" crs:CropRight="0.9" crs:CropBottom="0.9" crs:CropAngle="3""#, mask)
            .write(to: dir.appendingPathComponent("a.xmp"))
        let s = try #require(XMPDevelop.settings(for: photo))
        #expect(s.layers.count == 1 && s.light.exposure == 0.5 && !s.crop.isFull)
        // a finished picture's own settings are still left alone
        try packet(#"crs:Exposure2012="+0.50" crs:AlreadyApplied="True""#, mask).write(to: dir.appendingPathComponent("a.xmp"))
        #expect(XMPDevelop.settings(for: photo) == nil)
    }

    @Test func lightroomsWhiteBalanceIsTheDecodersNumbers() throws {
        // As Shot on Sony files: what Lightroom calls it, and what the decoder does
        for (k, t, dk, dt) in [(3150.0, 13.0, 3369.0, 13.8), (3850, 19, 4051, 14.6), (4500, 27, 4708, 23.1), (5300, 40, 5612, 37.2), (6300, 12, 6753, 3.2)] {
            let w = AdobeWhiteBalance.decoder(kelvin: k, tint: t)
            #expect(abs(1e6 / w.kelvin - 1e6 / dk) < 6 && abs(w.tint - dt) < 5, "\(k) \(t)")
        }
        let s = try converted(packet(#"crs:WhiteBalance="Custom" crs:Temperature="4493" crs:Tint="+33""#)).settings
        let w = AdobeWhiteBalance.decoder(kelvin: 4493, tint: 33)
        #expect(s.light.whiteBalance.kelvin == w.kelvin && s.light.whiteBalance.tint == w.tint)
        #expect(try converted(packet(#"crs:WhiteBalance="As Shot" crs:Temperature="4493" crs:Tint="+33""#)).settings.light.whiteBalance.kelvin == nil)
    }

    /// A brush the way Lightroom Classic writes it now: a container with its strokes inside.
    private func brush(_ flags: String, erased: Bool = true) -> String {
        func stroke(_ x: String, _ value: String) -> String {
            #"<rdf:li><rdf:Description crs:What="Mask/Paint" crs:MaskActive="true" crs:MaskBlendMode="0" crs:MaskInverted="false" crs:MaskValue="\#(value)" crs:Radius="0.1" crs:Flow="1" crs:CenterWeight="0"><crs:Dabs><rdf:Seq><rdf:li>d \#(x) 0.2</rdf:li><rdf:li>r 0.101</rdf:li><rdf:li>d \#(x) 0.3</rdf:li></rdf:Seq></crs:Dabs></rdf:Description></rdf:li>"#
        }
        return """
        <crs:MaskGroupBasedCorrections><rdf:Seq><rdf:li><rdf:Description crs:What="Correction" crs:CorrectionAmount="1" crs:CorrectionActive="true" crs:CorrectionName="Mask 1" crs:LocalExposure2012="0.25">
        <crs:CorrectionMasks><rdf:Seq><rdf:li><rdf:Description crs:What="Mask/Aggregate" crs:MaskActive="true" crs:MaskName="Brush 1" \(flags)><crs:Masks><rdf:Seq>\(stroke("0.2", "1"))\(erased ? stroke("0.25", "0") : stroke("0.6", "1"))</rdf:Seq></crs:Masks></rdf:Description></rdf:li></rdf:Seq></crs:CorrectionMasks>
        </rdf:Description></rdf:li></rdf:Seq></crs:MaskGroupBasedCorrections>
        """
    }

    @Test func aBrushInItsContainerComes() throws {
        let r = try converted(packet("", brush(#"crs:MaskBlendMode="0" crs:MaskInverted="false" crs:MaskValue="1""#)))
        let items = try #require(r.settings.layers.first?.mask?.items)
        #expect(r.settings.layers.count == 1 && items.map(\.op) == [.add, .subtract] && items.allSatisfy { !$0.inverted })
        guard case .stroke(let s) = items[0].shape else { Issue.record("not a stroke"); return }
        #expect(s.points.count == 2 && abs(s.points[0].x - 0.2) < 1e-6 && s.opacity == 1)
        #expect(!r.dropped.contains { $0.hasPrefix("Mask") })
    }

    @Test func anInvertedOrIntersectedBrushIsOneBrush() throws {
        let i = try #require(try converted(packet("", brush(#"crs:MaskBlendMode="0" crs:MaskInverted="true" crs:MaskValue="1""#))).settings.layers.first?.mask?.items)
        #expect(i.map(\.op) == [.add, .add] && i.allSatisfy(\.inverted) && i.map(\.erases) == [false, true])
        let j = try #require(try converted(packet("", brush(#"crs:MaskBlendMode="1" crs:MaskInverted="false" crs:MaskValue="1""#, erased: false))).settings.layers.first?.mask?.items)
        #expect(j.map(\.op) == [.subtract, .subtract] && j.allSatisfy(\.inverted))
    }
}
