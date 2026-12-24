import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Files put together byte by byte, without the code that writes Photon's own.
struct Bytes {
    var d = Data()
    mutating func u8(_ v: Int) { d.append(UInt8(v & 255)) }
    mutating func u16(_ v: Int) { u8(v >> 8); u8(v) }
    mutating func u32(_ v: Int) { u16(v >> 16); u16(v) }
    mutating func f64(_ v: Double) { let b = v.bitPattern; u32(Int(b >> 32)); u32(Int(b & 0xFFFF_FFFF)) }
    mutating func ascii(_ s: String) { d.append(contentsOf: s.utf8) }
    mutating func text(_ s: String) { let u = Array(s.utf16); u32(u.count + 1); u.forEach { u16(Int($0)) }; u16(0) }
    mutating func id(_ s: String) { if s.utf8.count == 4 { u32(0) } else { u32(s.utf8.count) }; ascii(s) }
    mutating func raw(_ b: [UInt8]) { d.append(contentsOf: b) }
    mutating func pad4() { while d.count % 4 != 0 { u8(0) } }

    // descriptor values
    mutating func object(_ cls: String, _ items: [(String, (inout Bytes) -> Void)]) {
        u32(1); u16(0); id(cls); u32(items.count)
        for (k, v) in items { id(k); v(&self) }
    }
    static func str(_ s: String) -> (inout Bytes) -> Void { { $0.ascii("TEXT"); $0.text(s) } }
    static func num(_ v: Double, _ unit: String) -> (inout Bytes) -> Void { { $0.ascii("UntF"); $0.ascii(unit); $0.f64(v) } }
    static func pct(_ v: Double) -> (inout Bytes) -> Void { num(v, "#Prc") }
    static func long(_ v: Int) -> (inout Bytes) -> Void { { $0.ascii("long"); $0.u32(v) } }
    static func yes(_ v: Bool) -> (inout Bytes) -> Void { { $0.ascii("bool"); $0.u8(v ? 1 : 0) } }
    static func pick(_ t: String, _ v: String) -> (inout Bytes) -> Void { { $0.ascii("enum"); $0.id(t); $0.id(v) } }
    static func obj(_ cls: String, _ i: [(String, (inout Bytes) -> Void)]) -> (inout Bytes) -> Void { { $0.ascii("Objc"); $0.object(cls, i) } }
    static func list(_ l: [(inout Bytes) -> Void]) -> (inout Bytes) -> Void { { b in b.ascii("VlLs"); b.u32(l.count); l.forEach { $0(&b) } } }

    mutating func block(_ key: String, _ body: Data) { ascii("8BIM"); ascii(key); u32(body.count); d.append(body); pad4() }
    static func descriptor(_ items: [(String, (inout Bytes) -> Void)]) -> Data { var b = Bytes(); b.u32(16); b.object("null", items); return b.d }
}

/// A 5 × 4 tip: every pixel its own number.
private let small: [UInt8] = (0..<20).map { UInt8($0 * 13) }

struct BrushFileTests {
    private static func bounds(_ b: inout Bytes, _ w: Int, _ h: Int) { b.u32(0); b.u32(0); b.u32(h); b.u32(w) }

    /// One brush of version 6 or later in 'samp'.
    private static func sample(_ id: String, minor: Int, w: Int, h: Int, depth: Int, how: Int, _ px: [UInt8]) -> Data {
        var b = Bytes()
        b.u8(id.utf8.count); b.ascii(id)
        b.raw([UInt8](repeating: 0, count: minor == 1 ? 10 : 264))
        bounds(&b, w, h); b.u16(depth); b.u8(how); b.raw(px)
        var o = Bytes(); o.u32(b.d.count); o.d.append(b.d); o.pad4()
        return o.d
    }

