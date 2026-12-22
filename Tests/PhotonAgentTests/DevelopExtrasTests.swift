import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

private func fails(_ tool: String, _ args: JSON, _ fragment: String, sourceLocation: SourceLocation = #_sourceLocation) async {
    do {
        _ = try await Sandbox.call(tool, args)
        Issue.record("expected an error mentioning \(fragment)", sourceLocation: sourceLocation)
    } catch {
        #expect(error.localizedDescription.contains(fragment), "\(error.localizedDescription)", sourceLocation: sourceLocation)
    }
}

@Suite struct ToneAndColorSectionTests {
    init() { _ = Sandbox.ready }

    @Test func toneCurveKeysAndPoints() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["curve.lights=20", "toneCurve.darks=-10", "shadowSplit=20"],
                                                    "curve": ["rgb=0,0;192,210;64,50;255,255"]])
        var e = try #require(try Sidecar.load(for: p))
        #expect(e.toneCurve.lights == 20 && e.toneCurve.darks == -10 && e.toneCurve.shadowSplit == 20)
        #expect(e.toneCurve.rgb == [CurvePoint(0, 0), CurvePoint(64, 50), CurvePoint(192, 210), CurvePoint(255, 255)])   // sorted
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "curve": ["blue": [[0, 10], [255, 240]]]])
        e = try #require(try Sidecar.load(for: p))
        #expect(e.toneCurve.blue == [CurvePoint(0, 10), CurvePoint(255, 240)] && e.toneCurve.lights == 20)
        let photo = JSON.string(p.path)
        await fails("set_settings", ["photo": photo, "set": ["toneCurve.midSplit=10"]], "in order")
        await fails("set_settings", ["photo": photo, "set": ["curve.highlights=101"]], "toneCurve.highlights")
        await fails("set_settings", ["photo": photo, "curve": ["rgb=0,0;300,10"]], "toneCurve.rgb.1.x")
        await fails("set_settings", ["photo": photo, "curve": ["rgb=0,0;0,10"]], "different x")
        await fails("set_settings", ["photo": photo, "curve": ["rgb=5,5"]], "at least 2")
        await fails("set_settings", ["photo": photo, "curve": ["alpha=0,0;255,255"]], "No tone curve")
    }

    @Test func colorGradingAndCalibration() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["grading.shadows.hue=210", "grading.shadows.saturation=30",
            "colorGrading.highlights.luminance=-10", "blending=60", "balance=-20", "redHue=12", "blueSaturation=25", "shadowsTint=-5"]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.colorGrading.shadows == GradeWheel(hue: 210, saturation: 30))
        #expect(e.colorGrading.highlights.luminance == -10 && e.colorGrading.blending == 60 && e.colorGrading.balance == -20)
        #expect(e.calibration.redHue == 12 && e.calibration.blueSaturation == 25 && e.calibration.shadowsTint == -5)
        let photo = JSON.string(p.path)
        await fails("set_settings", ["photo": photo, "set": ["grading.midtones.hue=361"]], "colorGrading.midtones.hue")
        await fails("set_settings", ["photo": photo, "set": ["grading.global.saturation=-1"]], "colorGrading.global.saturation")
        await fails("set_settings", ["photo": photo, "set": ["blending=101"]], "colorGrading.blending")
        await fails("set_settings", ["photo": photo, "set": ["greenHue=-101"]], "calibration.greenHue")
    }

    @Test func pointColorSwatches() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, tint: (60, 0, 0))
        let r = try await Sandbox.call("add_color_swatch", ["photo": .string(p.path), "point": [0.1, 0.9], "hue_shift": 20, "range": 70])
        #expect(r["index"] == 0)
        var e = try #require(try Sidecar.load(for: p))
        #expect(e.pointColor.swatches.count == 1 && e.pointColor.swatches[0].hueShift == 20 && e.pointColor.swatches[0].range == 70)
        #expect(e.pointColor.swatches[0].color.r > e.pointColor.swatches[0].color.b)          // a reddish pick
        _ = try await Sandbox.call("add_color_swatch", ["photo": .string(p.path), "color": "0,0,1", "saturation_shift": -40])
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["pointColor.swatches.1.luminanceShift=15"]])
        e = try #require(try Sidecar.load(for: p))
        #expect(e.pointColor.swatches[1].color == RGB(0, 0, 1) && e.pointColor.swatches[1].luminanceShift == 15)
        let photo = JSON.string(p.path)
        await fails("add_color_swatch", ["photo": photo, "color": [0, 0, 1], "hue_shift": 150], "hueShift")
        await fails("add_color_swatch", ["photo": photo, "color": [2, 0, 1]], "color.r")
        await fails("add_color_swatch", ["photo": photo], "either")
        for _ in 0..<6 { _ = try await Sandbox.call("add_color_swatch", ["photo": photo, "color": [0, 1, 0]]) }
        await fails("add_color_swatch", ["photo": photo, "color": [0, 1, 0]], "at most 8")
        _ = try await Sandbox.call("remove_color_swatch", ["photo": photo, "swatch": 0])
        e = try #require(try Sidecar.load(for: p))
        #expect(e.pointColor.swatches.count == 7 && e.pointColor.swatches[0].color == RGB(0, 0, 1))
        await fails("remove_color_swatch", ["photo": photo, "swatch": 9], "No swatch")
    }
}

