import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct SettingsToolTests {
    init() { _ = Sandbox.ready }

    @Test func patchAndShortcutsLandInTheSidecarTheAppReads() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["light": ["shadows": 25], "crop": ["x": 0.1, "w": 0.8]],
                                                    "set": ["exposure=0.4", "rotate=-2.5", "light.tint=6"]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.light.shadows == 25 && e.light.exposure == 0.4 && e.light.tint == 6)
        #expect(e.transform.rotate == -2.5)
        #expect(e.crop.x == 0.1 && e.crop.w == 0.8)
        // a later patch merges: earlier values stay
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["contrast": 10]])
        let e2 = try #require(try Sidecar.load(for: p))
        #expect(e2.light.contrast == 10 && e2.light.shadows == 25)
        // replace starts over
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "replace": true, "set": ["vibrance=5"]])
        let e3 = try #require(try Sidecar.load(for: p))
        #expect(e3.light.vibrance == 5 && e3.light.shadows == 0)
    }

    @Test func badValuesAreRefusedAndNothingIsSaved() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        func fails(_ args: JSON, _ fragment: String) async {
            do {
                _ = try await Sandbox.call("set_settings", args)
                Issue.record("expected an error mentioning \(fragment)")
            } catch {
                #expect(error.localizedDescription.contains(fragment), "\(error.localizedDescription)")
            }
        }
        await fails(["photo": .string(p.path), "set": ["exposure=9"]], "out of range")
        await fails(["photo": .string(p.path), "patch": ["light": ["bogus": 1]]], "light.bogus")
        await fails(["photo": .string(p.path), "set": ["exposure=abc"]], "light.exposure")
        await fails(["photo": .string(p.path), "set": ["nonsense=1"]], "Unknown setting")
        await fails(["photo": .string(p.path), "patch": ["crop": ["x": 0.5, "w": 0.8]]], "edge")
        await fails(["photo": .string(p.path)], "patch")
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))
    }

    @Test func hslAndDetailBySetAndPatch() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path),
                                                    "set": ["saturation.blue=-30", "hsl.hue.orange=10", "hsl.luminance.7=5",
                                                            "sharpen=40", "noise=20", "colorNoise=15", "sharpenMasking=60", "saturation=5"]])
        var e = try #require(try Sidecar.load(for: p))
        #expect(e.hsl.saturation[ColorBand.blue.rawValue] == -30)
        #expect(e.hsl.hue[ColorBand.orange.rawValue] == 10)
        #expect(e.hsl.luminance[ColorBand.magenta.rawValue] == 5)
        #expect(e.light.saturation == 5)                                      // bare saturation is still Basic's
        #expect(e.detail.sharpenAmount == 40 && e.detail.noiseLuminance == 20 && e.detail.noiseColor == 15 && e.detail.sharpenMasking == 60)
        // a patch can name bands; the other bands keep their values
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path),
                                                    "patch": ["hsl": ["saturation": ["aqua": 12]], "detail": ["sharpenRadius": 1.5]]])
        e = try #require(try Sidecar.load(for: p))
        #expect(e.hsl.saturation == [0, 0, 0, 0, 12, -30, 0, 0])
        #expect(e.detail.sharpenRadius == 1.5 && e.detail.sharpenAmount == 40)
        // or give whole arrays
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["hsl": ["hue": [1, 2, 3, 4, 5, 6, 7, 8]]]])
        #expect(try Sidecar.load(for: p)?.hsl.hue == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func hslAndDetailRanges() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        func fails(_ args: JSON, _ fragment: String) async {
            do {
                _ = try await Sandbox.call("set_settings", args)
                Issue.record("expected an error mentioning \(fragment)")
            } catch {
                #expect(error.localizedDescription.contains(fragment), "\(error.localizedDescription)")
            }
        }
        let photo = JSON.string(p.path)
        await fails(["photo": photo, "set": ["saturation.red=150"]], "hsl.saturation.red = 150")
        await fails(["photo": photo, "set": ["hsl.saturation.teal=5"]], "teal")
        await fails(["photo": photo, "patch": ["hsl": ["hue": ["teal": 5]]]], "teal")
        await fails(["photo": photo, "patch": ["hsl": ["hue": [1, 2, 3]]]], "8 numbers")
        await fails(["photo": photo, "set": ["sharpen=151"]], "detail.sharpenAmount")
        await fails(["photo": photo, "set": ["sharpenRadius=0.4"]], "detail.sharpenRadius")
        await fails(["photo": photo, "set": ["noise=-1"]], "detail.noiseLuminance")
        await fails(["photo": photo, "set": ["colorNoise=101"]], "detail.noiseColor")
        #expect(try Sidecar.load(for: p) == nil)
    }

    @Test func resetRemovesTheSidecar() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=1"]])
        #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))
        _ = try await Sandbox.call("reset", ["photo": .string(p.path)])
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))
    }

    @Test func theJPEGOfARawPairIsEditedThroughItsRAW() async throws {
        let d = Sandbox.dir()
        let jpg = Sandbox.photo(d, "IMG_1.JPG")
        let raw = d.appendingPathComponent("IMG_1.ARW")
        try Data("not really raw".utf8).write(to: raw)
        let ref = try PhotoRef.resolve(jpg.path)
        #expect(ref.master.lastPathComponent == "IMG_1.ARW")
        #expect(ref.note != nil)
        let list = try await Sandbox.call("list_photos", ["folder": .string(d.path)])
        #expect(list["count"] == 1)
        #expect(list["photos"]?.array?.first?["companion"]?.string?.hasSuffix("IMG_1.JPG") == true)
    }

    @Test func listShowsWhichPhotosHaveEdits() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg"); Sandbox.photo(d, "b.png")
        _ = try await Sandbox.call("set_settings", ["photo": .string(a.path), "set": ["exposure=0.2"]])
        let list = try await Sandbox.call("list_photos", ["folder": .string(d.path)])
        let photos = try #require(list["photos"]?.array)
        #expect(photos.map { $0["name"]?.string } == ["a.jpg", "b.png"])
        #expect(photos.map { $0["edited"]?.bool } == [true, false])
    }

    @Test func infoReportsSizesAndSettings() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, w: 96, h: 64)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["crop": ["w": 0.5, "h": 0.5]]])
        _ = try await Sandbox.call("rotate", ["photo": .string(p.path), "direction": "cw"])
        let info = try await Sandbox.call("photo_info", ["photo": .string(p.path)])
        #expect(info["width"] == 96 && info["height"] == 64)
        #expect(info["workingWidth"] == 64 && info["workingHeight"] == 96)   // turned
        #expect(info["settings"]?["quarterTurns"] == 1)
        #expect(info["outputWidth"] == 64)                                     // rotating starts the crop over
    }
}

