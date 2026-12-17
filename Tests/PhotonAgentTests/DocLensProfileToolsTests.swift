import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonAgent
@testable import PhotonCore

/// `doc lens-profiles` / photon_doc_lens_profiles and the profile options of `doc filter … lens-correction`.
@Suite struct DocLensProfileToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.canHaveSmartFilters })
    }

    /// A one-entry profile (attribute form).
    static func lcp(lens: String, pretty: String, profile: String, k1: Double, raw: Bool = false) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
           <photoshop:CameraProfiles>
            <rdf:Seq>
             <rdf:li>
              <rdf:Description stCamera:Make="Testco" stCamera:Model="Testcam X1" stCamera:CameraRawProfile="\(raw ? "True" : "False")"
               stCamera:Lens="\(lens)" stCamera:LensPrettyName="\(pretty)" stCamera:CameraPrettyName="Testco Testcam X1"
               stCamera:ProfileName="\(profile)" stCamera:ImageWidth="96" stCamera:ImageLength="64" stCamera:FocalLength="20"
               stCamera:FocusDistance="5" stCamera:ApertureValue="4">
               <stCamera:PerspectiveModel stCamera:Version="2" stCamera:FocalLengthX="0.7" stCamera:FocalLengthY="0.7"
                stCamera:ImageXCenter="0.5" stCamera:ImageYCenter="0.5" stCamera:RadialDistortParam1="\(k1)">
                <stCamera:VignetteModel stCamera:FocalLengthX="0.7" stCamera:FocalLengthY="0.7" stCamera:VignetteModelParam1="-0.3"/>
               </stCamera:PerspectiveModel>
              </rdf:Description>
             </rdf:li>
            </rdf:Seq>
           </photoshop:CameraProfiles>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    /// Profiles in a folder of their own, and a document from a photo shot with the 20 mm.
    func setup() async throws -> (doc: URL, name: String, profiles: URL, extra: URL) {
        let dir = Sandbox.dir()
        let profiles = dir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        try Self.lcp(lens: "TL 20mm F2", pretty: "Testco TL 20mm F2", profile: "Photon (Testco TL 20mm F2)", k1: -0.2)
            .write(to: profiles.appendingPathComponent("20.lcp"), atomically: true, encoding: .utf8)
        try Self.lcp(lens: "TL 20mm F2", pretty: "Testco TL 20mm F2", profile: "Photon (Testco TL 20mm F2) - RAW", k1: -0.25, raw: true)
            .write(to: profiles.appendingPathComponent("20 raw.lcp"), atomically: true, encoding: .utf8)
        try Self.lcp(lens: "TL 85mm F1.4", pretty: "Testco TL 85mm F1.4, Mark II", profile: "Photon (Testco TL 85mm F1.4, Mark II)", k1: 0.05)
            .write(to: profiles.appendingPathComponent("85.lcp"), atomically: true, encoding: .utf8)
        let extra = dir.appendingPathComponent("loose.lcp")
        try Self.lcp(lens: "Loose 10mm", pretty: "Loose 10mm", profile: "Loose profile", k1: 0.1).write(to: extra, atomically: true, encoding: .utf8)
        // the photo, with its camera and lens in EXIF
        let plain = Sandbox.photo(dir, "plain.jpg", w: 96, h: 64)
        let src = CGImageSourceCreateWithURL(plain as CFURL, nil)!
        let photo = dir.appendingPathComponent("shot.jpg")
        let d = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, CGImageSourceCreateImageAtIndex(src, 0, nil)!, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TESTCO", kCGImagePropertyTIFFModel: "Testcam X1"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "TL 20mm F2", kCGImagePropertyExifFocalLength: 20.0,
                                             kCGImagePropertyExifFNumber: 4.0],
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        let url = URL(fileURLWithPath: try #require(try await cli(["doc", "new", "--from", photo.path])["doc"]?.string))
        return (url, try layer(url).name, profiles, extra)
    }

    @Test func listsTheMatchingProfiles() async throws {
        let s = try await setup()
        let r = try await cli(["doc", "lens-profiles", s.doc.path, s.name, "85", "--dir", s.profiles.path])
        #expect(r["photo"]?["lens"] == "TL 20mm F2" && r["photo"]?["focalLength"] == 20)
        #expect(r["installed"] == 3)
        let matched = try #require(r["matched"]?.array)
        #expect(matched.count == 2 && matched[0]["name"] == "Photon (Testco TL 20mm F2)" && matched[0]["raw"] == false)
        #expect(matched[0]["reason"] == "lens and camera")
        #expect(r["auto"]?["name"] == "Photon (Testco TL 20mm F2)")
        #expect(r["search"]?.array?.first?["lens"] == "Testco TL 85mm F1.4, Mark II")
        #expect(r["note"]?.string?.contains("profile=auto picks Testco TL 20mm F2") == true)
        // no profiles at all
        let none = try await cli(["doc", "lens-profiles", s.doc.path, s.name, "--dir", Sandbox.dir().path])
        #expect(none["installed"] == 0 && none["auto"] == .null && none["note"]?.string?.contains("No lens profiles found") == true)
        // the MCP tool takes the same arguments
        let m = try await Sandbox.call("photon_doc_lens_profiles", ["doc": .string(s.doc.path), "layer": .string(s.name), "dir": .string(s.profiles.path)])
        #expect(m["auto"]?["name"] == "Photon (Testco TL 20mm F2)")
    }

    @Test func addsAndChangesAProfile() async throws {
        let s = try await setup()
        // profile=auto with the checkboxes, beside Custom keys
        var r = try await cli(["doc", "filter", s.doc.path, s.name, "add", "lens-correction",
                               "profile=auto profile-dir=\(s.profiles.path) geometric=on ca=off vignette-profile=on auto-scale=off", "distortion=4"])
        var p = try #require(r["filters"]?.array?.first?["profile"])
        #expect(p["name"] == "Photon (Testco TL 20mm F2)" && p["automatic"] == true && p["ca"] == false && p["autoScale"] == false)
        #expect(p["corrects"]?.array == ["geometric distortion", "vignette"])
        #expect(p["focalLength"] == 20 && p["fNumber"] == 4)
        var f = try layer(s.doc).filters[0]
        #expect(f.value("distortion") == 4 && abs((f.lensProfile?.distortion?.k1 ?? 0) + 0.2) < 1e-9)
        // a profile by name (spaces and commas kept), quoted or not; the checkboxes stay
        r = try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=Photon (Testco TL 85mm F1.4, Mark II)", "profile-dir=\(s.profiles.path)"])
        p = try #require(r["filters"]?.array?.first?["profile"])
        #expect(p["lens"] == "Testco TL 85mm F1.4, Mark II" && p["automatic"] == false && p["ca"] == false)
        r = try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=\"Photon (Testco TL 20mm F2) - RAW\" profile-dir=\(s.profiles.path)"])
        #expect(r["filters"]?.array?.first?["profile"]?["raw"] == true)
        #expect(r["filters"]?.array?.first?["profile"]?["notes"]?.array?.first?.string?.contains("raw files") == true)
        // Load Profile…: a file
        r = try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=\(s.extra.path)", "geometric=off"])
        p = try #require(r["filters"]?.array?.first?["profile"])
        #expect(p["name"] == "Loose profile" && p["geometric"] == false && p["file"] == "loose.lcp")
        // MCP: an object
        _ = try await Sandbox.call("photon_doc_filter", ["doc": .string(s.doc.path), "layer": .string(s.name), "action": "set", "kind": "1",
                                                         "set": ["profile": "auto", "profile-dir": .string(s.profiles.path), "ca": "on"]])
        f = try layer(s.doc).filters[0]
        #expect(f.lensProfile?.profileName == "Photon (Testco TL 20mm F2)" && f.lensProfile?.chromatic == true && f.lensProfile?.geometric == false)
        // none, then switches without a profile are an error
        _ = try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=none"])
        #expect(try layer(s.doc).filters[0].lensProfile == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "geometric=on"]) }
        await #expect(throws: AgentError.self) {
            try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=Nothing Like It", "profile-dir=\(s.profiles.path)"])
        }
    }

    @Test func autoNeedsAPhotoWithLensData() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "bare.jpg", w: 96, h: 64)
        let url = URL(fileURLWithPath: try #require(try await cli(["doc", "new", "--from", photo.path])["doc"]?.string))
        let name = try layer(url).name
        let profiles = dir.appendingPathComponent("p", isDirectory: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        try Self.lcp(lens: "TL 20mm F2", pretty: "Testco TL 20mm F2", profile: "Photon (Testco TL 20mm F2)", k1: -0.2)
            .write(to: profiles.appendingPathComponent("20.lcp"), atomically: true, encoding: .utf8)
        do {
            _ = try await cli(["doc", "filter", url.path, name, "add", "lens-correction", "profile=auto", "profile-dir=\(profiles.path)"])
            Issue.record("auto should fail without camera data")
        } catch let AgentError.badArgument(m) {
            #expect(m.contains("no camera or lens information"))
        }
        // a profile by name still works (a centred, unrotated frame)
        let r = try await cli(["doc", "filter", url.path, name, "add", "lens-correction", "profile=Photon (Testco TL 20mm F2)", "profile-dir=\(profiles.path)"])
        #expect(r["filters"]?.array?.first?["profile"]?["name"] == "Photon (Testco TL 20mm F2)")
    }

    @Test func theProfileRendersInTheExport() async throws {
        let s = try await setup()
        let plainOut = Sandbox.dir().appendingPathComponent("plain.png"), lensOut = Sandbox.dir().appendingPathComponent("lens.png")
        _ = try await cli(["doc", "filter", s.doc.path, s.name, "add", "lens-correction", "edge=transparency"])
        _ = try await cli(["doc", "export", s.doc.path, "--out", plainOut.path])
        _ = try await cli(["doc", "filter", s.doc.path, s.name, "set", "1", "profile=Loose profile", "profile-dir=\(s.extra.deletingLastPathComponent().path)",
                           "auto-scale=off"])
        _ = try await cli(["doc", "export", s.doc.path, "--out", lensOut.path])
        func alpha(_ u: URL, _ x: Int, _ y: Int) -> UInt8 {
            let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(u as CFURL, nil)!, 0, nil)!
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
            return px[3]
        }
        // the loose profile is a pincushion lens (k1 > 0): without Auto Scale its fix leaves the corners empty
        #expect(alpha(plainOut, 1, 1) == 255 && alpha(lensOut, 1, 1) < 30 && alpha(lensOut, 48, 32) == 255)
    }
}