@Suite struct BasicPanelToolTests {
    init() { _ = Sandbox.ready }

    @Test func profileTreatmentAndKelvinKeys() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let r = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["profile=vivid", "profileAmount=120", "monochrome=true", "mix.blue=-20", "kelvin=5600", "kelvinTint=4"]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.light.profile == ProfileSetting(name: "vivid", amount: 120))
        #expect(e.light.treatment.monochrome && e.light.treatment.mix[ColorBand.blue.rawValue] == -20)
        #expect(e.light.whiteBalance.kelvin == 5600 && e.light.whiteBalance.tint == 4)
        #expect(r["warnings"]?.array?.first?.string?.contains("RAW") == true)        // Kelvin doesn't apply to a JPEG
        // a patch reaches the parts the sidecar leaves out while they're default
        let q = Sandbox.photo(d, "b.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(q.path), "patch": ["light": ["treatment": ["mix": [1, 2, 3, 4, 5, 6, 7, 8]], "whiteBalance": ["mode": "daylight"]]]])
        #expect(try Sidecar.load(for: q)?.light.treatment.mix == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(try Sidecar.load(for: q)?.light.whiteBalance.mode == .daylight)
        let photo = JSON.string(p.path)
        await fails("set_settings", ["photo": photo, "set": ["kelvin=1999"]], "light.whiteBalance.kelvin")
        await fails("set_settings", ["photo": photo, "set": ["kelvinTint=151"]], "light.whiteBalance.tint")
        await fails("set_settings", ["photo": photo, "set": ["light.whiteBalance.mode=sunny"]], "light.whiteBalance.mode")
        await fails("set_settings", ["photo": photo, "set": ["profile=sepia"]], "Unknown profile")
        await fails("set_settings", ["photo": photo, "set": ["profileAmount=201"]], "light.profile.amount")
        await fails("set_settings", ["photo": photo, "set": ["mix.teal=3"]], "teal")
        await fails("set_settings", ["photo": photo, "patch": ["light": ["treatment": ["mix": [1, 2]]]]], "8 numbers")
    }

    @Test func whiteBalanceModesOnAJPEG() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, tint: (40, 10, -30))
        let r = try await Sandbox.call("auto_white_balance", ["photo": .string(p.path), "mode": "auto"])
        #expect(r["mode"] == "auto" && r["kelvin"] == nil)                // relative sliders on a JPEG
        #expect((try Sidecar.load(for: p)?.light.temperature ?? 0) < -5)
        await fails("auto_white_balance", ["photo": .string(p.path), "mode": "tungsten"], "need a RAW")
        await fails("auto_white_balance", ["photo": .string(p.path), "mode": "custom"], "kelvin")
        _ = try await Sandbox.call("auto_white_balance", ["photo": .string(p.path), "mode": "asShot"])
        #expect(try PhotoRef.resolve(p.path).settings().light.temperature == 0)
        let info = try await Sandbox.call("photo_info", ["photo": .string(p.path)])
        #expect(info["asShotWhiteBalance"] == nil && info["whiteBalance"] == nil)
    }
}

@Suite struct AIMaskSpecTests {
    init() { _ = Sandbox.ready }