    @Test func versionOneHasRoundAndSampledBrushes() throws {
        var f = Bytes()
        f.u16(1); f.u16(2)
        f.u16(1); f.u32(14); f.u32(0); f.u16(25); f.u16(45); f.u16(50); f.u16(-30); f.u16(80)
        f.u16(2); f.u32(4 + 2 + 1 + 8 + 16 + 3 + 20); f.u32(0); f.u16(40); f.u8(1); for _ in 0..<4 { f.u16(0) }
        Self.bounds(&f, 5, 4); f.u16(8); f.u8(0); f.raw(small)
        let c = try BrushFile.read(f.d)
        let l = c.sheet.loose
        #expect(c.version == 1 && l.count == 2 && c.skipped == 0)
        #expect(l[0].brush.tip == BrushTip(diameter: 45, hardness: 0.8, spacing: 0.25, angle: -30, roundness: 0.5))
        let t = try #require(BrushTips.image(l[1].brush.tip.sample ?? ""))
        #expect(t.width == 5 && t.height == 4 && t.pixels.map { UInt8($0 >> 8) } == small)
        #expect(l[1].brush.tip.spacing == 0.4 && l[1].brush.tip.diameter == 5)
    }

    @Test func versionTwoNamesItsBrushesAndPacksThem() throws {
        var body = Bytes()
        body.u32(0); body.u16(15); body.text("Émoussé"); body.u8(1); for _ in 0..<4 { body.u16(0) }
        Self.bounds(&body, 6, 3); body.u16(8); body.u8(1)
        // rows: 6 the same; 1 literal run of 6; 3 the same then 3 literals
        let rows: [[UInt8]] = [[0xFB, 200], [5, 1, 2, 3, 4, 5, 6], [0xFE, 9, 2, 7, 8, 9]]
        rows.forEach { body.u16($0.count) }; rows.forEach { body.raw($0) }
        var f = Bytes(); f.u16(2); f.u16(1); f.u16(2); f.u32(body.d.count); f.d.append(body.d)
        let p = try #require(try BrushFile.read(f.d).sheet.loose.first)
        let t = try #require(BrushTips.image(p.brush.tip.sample ?? ""))
        #expect(p.name == "Émoussé")
        #expect(t.pixels.map { UInt8($0 >> 8) } == [200, 200, 200, 200, 200, 200, 1, 2, 3, 4, 5, 6, 9, 9, 9, 7, 8, 9])
    }

