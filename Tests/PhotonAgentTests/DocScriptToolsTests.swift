import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// File ▸ Scripts, Stack Mode and the rest of File ▸ Automate from the command line.
@Suite struct DocScriptToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func files(_ j: JSON) -> [String] { j["files"]?.array?.compactMap { ($0.string ?? $0["file"]?.string).map { URL(fileURLWithPath: $0).lastPathComponent } } ?? [] }

    @Test func statisticsAndStackMode() async throws {
        let dir = Sandbox.dir()
        let shots = (1...3).map { Sandbox.photo(dir, "shot\($0).jpg", w: 90, h: 60).path }
        let doc = dir.appendingPathComponent("stack").path
        let r = try await cli(["doc", "statistics", doc] + shots + ["--mode", "median"])
        #expect(r["layers"] == 3 && r["stackMode"] == "median" && r["doc"]?.string == doc + ".photon" && r["canvas"]?["width"] == 90)
        await #expect(throws: AgentError.self) { try await cli(["doc", "statistics", doc] + shots) }                 // it exists
        await #expect(throws: AgentError.self) { try await cli(["doc", "statistics", doc + "2", shots[0]]) }          // one is no stack
        #expect(!FileManager.default.fileExists(atPath: doc + "2.photon"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".statistics") }.isEmpty)
        let layer = try #require(r["layer"]?.string)
        func mode() throws -> StackMode? {
            guard case .image(let i)? = try DocumentPackage(directory: URL(fileURLWithPath: doc + ".photon")).read().layers.first?.content else { return nil }
            return i.stackMode
        }
        #expect(try mode() == .median)
        _ = try await cli(["doc", "stack-mode", doc + ".photon", layer, "standard-deviation"])
        #expect(try mode() == .standardDeviation)
        _ = try await cli(["doc", "stack-mode", doc + ".photon", layer, "none"])
        #expect(try mode() == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "stack-mode", doc + ".photon", layer, "average"]) }
    }

    @Test func imageProcessorAndLayerScripts() async throws {
        let dir = Sandbox.dir(), out = dir.appendingPathComponent("out")
        let photo = Sandbox.photo(dir, "one.jpg", w: 120, h: 80)
        var r = try await cli(["doc", "image-processor", photo.path, "--out", out.path, "--types", "jpeg,tiff", "--fit-jpeg", "60x60", "--quality", "12", "--lzw", "--copyright", "Nobody"])
        #expect(files(r) == ["one.jpg", "one.tif"] && r["done"] == 1)
        let s = try #require(CGImageSourceCreateWithURL(out.appendingPathComponent("JPEG/one.jpg") as CFURL, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(s, 0, nil))
        #expect(cg.width == 60 && cg.height == 40)
        r = try await cli(["doc", "image-processor", dir.path, "--out", out.path])
        #expect(files(r) == ["one-2.jpg"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "image-processor", photo.path, "--types", "gif"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "image-processor", photo.path, "--quality", "13"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "image-processor", photo.path, "--action", "No such action"]) }

        let doc = dir.appendingPathComponent("a.photon").path
        _ = try await cli(["doc", "new", doc, "--from", photo.path])
        _ = try await cli(["doc", "add-layer", doc, "--paint", "--name", "Nothing"])
        r = try await cli(["doc", "script", doc, "delete-empty-layers"])
        #expect(r["deleted"]?.array?.compactMap(\.string) == ["Nothing"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "script", doc, "load-files"]) }
    }

    @Test func pdfModeAndFit() async throws {
        let dir = Sandbox.dir()
        let photos = ["a.jpg", "b.jpg"].map { Sandbox.photo(dir, $0, w: 120, h: 80).path }
        let pdf = dir.appendingPathComponent("show").path
        let r = try await cli(["doc", "pdf-presentation", pdf] + photos + ["--include", "filename,extension", "--presentation", "--advance", "2", "--transition", "wipe-down", "--background", "black"])
        #expect(r["pages"] == 2 && CGPDFDocument(URL(fileURLWithPath: pdf + ".pdf") as CFURL)?.numberOfPages == 2)
        await #expect(throws: AgentError.self) { try await cli(["doc", "pdf-presentation", pdf] + photos) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "pdf-presentation", pdf + "2"] + photos + ["--transition", "dissolve"]) }

        let doc = dir.appendingPathComponent("a.photon").path
        _ = try await cli(["doc", "new", doc, "--from", photos[0]])
        var j = try await cli(["doc", "fit-image", doc, "60", "60"])
        #expect(j["changed"] == true && j["canvas"]?["width"] == 60 && j["canvas"]?["height"] == 40)
        j = try await cli(["doc", "fit-image", doc, "600", "600", "--dont-enlarge"])
        #expect(j["changed"] == false && j["canvas"]?["width"] == 60)
        j = try await cli(["doc", "conditional-mode", doc, "--source", "cmyk,lab", "--target", "grayscale"])
        #expect(j["changed"] == false)
        j = try await cli(["doc", "conditional-mode", doc, "--source", "all", "--target", "grayscale"])
        #expect(j["changed"] == true)
        #expect(try DocumentPackage(directory: URL(fileURLWithPath: doc)).read().canvas.isGray)
        await #expect(throws: AgentError.self) { try await cli(["doc", "conditional-mode", doc, "--source", "all", "--target", "duotone"]) }
    }

    @Test func lensCorrectionBatch() async throws {
        let (_, _, profiles, _) = try await DocLensProfileToolsTests().setup()
        let dir = profiles.deletingLastPathComponent(), out = dir.appendingPathComponent("corrected"), shot = dir.appendingPathComponent("shot.jpg"), plain = dir.appendingPathComponent("plain.jpg")
        let bytes = try Data(contentsOf: shot)
        let r = try await cli(["doc", "lens-correction", shot.path, plain.path, "--out", out.path, "--type", "tiff", "--profile-dir", profiles.path, "--no-auto-scale", "--edge", "black"])
        #expect(files(r) == ["shot.tif"] && r["files"]?.array?.first?["profile"] == "Photon (Testco TL 20mm F2)")
        #expect(r["failed"]?.array?.count == 1)                                          // plain.jpg names no lens
        #expect(try Data(contentsOf: shot) == bytes)
        func pixels(_ u: URL) throws -> [UInt8] {
            let s = try #require(CGImageSourceCreateWithURL(u as CFURL, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(s, 0, nil))
            #expect(cg.width == 96 && cg.height == 64)
            let c = CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 384, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 96, height: 64))
            return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: 384 * 64))
        }
        let a = try pixels(shot), b = try pixels(out.appendingPathComponent("shot.tif"))
        #expect(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } > 96 * 64)        // it did something
        await #expect(throws: AgentError.self) { try await cli(["doc", "lens-correction", plain.path, "--out", out.path, "--profile-dir", profiles.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "lens-correction", shot.path, "--out", plain.path]) }
    }

    /// A document in black ink alone: its pictures in the PDF and the corrected TIFF are CMYK, and black.
    @Test func printDocumentsKeepTheirInks() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("ink.photon"), pdf = dir.appendingPathComponent("ink.pdf"), out = dir.appendingPathComponent("corrected")
        try InkSweep.document(doc, 96, 64, lab: false, layers: false) { x, _ in 0.2 + Double(x) / 200 }
        _ = try await cli(["doc", "pdf-presentation", pdf.path, doc.path])
        let file = try #require(CGPDFDocument(pdf as CFURL)), page = try #require(file.page(at: 1)?.dictionary)
        defer { withExtendedLifetime(file) {} }                                             // its dictionaries go with it
        var res: CGPDFDictionaryRef?, xs: CGPDFDictionaryRef?
        #expect(CGPDFDictionaryGetDictionary(page, "Resources", &res))
        _ = try #require(res)
        #expect(CGPDFDictionaryGetDictionary(res!, "XObject", &xs))
        final class Found { var s: CGPDFStreamRef? }
        let found = Found()
        CGPDFDictionaryApplyFunction(try #require(xs), { _, o, p in
            var s: CGPDFStreamRef?
            if CGPDFObjectGetValue(o, .stream, &s) { Unmanaged<Found>.fromOpaque(p!).takeUnretainedValue().s = s }
        }, Unmanaged.passUnretained(found).toOpaque())
        var f = CGPDFDataFormat.raw
        let stream = try #require(found.s), data = try #require(CGPDFStreamCopyData(stream, &f)) as Data
        #expect(f == .jpegEncoded)
        let jpeg = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(jpeg.colorSpace?.model == .cmyk)

        // corrected with a profile given by its file: the document names no camera
        let lcp = dir.appendingPathComponent("20.lcp")
        try DocLensProfileToolsTests.lcp(lens: "TL 20mm F2", pretty: "Testco TL 20mm F2", profile: "Photon (Testco TL 20mm F2)", k1: -0.2).write(to: lcp, atomically: true, encoding: .utf8)
        _ = try await cli(["doc", "lens-correction", doc.path, "--out", out.path, "--type", "tiff", "--profile", lcp.path])
        let back = dir.appendingPathComponent("back.photon")
        _ = try await cli(["doc", "new", back.path, "--from", out.appendingPathComponent("ink.tif").path])
        let read = try DocumentPackage(directory: back).read(), faults = try InkSweep.faults(back, lab: false)
        #expect(read.canvas.isCMYK && faults == [])
    }
}