@Suite struct LayerToolTests {
    init() { _ = Sandbox.ready }

    @Test func addUpdateAndRemoveLayers() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let added = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "brightnessContrast",
                                                         "params": ["brightness": 30], "mask": ["linear:0,0,0,0.5"], "opacity": 0.8, "blend": "softLight"])
        #expect(added["adjustment"]?["brightness"] == 30)
        var e = try #require(try Sidecar.load(for: p))
        #expect(e.layers.count == 1)
        guard case .brightnessContrast(let bc) = e.layers[0].adjustment else { Issue.record("wrong kind"); return }
        #expect(bc.brightness == 30 && bc.contrast == 0)
        #expect(e.layers[0].opacity == 0.8 && e.layers[0].blend == .softLight)
        #expect(e.layers[0].mask == Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 0, y2: 0.5))]))

        // develop layers take light values directly; a second layer of a kind is numbered like the app does
        _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop", "params": ["exposure": 0.5]])
        _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop"])
        e = try #require(try Sidecar.load(for: p))
        guard case .develop(let dv) = e.layers[1].adjustment else { Issue.record("wrong kind"); return }
        #expect(dv.light.exposure == 0.5)
        #expect(e.layers.map(\.name) == ["Brightness/Contrast", "Light & Color", "Light & Color 2"])

        _ = try await Sandbox.call("update_layer", ["photo": .string(p.path), "layer": 0, "params": ["contrast": -20], "visible": false, "clear_mask": true])
        _ = try await Sandbox.call("update_layer", ["photo": .string(p.path), "layer": "Light & Color 2", "name": "Shadows lift"])
        e = try #require(try Sidecar.load(for: p))
        guard case .brightnessContrast(let bc2) = e.layers[0].adjustment else { Issue.record("wrong kind"); return }
        #expect(bc2.brightness == 30 && bc2.contrast == -20)
        #expect(!e.layers[0].visible && e.layers[0].mask == nil)
        #expect(e.layers[2].name == "Shadows lift")

        _ = try await Sandbox.call("remove_layer", ["photo": .string(p.path), "layer": .string(e.layers[1].id.uuidString)])
        e = try #require(try Sidecar.load(for: p))
        #expect(e.layers.map(\.name) == ["Brightness/Contrast", "Shadows lift"])
    }

    @Test func unknownKindsAndParamsAreRefused() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "sparkle"]) }
        await #expect(throws: AgentError.self) {
            _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "levels", "params": ["brightness": 1]])
        }
        await #expect(throws: AgentError.self) {
            _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "curves", "blend": "sideways"])
        }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("update_layer", ["photo": .string(p.path), "layer": 3]) }
        #expect(try Sidecar.load(for: p) == nil)
    }

    @Test func kindsListTheirDefaultParams() async throws {
        let k = try await Sandbox.call("list_layer_kinds", [:])
        let kinds = try #require(k["kinds"]?.array)
        #expect(kinds.contains { $0["kind"] == "posterize" && $0["params"]?["levels"] == 4 })
        #expect(kinds.contains { $0["kind"] == "brightnessContrast" && $0["params"]?["brightness"] == 0 })
        #expect(!kinds.contains { $0["kind"] == "retouch" })
    }

    @Test func maskSpecs() throws {
        let m = try MaskSpec.parse(["subject", "-luminance:0.8,1", "radial:0.5,0.5,0.2,0.3"], invert: true)
        #expect(m.base == 0 && m.invert)
        #expect(m.items == [MaskItem(.add, .subject), MaskItem(.subtract, .luminance(lo: 0.8, hi: 1, feather: 0.1)),
                            MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.3, feather: 0.5))])
        #expect(try MaskSpec.parse(["-color:1,0,0"]).base == 1)        // only subtracting: start from white
        #expect(throws: AgentError.self) { try MaskSpec.parse(["linear:1,2"]) }
        #expect(throws: AgentError.self) { try MaskSpec.parse(["blob"]) }
        #expect(MaskSpec.describe(m) == "subject -luminance:0.8,1,0.1 radial:0.5,0.5,0.2,0.3,0.5 (inverted)")
        // & keeps what's in both, ! is everything but the shape
        let both = try MaskSpec.parse(["subject", "&linear:0,0,0,0.5", "!sky", "-!sky", "&!sky"])
        #expect(both.base == 0 && both.items.map(\.join) == [.add, .intersect, .add, .intersect, .subtract])
        #expect(MaskSpec.describe(both) == "subject &linear:0,0,0,0.5 !sky &sky -sky")
        #expect(try MaskSpec.parse(["&sky"]).base == 1 && MaskSpec.parse(["&sky", "subject"]).base == 1)
    }
}