    /// Version 6.1, 6.2, 7.2 and 10.2: 8 and 16 bits, raw and packed, with names and every setting.
    @Test(arguments: [(6, 1), (6, 2), (7, 2), (10, 2)]) func laterVersionsHaveSettings(_ v: (Int, Int)) throws {
        // 16 bits as Photoshop has them, 0…32768: 3 × 2, packed
        let deep = [0, 32768, 16384, 8192, 1, 32767]
        var packed = Bytes()
        for r in 0..<2 { _ = r; packed.u16(7) }
        for r in 0..<2 { packed.u8(5); for x in 0..<3 { packed.u16(deep[r * 3 + x]) } }
        var samp = Self.sample("$aaaa-1", minor: v.1, w: 5, h: 4, depth: 8, how: 0, small)
        samp.append(Self.sample("$bbbb-2", minor: v.1, w: 3, h: 2, depth: 16, how: 1, Array(packed.d)))

        func dyn(_ control: Int, _ jitter: Double, _ steps: Int = 25, _ least: Double = 0) -> (inout Bytes) -> Void {
            Bytes.obj("brVr", [("bVTy", Bytes.long(control)), ("fStp", Bytes.long(steps)), ("jitter", Bytes.pct(jitter)), ("Mnm ", Bytes.pct(least))])
        }
        let first: [(String, (inout Bytes) -> Void)] = [
            ("Nm  ", Bytes.str("Dry One")),
            ("Brsh", Bytes.obj("sampledBrush", [("Dmtr", Bytes.num(90, "#Pxl")), ("Angl", Bytes.num(30, "#Ang")), ("Rndn", Bytes.pct(70)), ("Nm  ", Bytes.str("x")),
                                                 ("Spcn", Bytes.pct(12)), ("Intr", Bytes.yes(true)), ("flipX", Bytes.yes(true)), ("flipY", Bytes.yes(false)), ("sampledData", Bytes.str("$bbbb-2"))])),
            ("useTipDynamics", Bytes.yes(true)), ("flipX", Bytes.yes(false)), ("flipY", Bytes.yes(true)), ("minimumDiameter", Bytes.pct(20)), ("minimumRoundness", Bytes.pct(35)),
            ("tiltScale", Bytes.pct(150)), ("szVr", dyn(2, 40)), ("angleDynamics", dyn(6, 10)), ("roundnessDynamics", dyn(1, 0, 60)),
            ("useScatter", Bytes.yes(true)), ("Cnt ", Bytes.long(4)), ("bothAxes", Bytes.yes(true)), ("countDynamics", dyn(0, 50)), ("scatterDynamics", dyn(3, 250)),
            ("dualBrush", Bytes.obj("dualBrush", [("useDualBrush", Bytes.yes(true)), ("Flip", Bytes.yes(true)),
                ("Brsh", Bytes.obj("computedBrush", [("Dmtr", Bytes.num(20, "#Pxl")), ("Hrdn", Bytes.pct(60)), ("Angl", Bytes.num(0, "#Ang")), ("Rndn", Bytes.pct(100)), ("Spcn", Bytes.pct(25)), ("Intr", Bytes.yes(true))])),
                ("BlnM", Bytes.pick("BlnM", "CBrn")), ("useScatter", Bytes.yes(true)), ("Spcn", Bytes.pct(33)), ("Cnt ", Bytes.long(2)), ("bothAxes", Bytes.yes(false)), ("scatterDynamics", dyn(0, 110))])),
            ("usePaintDynamics", Bytes.yes(true)), ("prVr", dyn(2, 5)), ("opVr", dyn(1, 25, 80, 10)),
            ("useColorDynamics", Bytes.yes(true)), ("clVr", dyn(2, 15)), ("H   ", Bytes.pct(8)), ("Strt", Bytes.pct(9)), ("Brgh", Bytes.pct(10)), ("purity", Bytes.pct(-20)),
            ("Wtdg", Bytes.yes(true)), ("Nose", Bytes.yes(true)), ("Rpt ", Bytes.yes(false)), ("useBrushSize", Bytes.yes(false)),
            ("useBrushPose", Bytes.yes(true)), ("brushPosePressure", Bytes.pct(45)), ("brushPoseTiltX", Bytes.long(-50)), ("overridePosePressure", Bytes.yes(true)),
            ("toolOptions", Bytes.obj("PbTl", [("flow", Bytes.long(35)), ("Opct", Bytes.long(80)), ("Md  ", Bytes.pick("BlnM", "Mltp"))])),
        ]
        let second: [(String, (inout Bytes) -> Void)] = [("Nm  ", Bytes.str("Plain")), ("Brsh", Bytes.obj("sampledBrush", [("Dmtr", Bytes.num(5, "#Pxl")), ("sampledData", Bytes.str("$aaaa-1"))]))]
        let third: [(String, (inout Bytes) -> Void)] = [("Nm  ", Bytes.str("Lost")), ("Brsh", Bytes.obj("sampledBrush", [("Dmtr", Bytes.num(5, "#Pxl")), ("sampledData", Bytes.str("$gone"))]))]
        var f = Bytes()
        f.u16(v.0); f.u16(v.1)
        f.block("samp", samp)
        f.block("desc", Bytes.descriptor([("Brsh", Bytes.list([Bytes.obj("brushPreset", first), Bytes.obj("brushPreset", second), Bytes.obj("brushPreset", third)]))]))
        f.block("phry", Bytes.descriptor([("hierarchy", Bytes.list([
            Bytes.obj("Grup", [("Nm  ", Bytes.str("Inks")), ("zuid", Bytes.str("1"))]), Bytes.obj("preset", []), Bytes.obj("groupEnd", []), Bytes.obj("preset", []), Bytes.obj("preset", []),
        ]))]))
        let c = try BrushFile.read(f.d)
        #expect(c.version == v.0 && c.skipped == 1)
        #expect(c.sheet.groups.map(\.name) == ["Inks"] && c.sheet.groups[0].brushes.map(\.name) == ["Dry One"] && c.sheet.loose.map(\.name) == ["Plain"])
        let p = c.sheet.groups[0].brushes[0], s = p.brush
        let t = try #require(BrushTips.image(s.tip.sample ?? ""))
        #expect(t.deep && t.width == 3 && t.height == 2 && t.pixels[1] == 65535 && abs(Int(t.pixels[2]) - 32768) <= 1 && abs(Int(t.pixels[3]) - 16384) <= 1)
        #expect(s.tip.diameter == 90 && s.tip.angle == 30 && s.tip.roundness == 0.7 && s.tip.spacing == 0.12 && s.tip.flipX && !s.tip.flipY)
        let sh = try #require(s.shape)
        #expect(sh.size == BrushDynamic(jitter: 0.4, control: .penPressure, minimum: 0.2) && sh.angle.control == .direction && sh.angle.jitter == 0.1)
        #expect(sh.roundness == BrushDynamic(control: .fade, fade: 60, minimum: 0.35) && sh.tiltScale == 1.5 && !sh.flipXJitter && sh.flipYJitter)
        let sc = try #require(s.scatter)
        #expect(sc.scatter.jitter == 2.5 && sc.scatter.control == .penTilt && sc.bothAxes && sc.count == 4 && sc.countJitter.jitter == 0.5)
        let d = try #require(s.dual)
        #expect(d.tip.diameter == 20 && d.tip.hardness == 0.6 && d.tip.spacing == 0.33 && d.mode == .colorBurn && d.flip && abs(d.scatter - 1.1) < 1e-9 && d.count == 2)
        #expect(s.transfer?.flow == BrushDynamic(jitter: 0.05, control: .penPressure) && s.transfer?.opacity == BrushDynamic(jitter: 0.25, control: .fade, fade: 80, minimum: 0.1))
        #expect(s.color?.hue == 0.08 && s.color?.purity == -0.2 && s.color?.foregroundBackground.control == .penPressure)
        #expect(s.wetEdges && s.noise && !s.buildUp && !p.keepsSize && s.pose?.pressure == 0.45 && s.pose?.tiltX == -0.5 && s.pose?.overridePressure == true)
        #expect(p.tool == BrushToolOptions(opacity: 0.8, flow: 0.35, mode: .multiply))
    }

