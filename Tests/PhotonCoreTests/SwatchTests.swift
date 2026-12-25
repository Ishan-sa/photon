import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The Swatches panel's set and files, gradient groups, and the Color panel's numbers.
@Suite struct SwatchTests {
    static func file(_ ext: String = "json") -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("photon-swatches-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("Swatches." + ext)
    }
    static func close(_ a: RGB?, _ b: RGB, _ by: Double = 1.0 / 60000) -> Bool {
        a.map { abs($0.r - b.r) <= by && abs($0.g - b.g) <= by && abs($0.b - b.b) <= by } ?? false
    }
    static let sheet = SwatchSheet(groups: [
        SwatchGroup("Client – Éclair", [Swatch("Teal", RGB(0.1, 0.6, 0.55)), Swatch("日本 🎨", RGB(1, 0, 0.25))]),
        SwatchGroup("Empty"),
    ], loose: [Swatch("Loose", RGB(0.5, 0.25, 0.125))])

    // MARK: Files

    @Test func acoRoundTripKeepsNamesAndColours() throws {
        let d = try SwatchFile.data(Self.sheet, as: .aco), back = try SwatchFile.read(d)
        #expect(back.groups.isEmpty && back.loose.map(\.name) == ["Teal", "日本 🎨", "Loose"])
        for (a, b) in zip(back.loose, Self.sheet.all) { #expect(Self.close(a.color, b.color), "\(b.name)") }
        // version 1 first, then version 2 with the names: big-endian words
        #expect(Array(d.prefix(16)) == [0, 1, 0, 3, 0, 0, 0x19, 0x9A, 0x99, 0x99, 0x8C, 0xCC, 0, 0, 0, 0])
        #expect(Array(d[34..<38]) == [0, 2, 0, 3])
        // the name's length counts its closing zero
        #expect(Array(d[48..<54]) == [0, 0, 0, 5, 0, UInt8(ascii: "T")])
    }

    @Test func aseRoundTripKeepsGroups() throws {
        let d = try SwatchFile.data(Self.sheet, as: .ase), back = try SwatchFile.read(d)
        #expect(Array(d.prefix(12)) == Array("ASEF".utf8) + [0, 1, 0, 0, 0, 0, 0, 7].suffix(8))
        #expect(back.groups.map(\.name) == ["Client – Éclair", "Empty"] && back.groups[0].swatches.map(\.name) == ["Teal", "日本 🎨"])
        #expect(back.loose.map(\.name) == ["Loose"])
        for (a, b) in zip(back.all, Self.sheet.all) { #expect(Self.close(a.color, b.color, 1e-6), "\(b.name)") }
    }

    /// Hand-built files with each colour space.
    @Test func readsTheOtherColourSpaces() throws {
        func words(_ w: [UInt16]) -> [UInt8] { w.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] } }
        let aco = Data(words([1, 7,
                              1, 21845, 65535, 65535, 0,             // HSB: green
                              2, 65535, 65535, 65535, 65535,         // CMYK: no ink
                              2, 65535, 65535, 65535, 0,             // CMYK: black ink only
                              7, 10000, 0, 0, 0,                     // Lab: white
                              7, 5000, UInt16(bitPattern: 0), 0, 0,  // Lab: mid grey
                              8, 10000, 0, 0, 0,                     // gray: full ink
                              3, 100, 200, 300, 0]))                 // an ink book: skipped
        let s = try SwatchFile.read(aco).loose
        #expect(s.count == 6 && s[0].name == "Swatch 1")
        #expect(Self.close(s[0].color, RGB(0, 1, 0), 1e-4) && Self.close(s[1].color, .white, 0.02) && s[2].color.r < 0.25)
        #expect(Self.close(s[3].color, .white, 0.002) && Self.close(s[4].color, RGB(0.4663, 0.4663, 0.4663), 0.003) && Self.close(s[5].color, .black))

        func ase(_ model: String, _ v: [Float]) -> [UInt8] {
            let body = words([2, 0x41, 0]) + Array(model.utf8) + v.flatMap { f in words([UInt16(f.bitPattern >> 16), UInt16(f.bitPattern & 0xFFFF)]) } + words([2])
            return words([1, 0, UInt16(body.count)]) + body
        }
        let blocks = [ase("RGB ", [1, 0.5, 0]), ase("Gray", [0.25]), ase("LAB ", [1, 0, 0]), ase("CMYK", [0, 0, 0, 0]), ase("HEXA", [0])]
        let t = try SwatchFile.read(Data(Array("ASEF".utf8) + words([1, 0, 0, UInt16(blocks.count)]) + blocks.flatMap { $0 })).loose
        #expect(t.count == 4 && t.allSatisfy { $0.name == "A" })
        #expect(Self.close(t[0].color, RGB(1, 0.5, 0)) && Self.close(t[1].color, RGB(0.25, 0.25, 0.25)) && Self.close(t[2].color, .white, 0.002) && Self.close(t[3].color, .white, 0.02))
    }

