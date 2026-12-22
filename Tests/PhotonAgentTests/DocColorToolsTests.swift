import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Color Lookup, Shadows/Highlights, Replace Color, Match Color, Equalize and Sky Replacement
/// from the command line and MCP.
@Suite struct DocColorToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// A document whose Background is `photo`, as pixels.
    func document(_ photo: URL) async throws -> URL {
        let r = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r["doc"]?.string))
        let pkg = DocumentPackage(directory: url)
        var d = try pkg.read()
        let l = try #require(d.layers.first)
        let r0 = DocumentRenderer(package: pkg)
        let img = r0.render(d, scale: 1)
        let cg = try #require(CIContext().createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        let id = try pkg.addAsset(image: cg, format: .legacy)
        d.layers = [DocLayer(.image(ImageContent(assetID: id, pixelWidth: cg.width, pixelHeight: cg.height, transform: .centred(in: d.canvas))), name: l.name)]
        try pkg.write(d)
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    func pixel(_ url: URL, _ x: Int, _ y: Int) throws -> (Float, Float, Float) {
        let img = DocumentRenderer(package: DocumentPackage(directory: url)).render(try read(url), scale: 1)
        let p = CAImage(ciImage: img, rect: img.extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let i = (y * p.width + x) * 3
        return (p.rgb[i], p.rgb[i + 1], p.rgb[i + 2])
    }

    @Test func colorLookupAddsAndChangesALayer() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png"))
        // a 2-point cube that swaps red and blue
        let lut = dir.appendingPathComponent("Swap.cube")
        var text = "TITLE \"Swap\"\nLUT_3D_SIZE 2\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(b) \(g) \(r)\n" } } }
        try Data(text.utf8).write(to: lut)
        var r = try await cli(["doc", "color-lookup", url.path, lut.path])
        #expect(r["lut"]?.string?.hasPrefix("Swap") == true && r["title"] == "Swap")
        let id = try #require(r["added"]?.string)
        #expect(try read(url).allLayers.first { $0.id.uuidString == id }?.name == "Color Lookup 1")
        // the LUT is in the document: the file can go
        try FileManager.default.removeItem(at: lut)
        r = try await cli(["doc", "color-lookup", url.path, "--layer", id, "--dither", "false", "--data-order", "bgr"])
        #expect(r["changed"]?.string == id)
        guard case .adjustment(.colorLookup(let p))? = try read(url).allLayers.first(where: { $0.id.uuidString == id })?.content else { Issue.record("no Color Lookup"); return }
        #expect(!p.dither && p.dataOrder == .bgr)
        await #expect(throws: AgentError.self) { try await cli(["doc", "color-lookup", url.path]) }                       // no file
        let bad = dir.appendingPathComponent("bad.cube"); try Data("LUT_3D_SIZE 9999\n0 0 0".utf8).write(to: bad)
        await #expect(throws: AgentError.self) { try await cli(["doc", "color-lookup", url.path, bad.path]) }
        #expect(try read(url).layers.count == 2)                                                                          // refusals saved nothing
    }

    @Test func shadowsHighlightsIsAFilterThatCanBeChanged() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png"))
        let name = try #require(try read(url).layers.first?.name)
        let before = try pixel(url, 48, 32)                                                                               // the dark square
        _ = try await cli(["doc", "shadows-highlights", url.path, name, "--shadows", "60", "--shadow-radius", "4"])
        #expect(try pixel(url, 48, 32).0 > before.0 + 0.04)
        let r = try await cli(["doc", "shadows-highlights", url.path, name, "--shadows", "0", "--midtone", "10"])
        #expect(r["values"] != nil)
        let l = try #require(try read(url).layers.first)
        #expect(l.filters.map(\.kind) == [.shadowsHighlights], "a second call changes the filter instead of adding one")
        #expect(l.filters[0].value("shadows") == 0 && l.filters[0].value("midtone") == 10)
        await #expect(throws: AgentError.self) { try await cli(["doc", "shadows-highlights", url.path, name, "--shadows", "101"]) }
    }

    @Test func replaceMatchAndEqualizeChangePixels() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png", tint: (40, 0, 0)))
        let name = try #require(try read(url).layers.first?.name)
        // a smart object has to be rasterized first, and says so
        await #expect(throws: AgentError.self) { try await cli(["doc", "equalize", url.path, name]) }
        let before = try pixel(url, 5, 5)
        #expect(before.0 > before.2 + 0.08)
        _ = try await cli(["doc", "replace-color", url.path, name, "--at", "5,5", "--fuzziness", "120", "--hue", "-120", "--rasterize"])
        let after = try pixel(url, 5, 5)
        #expect(after.2 > after.0 + 0.04, "red turned to blue: \(after)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "replace-color", url.path, name, "--hue", "20"]) }  // no colour given

        // Match Color to a blue picture; its statistics saved and used again give the same
        let blue = Sandbox.photo(dir, "blue.png", tint: (-20, 0, 60)), stats = dir.appendingPathComponent("blue.json")
        let copy = dir.appendingPathComponent("copy.photon")
        try FileManager.default.copyItem(at: url, to: copy)
        let r = try await cli(["doc", "match-color", url.path, name, blue.path, "--save-statistics", stats.path])
        #expect(r["source"] == "blue.png")
        let a = try pixel(url, 90, 60)
        #expect(a.2 > a.0 + 0.1)
        _ = try await cli(["doc", "match-color", copy.path, name, "--load-statistics", stats.path])
        let b = try pixel(copy, 90, 60)
        #expect(abs(a.0 - b.0) < 0.01 && abs(a.2 - b.2) < 0.01)

        // Equalize: the range fills up; only inside the selection when there is one
        let left = try pixel(url, 2, 32)
        _ = try await cli(["doc", "equalize", url.path, name, "--selection", "rect:60,0,36,64"])
        #expect(abs(try pixel(url, 2, 32).0 - left.0) < 0.004)
        _ = try await cli(["doc", "equalize", url.path, name])
        #expect(try pixel(url, 48, 32).0 < 0.1 && pixel(url, 90, 63).2 > 0.9)
    }

    @Test func applyImageSeparatesFrequenciesAndMakesMasks() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png", tint: (30, 0, 10)))
        var d = try read(url)
        let r0 = DocumentRenderer(package: DocumentPackage(directory: url))
        try LayerRasterize.content(d.layers[0].id, in: &d, renderer: r0)
        d.layers[0].name = "Low"; d.layers[0].isBackground = false; d.layers[0].locks = LayerLocks()
        var high = DocumentLayerOps.freshCopy(d.layers[0]); high.name = "High"
        d.layers[0].filters = [SmartFilter(.gaussianBlur, ["radius": 6])]
        d.layers.append(high)
        try DocumentPackage(directory: url).write(d)
        let spots = [(5, 5), (48, 32), (40, 20), (90, 60), (30, 32)]
        let before = try spots.map { try pixel(url, $0.0, $0.1) }

        let r = try await cli(["doc", "apply-image", url.path, "High", "Low", "--blending", "subtract", "--scale", "2", "--offset", "128"])
        #expect(r["source"] == "Low" && r["blending"] == "Subtract")
        #expect(abs(try pixel(url, 5, 5).0 - 0.5) < 0.05, "the high layer alone is close to grey")
        _ = try await cli(["doc", "set", url.path, "High", "blend=linearLight"])
        do { _ = try await cli(["doc", "set", url.path, "High", "--blend", "linearLight"]); Issue.record("not refused") } catch { #expect("\(error)".contains("blend=<value>")) }
        for (s, b) in zip(spots, before) {
            let p = try pixel(url, s.0, s.1)
            #expect(abs(p.0 - b.0) < 0.014 && abs(p.1 - b.1) < 0.014 && abs(p.2 - b.2) < 0.014, "\(s): \(p) \(b)")
        }

        // a luminosity mask on High
        d = try read(url)
        d.update(high.id) { $0.mask = LayerMask(Mask(base: 1)) }
        d.savedSelections = [NamedSelection(name: "Left half", mask: DocumentSelection.rect(CGRect(x: 0, y: 0, width: 48, height: 64), canvas: d.size))]
        try DocumentPackage(directory: url).write(d)
        let m = try await cli(["doc", "apply-image", url.path, "High", "--channel", "red", "--blending", "normal", "--target", "mask"])
        #expect(m["target"] == "mask" && m["source"] == "Merged / Red")
        guard case .raster? = try read(url).layer(high.id)?.mask?.mask.items.first?.shape else { Issue.record("no mask image"); return }
        // a saved selection as a channel, and as the Mask…
        _ = try await cli(["doc", "apply-image", url.path, "High", "--channel", "left half", "--blending", "screen", "--mask-channel", "Left half", "--mask-invert", "--rasterize"])

        for bad in [["--channel", "cyan"], ["--blending", "hue"], ["--blending", "multiply", "--scale", "2"], ["--blending", "add", "--scale", "3"], ["--target", "alpha"],
                    ["--source", dir.appendingPathComponent("a.png").path]] {
            let was = try read(url)
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "apply-image", url.path, "High"] + bad) }
            #expect(try read(url) == was, "refusals save nothing")
        }
        await #expect(throws: AgentError.self) { try await cli(["doc", "apply-image", url.path, "Low", "--target", "mask"]) }       // no mask
    }

    /// Filter ▸ Blur Gallery from the command line, and on / off for a layer's switches.
    @Test func blurGalleryPinsAndOnOff() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png", tint: (30, 0, 10)))
        _ = try await cli(["doc", "filter", url.path, "#1", "add", "iris-blur"])
        #expect(try read(url).layers[0].filters.first?.blurGallery?.irises.count == 1, "opens with its pin")
        _ = try await cli(["doc", "filter", url.path, "#1", "set", "1", "pins=none", "field=20:80:0", "field=80:10:40", "bokeh=30"])
        let g = try #require(read(url).layers[0].filters.first?.blurGallery)
        #expect(g.irises.isEmpty && g.fields.map(\.blur) == [0, 40] && g.fields[1].x == 0.8)
        for (name, n) in [("spin-blur", 1), ("path-blur", 0)] {
            _ = try await cli(["doc", "filter", url.path, "#1", "add", name])
            #expect(try read(url).layers[0].filters.last?.blurGallery?.spins.count == n && read(url).layers[0].filters.last?.blurGallery?.paths.count == 1 - n)
        }
        _ = try await cli(["doc", "filter", url.path, "#1", "set", "3", "pins=none", "path=10:20:50:40c:90:20@30:200", "speed=120"])
        #expect(try read(url).layers[0].filters[2].blurGallery?.paths.first?.points.count == 3)
        await #expect(throws: (any Error).self) { try await cli(["doc", "filter", url.path, "#1", "set", "3", "path=10:20"]) }
        for (word, shown) in [("visible=off", false), ("visible=on", true), ("hidden=on", false), ("hidden=off", true)] {
            _ = try await cli(["doc", "set", url.path, "#1", word])
            #expect(try read(url).layers[0].visible == shown, "\(word)")
        }
    }

    @Test func calculationsMakesAChannelOrADocument() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png", tint: (30, 0, 10)))
        let r = try await cli(["doc", "calculations", url.path, "gray", "gray", "--invert2", "--name", "Midtones"])
        #expect(r["channel"] == "Midtones" && r["source1"] == "Merged / Gray" && r["blending"] == "Multiply")
        let s = try await cli(["doc", "calculations", url.path, "Midtones", "red", "--blending", "add", "--scale", "2"])
        #expect(s["channel"] == "Alpha 1")
        #expect(try read(url).savedSelections.map(\.name) == ["Midtones", "Alpha 1"])
        // the new channel is one Apply Image can read
        _ = try await cli(["doc", "apply-image", url.path, "#1", "--channel", "midtones", "--blending", "screen", "--rasterize"])
        let out = dir.appendingPathComponent("Grey.photon"), was = try read(url)
        let n = try await cli(["doc", "calculations", url.path, "red", "blue", "--out", out.path])
        #expect(n["doc"] == .string(out.path))
        let p = try pixel(out, 20, 20)
        #expect(abs(p.0 - p.1) < 0.01 && abs(p.1 - p.2) < 0.01, "grey: \(p)")
        #expect(try read(url) == was, "a new document leaves this one alone")
        for bad in [["cyan"], ["gray", "gray", "--blending", "darkerColor"], ["gray", "gray", "--scale", "2"], ["gray", "gray", "--name", "midtones"],
                    ["gray", "gray", "--out", out.path], ["gray", "gray", "--mask-channel", "nope"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "calculations", url.path] + bad) }
            #expect(try read(url) == was, "refusals save nothing")
        }
    }

    @Test func skyReplacementFromAFileAndTheLibrary() async throws {
        let dir = Sandbox.dir()
        // a pale sky over dark ground
        let w = 300, h = 200
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, ground = y > 120
            px[i] = ground ? 70 : 236; px[i + 1] = ground ? UInt8(84 + x % 5) : 240; px[i + 2] = ground ? 50 : 244
        } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                         decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let photo = dir.appendingPathComponent("house.png")
        try DocumentPackage.writePNG(cg, to: photo)
        let url = try await document(photo)
        let sky = Sandbox.photo(dir, "Mine.png", w: 300, h: 180, tint: (-60, 0, 90)), mask = dir.appendingPathComponent("mask.png")

        let r = try await cli(["doc", "sky-replace", url.path, sky.path, "--mask-out", mask.path, "--foreground-lighting", "0", "--edge-lighting", "0", "--color", "0"])
        #expect((r["skyShare"]?.number ?? 0) > 0.5 && FileManager.default.fileExists(atPath: mask.path))
        #expect(r["leftOut"] == nil)                                                    // nothing doubtful in this one
        let d = try read(url)
        #expect(d.layers.count == 2 && d.layers.last?.name == "Sky Replacement Group")
        let top = try pixel(url, 20, 20), ground = try pixel(url, 20, 180)
        #expect(top.2 > top.0 + 0.2 && abs(ground.0 - 70.0 / 255) < 0.02)

        // the library: import a folder, list it, use it by name; the file above wasn't added
        let folder = dir.appendingPathComponent("Trip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sky, to: folder.appendingPathComponent("Evening Over Town.png"))
        let s = try await cli(["skies", "--import", folder.path])
        #expect(s["imported"]?.array?.count == 1)
        let all = try #require(s["skies"]?.array)
        #expect(all.contains { $0["folder"] == "Blue Skies" && $0["presets"] == true } && all.contains { $0["folder"] == "Trip" })
        _ = try await cli(["doc", "sky-replace", url.path, "Evening Over Town", "--output", "duplicate-layer", "--flip", "--scale", "120", "--layer", "#1"])
        #expect(try read(url).layers.count == 3)
        await #expect(throws: AgentError.self) { try await cli(["skies", "--remove", "Clear Blue"]) }                      // a preset
        await #expect(throws: AgentError.self) { try await cli(["skies", "--remove", "No Such Sky"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "sky-replace", url.path, "No Such Sky"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "sky-replace", url.path, sky.path, "--brush", "smear:1,2@3"]) }
    }

    @Test func psdExportSaysWhatHappenedToTheLookup() async throws {
        let dir = Sandbox.dir(), url = try await document(Sandbox.photo(dir, "a.png"))
        let lut = dir.appendingPathComponent("Warm.cube")
        try Data("LUT_1D_SIZE 2\n0 0 0\n1 0.9 0.8\n".utf8).write(to: lut)
        _ = try await cli(["doc", "color-lookup", url.path, lut.path])
        let r = try await cli(["doc", "export-psd", url.path, "--out", dir.appendingPathComponent("a.psd").path])
        #expect("\(r)".contains("Color Lookup"))
    }
}