    @Test func specsParseAndPrintBack() throws {
        let m = try MaskSpec.parse(["sky", "-background", "people", "people:1,2", "people:face+hair", "-people:0:eyes+teeth", "object:0.1,0.2,0.3,0.4"])
        #expect(m.items.map(\.shape) == [
            .sky, .background, .people(PeopleSelection()), .people(PeopleSelection(people: [1, 2])),
            .people(PeopleSelection(parts: [.face, .hair])), .people(PeopleSelection(people: [0], parts: [.eyes, .teeth])),
            .object(x: 0.1, y: 0.2, w: 0.3, h: 0.4)])
        #expect(m.items[1].op == .subtract && m.items[5].op == .subtract)
        #expect(MaskSpec.describe(m) == "sky -background people people:1,2 people:face+hair -people:0:eyes+teeth object:0.1,0.2,0.3,0.4")
        #expect(throws: AgentError.self) { try MaskSpec.parse(["people:nose"]) }
        #expect(throws: AgentError.self) { try MaskSpec.parse(["object:0.5,0.5,0.6,0.1"]) }
        #expect(throws: AgentError.self) { try MaskSpec.parse(["sky:1"]) }
    }

    @Test func detectPeopleOnAnEmptyScene() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let r = try await Sandbox.call("detect_people", ["photo": .string(p.path)])
        #expect(r["count"] == 0 && r["people"] == [])
    }
}

@Suite struct VersionToolTests {
    init() { _ = Sandbox.ready }

    @Test func virtualCopiesAreIndependentVersions() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=0.5"]])
        let c1 = try await Sandbox.call("create_copy", ["photo": .string(p.path)])
        let id1 = try #require(c1["photo"]?.string)
        #expect(id1.hasSuffix("a.jpg.copy-1") && c1["copy"] == 1)
        let c2 = try await Sandbox.call("create_copy", ["photo": .string(p.path), "from": "original"])
        let id2 = try #require(c2["photo"]?.string)
        #expect(try PhotoRef.resolve(id1).settings().light.exposure == 0.5)        // copied the current settings
        #expect(try PhotoRef.resolve(id2).settings() == EditSettings())
        _ = try await Sandbox.call("set_settings", ["photo": .string(id1), "set": ["exposure=-1"]])
        #expect(try Sidecar.load(for: p)?.light.exposure == 0.5)                    // the photo itself is untouched
        let list = try await Sandbox.call("list_photos", ["folder": .string(d.path)])
        #expect(list["photos"]?.array?.map { $0["copy"] ?? .null } == [.null, 1, 2])
        let copies = try await Sandbox.call("list_copies", ["photo": .string(id2)])
        #expect(copies["versions"]?.array?.count == 3)
        // exports include the copies, named like the app names them
        let out = d.appendingPathComponent("out")
        let ex = try await Sandbox.call("export", ["paths": [.string(d.path)], "out": .string(out.path)])
        #expect(Set(ex["results"]?.array?.compactMap { $0["name"]?.string } ?? []) == ["a.jpg", "a-copy-1.jpg", "a-copy-2.jpg"])
        _ = try await Sandbox.call("remove_copy", ["photo": .string(id2)])
        #expect(VirtualCopy.indices(of: p) == [1])
        await fails("remove_copy", ["photo": .string(p.path)], "not a virtual copy")
        await fails("photo_info", ["photo": .string(p.path + ".copy-7")], "no virtual copy 7")
    }

    @Test func snapshotsSurviveResetAndApply() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=0.5"]])
        _ = try await Sandbox.call("create_snapshot", ["photo": .string(p.path), "name": "Bright"])
        _ = try await Sandbox.call("create_snapshot", ["photo": .string(p.path)])
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=2"]])
        let list = try await Sandbox.call("list_snapshots", ["photo": .string(p.path)])
        #expect(list["snapshots"]?.array?.count == 2)
        #expect(list["snapshots"]?.array?.first?["name"] == "Bright" && list["snapshots"]?.array?.first?["matchesCurrent"] == false)
        // reset keeps the sidecar because it holds snapshots
        _ = try await Sandbox.call("reset", ["photo": .string(p.path)])
        #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: p).path) && Sidecar.snapshots(for: p).count == 2)
        _ = try await Sandbox.call("apply_snapshot", ["photo": .string(p.path), "snapshot": "bright"])
        #expect(try Sidecar.load(for: p)?.light.exposure == 0.5)
        await fails("apply_snapshot", ["photo": .string(p.path), "snapshot": "Dim"], "No snapshot")
        _ = try await Sandbox.call("delete_snapshot", ["photo": .string(p.path), "snapshot": 1])
        _ = try await Sandbox.call("delete_snapshot", ["photo": .string(p.path), "snapshot": "Bright"])
        let after = try Sidecar.load(for: p)
        #expect(Sidecar.snapshots(for: p).isEmpty && after?.light.exposure == 0.5)
        // snapshots of a virtual copy live in the copy's sidecar
        let c = try await Sandbox.call("create_copy", ["photo": .string(p.path)])
        _ = try await Sandbox.call("create_snapshot", ["photo": c["photo"]!, "name": "Copy look"])
        #expect(Sidecar.snapshots(for: p).isEmpty && Sidecar.snapshots(for: URL(fileURLWithPath: c["photo"]!.string!)).count == 1)
        let info = try await Sandbox.call("photo_info", ["photo": c["photo"]!])
        #expect(info["copy"] == 1 && info["snapshots"] == 1 && info["image"]?.string == p.standardizedFileURL.path)
    }
}