    /// A client's CMYK swatches keep their inks, and Lab ones their numbers: read, saved, written again, and in a document.
    @Test func inksStay() throws {
        let four = [Ink(0, 0, 0, 1), Ink(1, 0.72, 0, 0.06), Ink(0, 0.5, 1, 0), .none]
        let sheet = SwatchSheet(loose: four.enumerated().map { Swatch("Ink \($0)", InkProfile.working.color($1)) }
            + [Swatch("Lab", SwatchFile.lab(54.29, 80.81, -69.89)), Swatch("RGB", RGB(0.2, 0.4, 0.6))])
        for f in SwatchFile.Format.allCases {
            let d = try SwatchFile.data(sheet, as: f), read = try SwatchFile.read(d)
            let back = try JSONDecoder().decode(SwatchSheet.self, from: JSONEncoder().encode(read)).all.map(\.color)
            #expect(back.count == 6 && back[5].ink == nil && Self.close(back[5], RGB(0.2, 0.4, 0.6)))
            for (a, b) in zip(back, four) {
                #expect(a.ink?.isLab == false && zip(a.ink?.values ?? [9, 9, 9, 9], b.values).allSatisfy { abs($0 - $1) < 1.0 / 30000 }, "\(f) \(b)")
                #expect(Self.close(a, InkProfile.working.color(b), 0.001))
            }
            let l = try #require(back[4].ink?.lab)
            #expect(abs(l.l - 54.29) < 0.01 && abs(l.a - 80.81) < 0.01 && abs(l.b + 69.89) < 0.01, "\(l)")
            #expect(try SwatchFile.data(read, as: f) == d, "\(f): written again it's the same file")
        }
        // the words Photoshop writes: 0 is full ink
        let d = try SwatchFile.data(SwatchSheet(loose: [sheet.loose[0]]), as: .aco)
        #expect(Array(d.prefix(14)) == [0, 1, 0, 1, 0, 2, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0])
    }