@Suite struct DevelopToolTests {
    init() { _ = Sandbox.ready }

    @Test func straightenSolvesFromFractionGuides() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, w: 120, h: 80)
        // a line leaning about 3° from vertical
        let lean: Double = 0.8 * 80 / 120 * tan(3 * Double.pi / 180)
        let guide: JSON = [0.5, 0.1, .number(0.5 + lean), 0.9]
        let r = try await Sandbox.call("straighten", ["photo": .string(p.path), "guides": [guide]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.guides.count == 1)
        #expect(abs(e.guides[0].y2 - 72) < 0.001)                     // stored in working pixels
        #expect(abs(abs(e.transform.rotate) - 3) < 0.2)
        #expect(r["transform"]?["rotate"]?.number == e.transform.rotate)
        // no guides at all is an error
        let q = Sandbox.photo(d, "b.jpg")
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("straighten", ["photo": .string(q.path)]) }
    }

    @Test func rotateTurnsAQuarter() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("rotate", ["photo": .string(p.path), "direction": "ccw"])
        #expect(try Sidecar.load(for: p)?.quarterTurns == 3)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("rotate", ["photo": .string(p.path), "direction": "up"]) }
    }

    @Test func autoWhiteBalanceCoolsAWarmPhoto() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, tint: (40, 10, -30))
        let r = try await Sandbox.call("auto_white_balance", ["photo": .string(p.path)])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.light.temperature < -5)
        #expect(r["temperature"]?.number == e.light.temperature)
        // eyedropper on a point
        _ = try await Sandbox.call("auto_white_balance", ["photo": .string(p.path), "point": [0.1, 0.9]])
        #expect(try Sidecar.load(for: p)?.light.temperature ?? 0 < -5)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("auto_white_balance", ["photo": .string(p.path), "point": [2, 0.5]]) }
    }
}