@Suite struct PresetGroupAndProofTests {
    init() { _ = Sandbox.ready }

    @Test func newPresetGroupsTravel() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d), q = Sandbox.photo(d, "b.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["curve.lights=15", "grading.shadows.saturation=20", "redHue=10", "profile=vivid"]])
        let name = "Grade \(UUID().uuidString.prefix(6))"
        let saved = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": .string(name), "groups": ["toneCurve,colorGrading,calibration,profile"]])
        #expect(saved["preset"]?["groups"] == ["profile", "toneCurve", "colorGrading", "calibration"])
        _ = try await Sandbox.call("apply_preset", ["photo": .string(q.path), "preset": .string(name)])
        let e = try #require(try Sidecar.load(for: q))
        #expect(e.toneCurve.lights == 15 && e.colorGrading.shadows.saturation == 20 && e.calibration.redHue == 10 && e.light.profile.name == "vivid")
        let list = try await Sandbox.call("list_presets", [:])
        #expect(list["groups"]?.array?.contains("pointColor") == true)
        _ = try await Sandbox.call("delete_preset", ["preset": .string(name)])
    }

    @Test func softProofCountsOutOfGamutPixels() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, tint: (-60, 60, -60))          // a green that Saturation takes out of sRGB
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["saturation=100", "vibrance=100"]])
        let s = try await Sandbox.call("histogram", ["photo": .string(p.path), "proof": "srgb"])
        let a = try await Sandbox.call("histogram", ["photo": .string(p.path), "proof": "adobe", "intent": "perceptual"])
        let srgb = try #require(s["softProof"]?["outOfGamutPercent"]?.number), adobe = try #require(a["softProof"]?["outOfGamutPercent"]?.number)
        #expect(srgb > 0 && adobe <= srgb)
        #expect(a["softProof"]?["intent"] == "perceptual")
        let plain = try await Sandbox.call("histogram", ["photo": .string(p.path)])
        #expect(plain["softProof"] == nil)
        let r = try await Tools.call("render_preview", ["photo": .string(p.path), "long_edge": 64, "proof": "p3", "gamut_warning": true])
        #expect(r.json["softProof"]?["profile"] == "Display P3")
        await fails("histogram", ["photo": .string(p.path), "proof": "/no/such.icc"], "ICC")
        await fails("histogram", ["photo": .string(p.path), "proof": "srgb", "intent": "absolute"], "intent")
    }

    @Test func newOptionsFromTheCommandLine() throws {
        let (t, a) = try CLI.parse(["set-settings", "p.jpg", "--curve", "rgb=0,0;255,250", "--curve", "red=0,5;255,255", "--set", "curve.lights=10"])
        #expect(t.name == "set_settings" && a["curve"] == ["rgb=0,0;255,250", "red=0,5;255,255"])
        let (u, b) = try CLI.parse(["add-swatch", "p.jpg", "--at", "0.4,0.5", "--hue-shift", "-20"])
        #expect(u.name == "add_color_swatch" && b["point"] == ["0.4,0.5"] && b["hue_shift"] == -20)
        let (v, c) = try CLI.parse(["create-snapshot", "p.jpg", "Before grading"])
        #expect(v.name == "create_snapshot" && c["name"] == "Before grading")
        let (w, f) = try CLI.parse(["histogram", "p.jpg", "--proof", "p3"])
        #expect(w.name == "histogram" && f["proof"] == "p3")
    }
}