    /// In an RGB document such a colour is just how it looks.
    @Test func inksInAnRGBDocument() throws {
        let c = InkProfile.working.color(Ink(0, 0.5, 1, 0)), pkg = DocumentPackage(directory: Self.file("photon"))
        func row(_ k: FillContent.Kind) throws -> [RGB] {
            let doc = PhotonDocument(canvas: DocCanvas(width: 40, height: 10), layers: [DocLayer(.fill(FillContent(k)), name: "Fill")])
            return try [2.0, 20, 37].map { try #require(DocInfo.sample(doc, renderer: DocumentRenderer(package: pkg), at: CGPoint(x: $0, y: 5), size: 1)).rgb }
        }
        var a = GradientFill(), b = GradientFill()
        a.stops = [GradientStop(0, c), GradientStop(1, .white)]; b.stops = [GradientStop(0, c.plain), GradientStop(1, .white)]
        for (x, y) in try zip(row(.solid(c)) + row(.gradient(a)), row(.solid(c.plain)) + row(.gradient(b))) { #expect(Self.close(x, y, 0.002), "\(x) \(y)") }
    }

    @Test func damagedFilesAreRefused() throws {
        for f in SwatchFile.Format.allCases {
            let d = try SwatchFile.data(Self.sheet, as: f)
            // cut anywhere: refused, or (a whole version 1 list) read without its names
            for n in 0..<d.count {
                let s = try? SwatchFile.read(d.prefix(n))
                #expect(s == nil || f == .aco && s!.all.count == 3, "\(f) cut at \(n)")
            }
            // any byte changed never crashes
            for n in 0..<d.count { for v in [UInt8(0), 0x7F, 0xFF] { var x = d; x[n] = v; _ = try? SwatchFile.read(x) } }
        }
        for d in [Data(), Data([0]), Data("hello, not swatches".utf8), Data("ASEF".utf8), Data([0, 1, 0xFF, 0xFF, 0, 0]),
                  Data(Array("ASEF".utf8) + [0, 1, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF]),
                  Data([0, 2, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])] {
            #expect(throws: SwatchFile.Problem.self) { try SwatchFile.read(d) }
        }
        // a colour that isn't a number
        var d = try SwatchFile.data(SwatchSheet(loose: [Swatch("A", .white)]), as: .ase)
        let r = d.count - 14
        d.replaceSubrange(r..<(r + 4), with: [0x7F, 0xC0, 0, 0])
        #expect(throws: SwatchFile.Problem.damaged) { try SwatchFile.read(d) }
        #expect(throws: SwatchFile.Problem.empty) { try SwatchFile.data(SwatchSheet(groups: [SwatchGroup("Empty")]), as: .ase) }
    }

    // MARK: The set

    @Test func movingRenamingAndDeleting() {
        var s = Self.sheet
        let teal = s.groups[0].swatches[0], red = s.groups[0].swatches[1], loose = s.loose[0], empty = s.groups[1].id
        s.move(loose.id, before: red.id)
        #expect(s.groups[0].swatches.map(\.name) == ["Teal", "Loose", "日本 🎨"] && s.loose.isEmpty)
        s.move(teal.id, before: empty)
        #expect(s.groups[1].swatches == [teal] && s.group(of: teal.id)?.id == empty)
        s.move(empty, before: s.groups[0].id)
        #expect(s.groups.map(\.name) == ["Empty", "Client – Éclair"])
        s.move(red.id, before: nil)
        #expect(s.loose == [red] && s.all.count == 3)
        s.move(red.id, before: red.id)
        #expect(s.loose == [red])
        s.rename(empty, to: " Full "); s.rename(teal.id, to: "Deep Teal"); s.rename(teal.id, to: "  ")
        #expect(s.groups[0].name == "Full" && s.groups[0].swatches[0].name == "Deep Teal")
        #expect(s.filtered("teal").all.map(\.name) == ["Deep Teal"] && s.filtered("full").all.count == 1 && s.filtered("zzz").all.isEmpty && s.filtered(" ") == s)
        s.remove(empty)
        #expect(s.groups.count == 1 && s.swatch(teal.id) == nil)
    }

    @Test func libraryStartsWithPhotonsSetAndSaves() throws {
        let l = SwatchLibrary(file: Self.file())
        #expect(l.sheet == .standard && !FileManager.default.fileExists(atPath: l.file.path))
        #expect(l.sheet.groups.map(\.name) == ["Pure", "Light", "Pastel", "Dark", "Grays"] && l.sheet.all.count == 59)
        #expect(Set(l.sheet.all.map(\.name)).count == 59)
        try l.change { $0.add(Swatch("Mine", RGB(0.1, 0.2, 0.3))) }
        #expect(SwatchLibrary(file: l.file).sheet.loose.map(\.name) == ["Mine"] && l.sheet.groups == SwatchSheet.standard.groups)
        // everything deleted stays deleted
        try l.change { $0 = SwatchSheet() }
        #expect(l.sheet.all.isEmpty)
        // a file goes in a group of its own name, its own groups after it
        let f = l.file.deletingLastPathComponent().appendingPathComponent("From Client.ase")
        try SwatchFile.write(Self.sheet, to: f, as: .ase)
        try l.importFile(f)
        #expect(l.sheet.groups.map(\.name) == ["From Client", "Client – Éclair", "Empty"])
        // one swatch that can't be read costs only itself, and the file is kept before it's replaced
        let text = try String(contentsOf: l.file, encoding: .utf8).replacingOccurrences(of: "\"name\" : \"Teal\"", with: "\"name\" : 5")
        try text.write(to: l.file, atomically: true, encoding: .utf8)
        #expect(l.sheet.all.count == 2)
        try l.change { $0.add(Swatch("After", .black)) }
        #expect(FileManager.default.fileExists(atPath: l.file.path + ".bak"))
    }

    // MARK: Gradient groups

    @Test func gradientGroups() throws {
        let l = GradientPresetLibrary(file: Self.file())
        // a file from before there were groups
        try Data(#"[{"name":"Old","gradient":{"stops":[{"location":0,"color":{"r":0,"g":0,"b":0}},{"location":1,"color":{"r":1,"g":1,"b":1}}],"style":"linear","angle":0,"scale":1,"reverse":false}}]"#.utf8).write(to: l.file)
        #expect(l.saved.map(\.name) == ["Old"] && l.saved.first?.group == nil && l.groups.isEmpty)
        try l.addGroup("Skies"); try l.addGroup("Skies")
        try l.add(GradientPreset("Dusk", GradientFill(), group: "Skies"))
        try l.move("Old", to: "Skies", before: "Dusk")
        #expect(l.groups == ["Skies"] && l.saved.map(\.name) == ["Old", "Dusk"] && l.saved.allSatisfy { $0.group == "Skies" })
        try l.add(GradientPreset("Dusk", GradientFill()))
        #expect(l.saved.last?.group == "Skies")             // saved again in the editor: it stays in its group
        #expect(try l.rename("Dusk", to: "Dawn") && !l.rename("Dawn", to: "old") && !l.rename("Dawn", to: "Copper"))
        try l.renameGroup("Skies", to: "Sky")
        #expect(l.groups == ["Sky"] && l.saved.allSatisfy { $0.group == "Sky" })
        try l.move("Old", to: nil)
        try l.removeGroup("Sky")
        #expect(l.groups.isEmpty && l.saved.map(\.name) == ["Old"])
        #expect(GradientPreset.builtIn().count == 14 && GradientPreset.builtIn().allSatisfy { GradientPreset.builtInGroups.contains($0.group ?? "") })
    }

    // MARK: Numbers

    @Test func labBothWays() {
        for (c, l, a, b) in [(RGB(1, 0, 0), 54.29, 80.81, 69.89), (RGB(0, 1, 0), 87.82, -79.28, 80.99), (RGB(0, 0, 1), 29.57, 68.30, -112.03), (RGB.white, 100, 0, 0)] {
            let x = LabColor(c)
            #expect(abs(x.l - l) < 0.05 && abs(x.a - a) < 0.1 && abs(x.b - b) < 0.1, "\(x)")
        }
        for c in SwatchSheet.standard.all.map(\.color) + [RGB(-0.2, 1.1, 0.3)] { #expect(Self.close(LabColor(c).rgb, c, 1e-4), "\(c)") }
        #expect(DocInfo.lab(RGB(1, 0, 0)) == (54, 81, 70))
    }

    @Test func slidersGiveTheColourBack() {
        for space in [DocColorSpace.sRGB, .displayP3, .adobeRGB, .proPhotoRGB] {
            for s in [ColorSliders.rgb, .hsb, .lab] {
                for n in [RGB(0.2, 0.4, 0.9), RGB(1, 0, 0), RGB(0.5, 0.5, 0.5), RGB(0.9, 0.95, 0.1)] {
                    // ProPhoto's own colours go past Lab's sliders; those inside come back
                    #expect(Self.close(s.numbers(s.values(n, in: space), in: space), n, 0.004), "\(space) \(s) \(n)")
                }
            }
        }
        #expect(ColorSliders.rgb.values(RGB(1, 0.5, 0), in: .displayP3) == [255, 127.5, 0])
        // a grey keeps the hue it had, and black its saturation
        #expect(ColorSliders.hsb.values(.black, in: .sRGB, keeping: [200, 70, 30]) == [200, 70, 0])
        #expect(ColorSliders.web.numbers([100, 130, 250], in: .sRGB) == RGB(0.4, 0.6, 1))
        #expect(PSColorMath.hex(ColorSliders.web.numbers([100, 130, 250], in: .sRGB)) == "6699FF")
    }

    @Test func grayscaleShowsInk() {
        for space in DocColorSpace.grays {
            #expect(ColorSliders.gray.values(.white, in: space) == [0] && ColorSliders.gray.values(.black, in: space) == [100])
            let n = ColorSliders.gray.numbers([30], in: space)
            #expect(Self.close(n, RGB(0.7, 0.7, 0.7), 1e-9))
            #expect(DocumentPixels.inkPercent(number: DocumentPixels.documentNumbers(DocumentPixels.compositorColor(n, from: space), in: space).r) == 30)
        }
        // in an RGB document it's the grey Image ▸ Mode ▸ Grayscale gives
        let v = ColorSliders.gray.values(RGB(1, 0, 0), in: .sRGB)[0], n = ColorSliders.gray.numbers([v], in: .sRGB)
        #expect(v > 40 && v < 60 && abs(n.r - n.g) < 0.002 && abs(ColorSliders.gray.values(n, in: .sRGB)[0] - v) < 0.2)
    }

    @Test func hexAndHTML() {
        #expect(PSColorMath.hexCode(RGB(1, 0.5, 0)) == "ff8000" && PSColorMath.html(RGB(1, 0.5, 0)) == "color=\"#ff8000\"")
        #expect(PSColorMath.webSafe(RGB(0.11, 0.29, 0.99)) == RGB(0.2, 0.2, 1) || PSColorMath.webSafe(RGB(0.11, 0.29, 0.99)) == RGB(0.2, 0.2, 1.0))
    }

    @Test func rampsFieldsAndWheel() throws {
        let r = ColorSliders.rgb.ramp(1, [255, 40, 0], in: .displayP3, count: 5)
        #expect(r.first == RGB(1, 0, 0) && r.last == RGB(1, 1, 0) && r.count == 5)
        #expect(ColorSliders.rgb.ramp(4, [0, 0, 0], in: .sRGB, count: 5).isEmpty)
        func pixel(_ i: CGImage?, _ x: Int, _ y: Int) -> [UInt8] {
            guard let i, let d = i.dataProvider?.data as Data? else { return [] }
            let k = y * i.bytesPerRow + x * 4
            return Array(d[k..<(k + 3)])
        }
        let hue = ColorArt.hueField(1.0 / 3, size: 32, .displayP3)
        #expect(hue?.colorSpace == DocColorSpace.displayP3.cgSpace)
        #expect(pixel(hue, 31, 0) == [0, 255, 0] && pixel(hue, 0, 0) == [255, 255, 255] && pixel(hue, 16, 31) == [0, 0, 0])
        #expect(pixel(ColorArt.brightnessField(0.5, size: 32, .sRGB), 0, 0) == [128, 0, 0])
        #expect(ColorArt.spectrum(at: 0, 0) == .white && ColorArt.spectrum(at: 0.5, 1) == .black && ColorArt.spectrum(at: 0, 0.5) == RGB(1, 0, 0))
        // a point of the wheel and back
        for h in [0.0, 0.2, 0.5, 0.93] { #expect(abs(HueWheel.hue(at: HueWheel.point(hue: h, radius: 0.9)) - h) < 1e-9) }
        for (s, b) in [(1.0, 1.0), (0, 1), (0.4, 0.7), (0.9, 0.2)] {
            let x = HueWheel.saturationBrightness(at: HueWheel.point(s: s, b: b))
            #expect(abs(x.s - s) < 1e-6 && abs(x.b - b) < 1e-6)
        }
        let far = HueWheel.saturationBrightness(at: CGPoint(x: 0, y: -5))
        #expect(abs(far.s - 1) < 1e-9 && abs(far.b - 1) < 1e-9 && !HueWheel.isInTriangle(CGPoint(x: 0.9, y: 0)))
    }
}