@Suite struct RemoveAndRenderTests {
    init() { _ = Sandbox.ready }

    @Test func rectsBecomeAStrokeThatCoversTheirCorners() throws {
        let s = try Operations.stroke(covering: [0.2, 0.4, 0.4, 0.1], crop: CropRect(), width: 1000, height: 500)
        // 400×50 px: a horizontal stroke through the middle, 50·√2 px wide
        #expect(s.points.count == 2)
        #expect(abs(s.points[0].x - 0.225) < 1e-9 && abs(s.points[1].x - 0.575) < 1e-9)
        #expect(abs(s.points[0].y - 0.45) < 1e-9)
        #expect(abs(s.size - 50 * 2.squareRoot() / 1000) < 1e-9)
        // inside a crop, the rect is relative to the cropped view
        let c = CropRect(x: 0.5, y: 0.5, w: 0.5, h: 0.5)
        let t = try Operations.stroke(covering: [0, 0, 1, 1], crop: c, width: 100, height: 100)
        #expect(t.points.allSatisfy { $0.x >= 0.5 && $0.y >= 0.5 })
        #expect(throws: AgentError.self) { try Operations.stroke(covering: [0.9, 0, 0.2, 0.1], crop: CropRect(), width: 10, height: 10) }
    }

    @Test func removeAddsAFillOnARetouchLayer() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let r = try await Sandbox.call("remove_object", ["photo": .string(p.path), "rects": [0.36, 0.3, 0.28, 0.4]])
        #expect(r["engine"] == "content-aware")
        let e = try #require(try Sidecar.load(for: p))
        guard e.layers.count == 1, case .retouch(let rt) = e.layers[0].adjustment else { Issue.record("no Retouch layer"); return }
        #expect(e.layers[0].name == "Remove")
        #expect(rt.fills.count == 1)
        #expect(FileManager.default.fileExists(atPath: FillStore.folder(for: p).appendingPathComponent(rt.fills[0].file).path))
        // the dark square is gone in the render
        let img = try Operations.preview(try PhotoRef.resolve(p.path), view: .edited, longEdge: 96)
        #expect(centreBrightness(img) > 80)
        let before = try Operations.preview(try PhotoRef.resolve(p.path), view: .original, longEdge: 96)
        #expect(centreBrightness(before) < 50)
        // a second removal goes on the same layer when asked
        _ = try await Sandbox.call("remove_object", ["photo": .string(p.path), "rects": ["0.1,0.1,0.1,0.1"], "layer": "Remove"])
        guard case .retouch(let rt2) = try #require(try Sidecar.load(for: p)).layers[0].adjustment else { return }
        #expect(rt2.fills.count == 2)
    }

    @Test func removeNeedsAnAreaAndAKnownEngine() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("remove_object", ["photo": .string(p.path)]) }
        await #expect(throws: AgentError.self) {
            _ = try await Sandbox.call("remove_object", ["photo": .string(p.path), "rects": [0.1, 0.1, 0.2, 0.2], "engine": "cloud-openai"])
        }
        #expect(try Sidecar.load(for: p) == nil)
    }

    func centreBrightness(_ cg: CGImage) -> Double {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let i = ((h / 2) * w + w / 2) * 4
        return (Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2])) / 3
    }

    @Test func renderReturnsAnImageNoLargerThanAsked() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, w: 96, h: 64)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=1"]])
        let out = d.appendingPathComponent("previews/p.jpg")
        let r = try await Tools.call("render_preview", ["photo": .string(p.path), "long_edge": 48, "out": .string(out.path)])
        #expect(r.mimeType == "image/jpeg")
        let data = try #require(r.image)
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.width == 48 && cg.height == 32)
        #expect(r.json["width"] == 48)
        #expect(FileManager.default.fileExists(atPath: out.path))
        // the edited view is brighter than the original
        let orig = try Operations.preview(try PhotoRef.resolve(p.path), view: .original, longEdge: 48)
        #expect(centreBrightness(cg) > centreBrightness(orig))
    }

    @Test func guidesViewDrawsTheGuides() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, w: 120, h: 80)
        _ = try await Sandbox.call("straighten", ["photo": .string(p.path), "guides": [[0.05, 0.1, 0.05, 0.9]]])
        let ref = try PhotoRef.resolve(p.path)
        let g = try Operations.preview(ref, view: .guides, longEdge: 120)
        #expect(g.width == 120 && g.height == 80)                     // whole photo, untransformed
        var px = [UInt8](repeating: 0, count: 120 * 80 * 4)
        let ctx = CGContext(data: &px, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(g, in: CGRect(x: 0, y: 0, width: 120, height: 80))
        let i = (40 * 120 + 6) * 4                                    // on the guide (x = 6)
        #expect(px[i] > 200 && px[i + 1] < 120)                      // red
    }

    @Test func exportWritesFilesWithTheirEdits() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        Sandbox.photo(d, "b.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["crop": ["w": 0.5]]])
        let out = d.appendingPathComponent("out")
        let r = try await Sandbox.call("export", ["paths": [.string(d.path)], "format": "png", "out": .string(out.path)])
        #expect(r["count"] == 2 && r["failed"] == 0)
        let first = try #require(r["results"]?.array?.first(where: { $0["name"] == "a.png" }))
        #expect(first["width"] == 48)
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("a.png").path))
        // a single photo
        let one = try await Sandbox.call("export", ["paths": [.string(p.path)], "out": .string(out.path), "suffix": "-web"])
        #expect(one["count"] == 1 && one["results"]?.array?.first?["name"] == "a-web.jpg")
    }

    @Test func enginesComeFromTheCatalog() async throws {
        _ = Sandbox.dir()
        let r = try await Sandbox.call("list_engines", [:])
        #expect(r["engines"]?.array?.map { $0["id"] } == ["content-aware"])
    }
}