    @Test func withoutSettingsTheTipsStillComeIn() throws {
        var f = Bytes(); f.u16(6); f.u16(1)
        f.block("samp", Self.sample("$a", minor: 1, w: 5, h: 4, depth: 8, how: 0, small))
        let c = try BrushFile.read(f.d)
        #expect(c.sheet.loose.count == 1 && c.summary != nil)
    }

    @Test func otherFilesAreRefusedInWords() {
        func why(_ d: Data) -> String { do { _ = try BrushFile.read(d, name: "a.abr"); return "" } catch { return error.localizedDescription } }
        #expect(why(Data()).contains("isn't a brush file"))
        #expect(why(Data("GIF89a…".utf8)).contains("isn't a brush file"))
        #expect(why(Data([0, 4, 0, 1])).contains("version 4"))
        #expect(why(Data([0, 1, 0, 9, 0, 2])).contains("damaged"))
        #expect(why(Data([0, 1, 0, 0])).contains("no brushes"))
    }

    /// Cut short or with any byte wrong it says so or reads less; it never crashes.
    @Test func damageNeverCrashes() throws {
        var s = BrushSheet.standard
        s.groups = [BrushGroup("A", [s.groups[1].brushes[0], s.groups[3].brushes[1]])]
        BrushTips.add(BrushTipImage(width: 5, height: 4, bytes: small)!)
        let whole = try BrushFile.data(s)
        for n in stride(from: 0, to: whole.count, by: max(whole.count / 150, 1)) { _ = try? BrushFile.read(whole.prefix(n)) }
        var r = PatternRNG(seed: 5)
        for _ in 0..<250 {
            var d = whole
            for _ in 0..<3 { d[Int(r.next() % UInt64(d.count))] = UInt8(truncatingIfNeeded: r.next()) }
            _ = try? BrushFile.read(d)
        }
    }