@Suite struct JSONTests {
    init() { _ = Sandbox.ready }

    @Test func mergeKeysAndPaths() throws {
        let base: JSON = ["light": ["exposure": 0, "contrast": 5], "layers": [1, 2]]
        let merged = base.merging(["light": ["exposure": 1], "layers": [3]])
        #expect(merged == ["light": ["exposure": 1, "contrast": 5], "layers": [3]])
        #expect(throws: AgentError.self) { try base.checkKeys(of: ["light": ["nope": 1]]) }
        try base.checkKeys(of: ["layers": ["anything"]])                     // arrays are replaced whole
        #expect(try base.setting(["layers", "1"], to: 9) == ["light": ["exposure": 0, "contrast": 5], "layers": [1, 9]])
        #expect(throws: AgentError.self) { try base.setting(["light", "typo"], to: 1) }
        #expect(throws: AgentError.self) { try base.setting(["layers", "5"], to: 1) }
    }

    @Test func looseValuesAndRoundTrip() throws {
        #expect(JSON.loose("0.5") == 0.5)
        #expect(JSON.loose("true") == true)
        #expect(JSON.loose("r3x2") == "r3x2")
        #expect(JSON.loose("{\"a\":1}") == ["a": 1])
        let j: JSON = ["id": 3, "x": 0.25, "s": "a/b", "n": nil]
        #expect(j.serialized() == #"{"id":3,"n":null,"s":"a/b","x":0.25}"#)
        #expect(try JSON.parse(j.serialized()) == j)
    }

    @Test func settingShortcuts() throws {
        #expect(try Operations.settingPath("exposure") == ["light", "exposure"])
        #expect(try Operations.settingPath("vertical") == ["transform", "vertical"])
        #expect(try Operations.settingPath("w") == ["crop", "w"])
        #expect(try Operations.settingPath("quarterTurns") == ["quarterTurns"])
        #expect(try Operations.settingPath("layers.0.opacity") == ["layers", "0", "opacity"])
        #expect(try Operations.settingPath("sharpen") == ["detail", "sharpenAmount"])
        #expect(try Operations.settingPath("noiseColor") == ["detail", "noiseColor"])
        #expect(try Operations.settingPath("saturation") == ["light", "saturation"])
        #expect(try Operations.settingPath("saturation.blue") == ["hsl", "saturation", "5"])
        #expect(try Operations.settingPath("hsl.luminance.Aqua") == ["hsl", "luminance", "4"])
        #expect(try Operations.settingPath("hsl.hue.2") == ["hsl", "hue", "2"])
        #expect(throws: AgentError.self) { try Operations.settingPath("sharpness9") }
    }
}