    @Test func exportComesBackTheSame() throws {
        var sheet = BrushSheet.standard
        let deep = BrushTipImage(width: 7, height: 3, pixels: (0..<21).map { UInt16($0 * 3120) }, deep: true)!
        BrushTips.add(deep)
        var s = BrushSettings(tip: BrushTip(diameter: 44, spacing: 0.3, sample: deep.id))
        s.pose = BrushPose(); s.pose?.tiltX = 0.25; s.transfer = BrushTransfer(); s.transfer?.wetness.jitter = 0.2
        sheet.add(BrushPreset("Sixteen", s, keepsSize: false, tool: BrushToolOptions(opacity: 0.5, flow: 0.25, mode: .screen)))
        let data = try BrushFile.data(sheet)
        #expect(Array(data.prefix(12)) == [0, 10, 0, 2] + Array("8BIMsamp".utf8))
        let back = try BrushFile.read(data)
        #expect(back.skipped == 0 && back.summary == nil)
        #expect(back.sheet.groups.map(\.name) == sheet.groups.map(\.name))
        for (a, b) in zip(sheet.all, back.sheet.all) {
            #expect(a.name == b.name && a.keepsSize == b.keepsSize && a.tool == b.tool)
            if a.name != "Sixteen" {
                #expect(a.brush.tip.sample == b.brush.tip.sample)
                var x = a.brush, y = b.brush
                // what a file has no place for: a hidden section's numbers, a sampled tip's hardness
                for i in [\BrushSettings.tip.hardness] where x.tip.sample != nil { x[keyPath: i] = 1; y[keyPath: i] = 1 }
                x.dual?.tip.hardness = 1; y.dual?.tip.hardness = 1
                x.smoothing = true; y.smoothing = true
                #expect(close(x, y), "\(a.name)")
            }
        }
        let t = try #require(BrushTips.image(back.sheet.loose[0].brush.tip.sample ?? ""))
        #expect(t.deep && zip(t.pixels, deep.pixels).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        #expect(back.sheet.loose[0].brush.pose?.tiltX == 0.25 && back.sheet.loose[0].brush.transfer?.wetness.jitter == 0.2)
    }

    /// The same but for the last bits percentages lose.
    private func close(_ a: BrushSettings, _ b: BrushSettings) -> Bool {
        func rounded(_ s: BrushSettings) -> String {
            let o = try! JSONSerialization.jsonObject(with: try! JSONEncoder().encode(s))
            func walk(_ v: Any) -> Any {
                if let d = v as? [String: Any] { return d.mapValues(walk) }
                if let n = v as? NSNumber { return String(format: "%.6f", n.doubleValue) }
                return v
            }
            return String(decoding: try! JSONSerialization.data(withJSONObject: walk(o), options: .sortedKeys), as: UTF8.self)
        }
        return rounded(a) == rounded(b)
    }

    @Test func theLibraryImportsExportsAndRemembers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brushes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = BrushLibrary(file: dir.appendingPathComponent("Brushes.json"))
        #expect(lib.sheet == .standard)
        let tip = BrushTipImage(width: 5, height: 4, bytes: small)!
        BrushTips.add(tip)
        let mine = BrushPreset("Mine", BrushSettings(tip: BrushTip(diameter: 50, sample: tip.id)))
        let file = dir.appendingPathComponent("My Set.abr")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try BrushFile.write(BrushSheet(loose: [mine]), to: file)
        try lib.importFile(file)
        #expect(lib.sheet.groups.last?.name == "My Set" && lib.sheet.groups.count == BrushSheet.standard.groups.count + 1)
        #expect(FileManager.default.fileExists(atPath: lib.tips.appendingPathComponent(tip.id).path))
        try lib.importFile(file, replacing: true)
        #expect(lib.sheet.groups.map(\.name) == ["My Set"])
        lib.used(mine); lib.used(BrushSheet.standard.all[0]); lib.used(mine)
        #expect(lib.recent.map(\.name) == ["Mine", BrushSheet.standard.all[0].name])
    }

    @Test func aTipSurvivesItsFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tips-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for deep in [false, true] {
            let t = BrushTipImage(width: 9, height: 5, pixels: (0..<45).map { UInt16($0) * (deep ? 1450 : 5 * 257) }, deep: deep)!
            try BrushTips.save(t, in: dir)
            BrushTips.look(in: dir)
            let back = try #require(BrushTips.image(t.id))
            #expect(back.pixels == t.pixels && back.deep == deep)
        }
    }

    @Test func defineBrushPresetReadsDarkness() throws {
        let c = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: 10, y: 5, width: 12, height: 8))
        let p = try #require(BrushPreset.define("Block", from: c.makeImage()!))
        let t = try #require(BrushTips.image(p.brush.tip.sample ?? ""))
        #expect(t.width == 12 && t.height == 8 && t.pixels.allSatisfy { $0 > 65000 } && p.brush.tip.diameter == 12)
        c.clear(CGRect(x: 0, y: 0, width: 40, height: 30))
        #expect(BrushPreset.define("Nothing", from: c.makeImage()!) == nil)
    }
}
