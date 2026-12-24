import Foundation

/// Photon adjustments as Photoshop adjustment-layer blocks and back (Adobe's PSD spec, "Adjustment
/// layer" additional layer information): Brightness/Contrast ('brit' + 'CgEd'), Levels ('levl'),
/// Curves ('curv'), Exposure ('expA'), Vibrance ('vibA'), Hue/Saturation ('hue2'), Color Balance
/// ('blnc'), Black & White ('blwh'), Photo Filter ('phfl'), Channel Mixer ('mixr'), Selective
/// Color ('selc'), Invert ('nvrt'), Posterize ('post'), Threshold ('thrs'), Gradient Map ('grdm')
/// and Solid Color ('SoCo', a fill layer). Light & Color (develop) and Retouch have no Photoshop
/// counterpart: `blocks` returns nil for them and the exporter bakes them into pixels.
enum PSDAdjustments {
    /// Every block key this file reads.
    static let keys: Set<String> = ["brit", "CgEd", "levl", "curv", "expA", "vibA", "hue2", "blnc", "blwh", "phfl", "mixr", "selc",
                                    "nvrt", "post", "thrs", "grdm"]
    /// Adjustment and fill-layer keys Photoshop writes that Photon can't read (the layer is skipped).
    static let unreadable: Set<String> = ["hue ", "GdFl", "PtFl", "lrFX"]

    /// Hue/Saturation's default ranges (begin ramp, begin sustain, end sustain, end ramp), reds…magentas.
    static let hueRanges: [[Int]] = [[315, 345, 15, 45], [15, 45, 75, 105], [75, 105, 135, 165],
                                     [135, 165, 195, 225], [195, 225, 255, 285], [255, 285, 315, 345]]

    // MARK: Writing

    /// A colour in the old blocks: its space (0 RGB, 2 CMYK, where 0 is all the ink) and four values.
    private static func put(_ c: RGB, _ b: inout PSDBytes) {
        if let l = c.ink?.lab {                                                   // 7 is Lab, in hundredths
            b.u16(7); b.i16(Int((l.l * 100).rounded())); b.i16(Int((l.a * 100).rounded())); b.i16(Int((l.b * 100).rounded())); b.i16(0)
            return
        }
        b.u16(c.ink == nil ? 0 : 2)
        for v in c.ink.map({ $0.values.map { 1 - $0 } }) ?? [c.r, c.g, c.b, 0] { b.u16(UInt16(min(max(v, 0), 1) * 65535)) }
    }
    private static func color(space: UInt16, _ v: [Double]) -> RGB? {
        func signed(_ v: Double) -> Double { Double(Int16(truncatingIfNeeded: Int((v * 65535).rounded()))) / 100 }
        return switch space {
        case 0: RGB(v[0], v[1], v[2])
        case 7: InkProfile.lab(LabColor(l: v[0] * 655.35, a: signed(v[1]), b: signed(v[2])))
        case 2: InkProfile.working.color(Ink(1 - v[0], 1 - v[1], 1 - v[2], 1 - v[3]))
        default: nil
        }
    }

    /// `ink`: for a CMYK file, whose Levels, Curves and Channel Mixer have a fourth channel.
    static func blocks(_ a: Adjustment, ink: Bool = false) -> [PSDFile.Block]? {
        func block(_ key: String, _ fill: (inout PSDBytes) -> Void) -> [PSDFile.Block] {
            var b = PSDBytes(); fill(&b); return [PSDFile.Block(key: key, data: b.data)]
        }
        func r(_ v: Double) -> Int { Int(v.rounded()) }
        switch a {
        case .brightnessContrast(let p):
            var brit = PSDBytes()
            brit.i16(r(p.brightness)); brit.i16(r(p.contrast)); brit.i16(127); brit.u8(0); brit.u8(0)
            let cg = PSDDescriptor("null", [("Vrsn", .long(1)), ("Brgh", .long(r(p.brightness))), ("Cntr", .long(r(p.contrast))),
                                            ("means", .long(127)), ("Lab ", .bool(false)), ("useLegacy", .bool(false)), ("Auto", .bool(false))])
            return [PSDFile.Block(key: "brit", data: brit.data), PSDFile.Block(key: "CgEd", data: cg.blockData)]

        case .levels(let p):
            return block("levl") { b in
                b.u16(2)
                let all = [p.rgb, p.red, p.green, p.blue] + (ink ? [p.black ?? LevelsChannel()] : [])
                for c in all {
                    b.i16(min(max(r(c.inBlack), 0), 253)); b.i16(min(max(r(c.inWhite), 2), 255))
                    b.i16(min(max(r(c.outBlack), 0), 255)); b.i16(min(max(r(c.outWhite), 0), 255))
                    b.i16(min(max(r(c.gamma * 100), 10), 999))
                }
                for _ in all.count..<29 { b.i16(0); b.i16(255); b.i16(0); b.i16(255); b.i16(100) }
            }

        case .curves(let p):
            let all = [p.rgb, p.red, p.green, p.blue] + (ink ? [p.black ?? Curves.identity] : [])
            let used = all.indices.filter { $0 == 0 || all[$0] != Curves.identity }
            func points(_ c: [CurvePoint]) -> [(Int, Int)] {
                c.map { (min(max(r($0.y), 0), 255), min(max(r($0.x), 0), 255)) }.sorted { $0.1 < $1.1 }
            }
            return block("curv") { b in
                b.u8(0); b.u16(1)
                b.u32(UInt32(used.reduce(0) { $0 | (1 << $1) }))
                for i in used {
                    let pts = points(all[i])
                    b.u16(UInt16(pts.count)); for (o, x) in pts { b.u16(UInt16(o)); b.u16(UInt16(x)) }
                }
                b.key("Crv "); b.u16(4); b.u32(UInt32(used.count))
                for i in used {
                    let pts = points(all[i])
                    b.u16(UInt16(i)); b.u16(UInt16(pts.count)); for (o, x) in pts { b.u16(UInt16(o)); b.u16(UInt16(x)) }
                }
            }

        case .exposure(let p):
            return block("expA") { b in b.u16(1); b.f32(p.exposure); b.f32(p.offset); b.f32(p.gamma) }

        case .vibrance(let p):
            return [PSDFile.Block(key: "vibA", data: PSDDescriptor("null", [("vibrance", .long(r(p.vibrance))), ("Strt", .long(r(p.saturation)))]).blockData)]

        case .hueSaturation(let p):
            return block("hue2") { b in
                b.u16(2); b.u8(p.colorize ? 1 : 0); b.u8(0)
                let sat = p.colorize && p.master.saturation == 0 ? 25 : p.master.saturation
                if p.colorize {
                    b.i16(r(p.master.hue)); b.i16(r(sat)); b.i16(r(p.master.lightness))
                    b.i16(0); b.i16(0); b.i16(0)
                } else {
                    b.i16(0); b.i16(25); b.i16(0)
                    b.i16(r(p.master.hue)); b.i16(r(p.master.saturation)); b.i16(r(p.master.lightness))
                }
                for i in 0..<6 {
                    for v in hueRanges[i] { b.i16(v) }
                    let s = i < p.ranges.count ? p.ranges[i] : HSLShift()
                    b.i16(r(s.hue)); b.i16(r(s.saturation)); b.i16(r(s.lightness))
                }
            }

        case .colorBalance(let p):
            return block("blnc") { b in
                for set in [p.shadows, p.midtones, p.highlights] { for i in 0..<3 { b.i16(r(i < set.count ? set[i] : 0)) } }
                b.u8(p.preserveLuminosity ? 1 : 0); b.u8(0)
            }

        case .blackWhite(let p):
            let w = p.weights.count == 6 ? p.weights : BlackWhite().weights
            let t = p.tintColor
            let d = PSDDescriptor("null", [
                ("Rd  ", .long(r(w[0]))), ("Yllw", .long(r(w[1]))), ("Grn ", .long(r(w[2]))),
                ("Cyn ", .long(r(w[3]))), ("Bl  ", .long(r(w[4]))), ("Mgnt", .long(r(w[5]))),
                ("useTint", .bool(p.tint)),
                ("tintColor", .object(PSDDescriptor("RGBC", [("Rd  ", .double(t.r * 255)), ("Grn ", .double(t.g * 255)), ("Bl  ", .double(t.b * 255))]))),
                ("bwPresetKind", .long(1)), ("blackAndWhitePresetFileName", .text("")),
            ])
            return [PSDFile.Block(key: "blwh", data: d.blockData)]

        case .photoFilter(let p):
            return block("phfl") { b in
                b.u16(2)
                put(p.color, &b)
                b.u32(UInt32(min(max(r(p.density), 0), 100))); b.u8(p.preserveLuminosity ? 1 : 0); b.u8(0)
            }

        case .channelMixer(let p):
            func row(_ a: [Double], _ b: inout PSDBytes) {
                let v = a.count == 4 ? a : [0, 0, 0, 0]
                b.i16(r(v[0])); b.i16(r(v[1])); b.i16(r(v[2])); b.i16(0); b.i16(r(v[3]))
            }
            return block("mixr") { b in
                b.u16(1); b.u16(p.monochrome ? 1 : 0)
                if ink { for row in p.inkRows { for i in 0..<5 { b.i16(r(row[i])) } }; return }
                row(p.red, &b); row(p.green, &b); row(p.blue, &b); row([0, 0, 0, 0], &b)
            }

        case .selectiveColor(let p):
            return block("selc") { b in
                b.u16(1); b.u16(p.absolute ? 1 : 0)
                b.zeros(8)
                for i in 0..<9 {
                    let v = i < p.cmyk.count && p.cmyk[i].count == 4 ? p.cmyk[i] : [0, 0, 0, 0]
                    for x in v { b.i16(r(x)) }
                }
            }

        case .invert:
            return [PSDFile.Block(key: "nvrt", data: Data())]
        case .posterize(let levels):
            return block("post") { b in b.u16(UInt16(min(max(r(levels), 2), 255))); b.u16(0) }
        case .threshold(let level):
            return block("thrs") { b in b.u16(UInt16(min(max(r(level), 1), 255))); b.u16(0) }

        case .gradientMap(let p):
            return block("grdm") { b in
                b.u16(1); b.u8(p.reverse ? 1 : 0); b.u8(0)
                b.unicode("Custom")
                let stops = p.stops.isEmpty ? GradientMap().stops : p.stops.sorted { $0.location < $1.location }
                b.u16(UInt16(stops.count))
                for s in stops {
                    b.u32(UInt32(min(max(s.location, 0), 1) * 4096)); b.u32(50)
                    put(s.color, &b)
                    b.u16(0)
                }
                b.u16(2)
                for loc in [0, 4096] { b.u32(UInt32(loc)); b.u32(50); b.u16(255) }
                b.u16(2); b.u16(4096); b.u16(32); b.u16(0)
                b.u32(0); b.u16(0); b.u16(1)
                b.u32(2048); b.u16(3)
                for _ in 0..<4 { b.u16(0) }
                for _ in 0..<4 { b.u16(32768) }
                b.u16(0)
            }

        case .solidColor(let c):
            return [soco(c)]
        case .develop, .retouch, .colorLookup:       // Color Lookup: see PSDColorLookup (ColorLookup.swift)
            return nil
        }
    }

    /// A Solid Color fill layer's block.
    static func soco(_ c: RGB) -> PSDFile.Block {
        let d = PSDDescriptor("null", [("Clr ", PSDEffects.color(c))])
        return PSDFile.Block(key: "SoCo", data: d.blockData)
    }

    // MARK: Reading

    /// The solid colour of a 'SoCo' fill layer.
    static func solidColor(_ r: PSDLayerRecord) -> RGB? {
        guard let d = r.block("SoCo"), let desc = try? PSDDescriptor.read(block: d), let c = desc.object("Clr ") else { return nil }
        return color(c)
    }

    /// An RGBC (0…255), greyscale or HSB colour descriptor as RGB 0…1.
    static func color(_ c: PSDDescriptor) -> RGB? {
        if let r = c.number("Rd  "), let g = c.number("Grn "), let b = c.number("Bl  ") { return RGB(r / 255, g / 255, b / 255) }
        if let y = c.number("Cyn "), let m = c.number("Mgnt"), let w = c.number("Ylw "), let k = c.number("Blck") {
            return InkProfile.working.color(Ink(y / 100, m / 100, w / 100, k / 100))
        }
        if let l = c.number("Lmnc"), let a = c.number("A   "), let b = c.number("B   ") { return InkProfile.lab(LabColor(l: l, a: a, b: b)) }
        if let g = c.number("Gry ") { let v = 1 - g / 100; return RGB(v, v, v) }
        return nil
    }

    /// True when a 'hue2' block moved a colour range away from Photoshop's defaults (Photon's
    /// Hue/Saturation ranges are fixed, so such edits land on the default ranges).
    static func hasCustomHueRanges(_ rec: PSDLayerRecord) -> Bool {
        guard let d = rec.block("hue2"), d.count >= 100 else { return false }
        var c = PSDCursor(d, from: 16)
        for i in 0..<6 {
            guard let v = try? (0..<4).map({ _ in try c.i16() }), (try? c.skip(6)) != nil else { return false }
            if v != hueRanges[i] { return true }
        }
        return false
    }

    /// The adjustment a record's blocks describe, if Photon has it.
    static func adjustment(_ rec: PSDLayerRecord, ink: Bool = false) -> Adjustment? {
        for blk in rec.blocks where keys.contains(blk.key) {
            if let a = try? adjustment(blk.key, blk.data, rec, ink: ink) { return a }
        }
        return nil
    }

    static func adjustment(_ key: String, _ data: Data, _ rec: PSDLayerRecord, ink: Bool = false) throws -> Adjustment? {
        var c = PSDCursor(data)
        switch key {
        case "CgEd":
            let d = try PSDDescriptor.read(block: data)
            var p = BrightnessContrast()
            p.brightness = d.number("Brgh") ?? 0; p.contrast = d.number("Cntr") ?? 0
            return .brightnessContrast(p)
        case "brit":
            if let cg = rec.block("CgEd"), let a = try? adjustment("CgEd", cg, rec) { return a }
            var p = BrightnessContrast()
            p.brightness = Double(try c.i16()); p.contrast = Double(try c.i16())
            return .brightnessContrast(p)

        case "levl":
            _ = try c.u16()
            var chans: [LevelsChannel] = []
            for _ in 0..<(ink ? 5 : 4) {
                var l = LevelsChannel()
                l.inBlack = Double(try c.i16()); l.inWhite = Double(try c.i16())
                l.outBlack = Double(try c.i16()); l.outWhite = Double(try c.i16())
                l.gamma = Double(try c.i16()) / 100
                chans.append(l)
            }
            var p = Levels()
            p.rgb = chans[0]; p.red = chans[1]; p.green = chans[2]; p.blue = chans[3]
            if ink, chans[4] != LevelsChannel() { p.black = chans[4] }
            return .levels(p)

        case "curv":
            let isMap = try c.u8()
            _ = try c.u16()
            let bits = try c.u32()
            guard isMap == 0 else { return nil }
            var curves: [Int: [CurvePoint]] = [:]
            for i in 0..<32 where bits & (1 << UInt32(i)) != 0 {
                let n = Int(try c.u16())
                var pts: [CurvePoint] = []
                for _ in 0..<n { let o = Double(try c.u16()); pts.append(CurvePoint(Double(try c.u16()), o)) }
                curves[i] = pts
            }
            // Photoshop's newer list (any channel order), when present, wins
            if c.remaining >= 10, (try? c.key()) == "Crv " {
                _ = try c.u16()
                let n = Int(try c.u32())
                var extra: [Int: [CurvePoint]] = [:]
                for _ in 0..<n {
                    let ch = Int(try c.u16()), m = Int(try c.u16())
                    var pts: [CurvePoint] = []
                    for _ in 0..<m { let o = Double(try c.u16()); pts.append(CurvePoint(Double(try c.u16()), o)) }
                    extra[ch] = pts
                }
                if !extra.isEmpty { curves = extra }
            }
            var p = Curves()
            func pick(_ i: Int) -> [CurvePoint] {
                guard let pts = curves[i], pts.count >= 2 else { return Curves.identity }
                return pts.sorted { $0.x < $1.x }
            }
            p.rgb = pick(0); p.red = pick(1); p.green = pick(2); p.blue = pick(3)
            if ink, pick(4) != Curves.identity { p.black = pick(4) }
            return .curves(p)

        case "expA":
            _ = try c.u16()
            var p = ExposureAdjust()
            p.exposure = try c.f32(); p.offset = try c.f32(); p.gamma = try c.f32()
            return .exposure(p)

        case "vibA":
            let d = try PSDDescriptor.read(block: data)
            var p = VibranceAdjust()
            p.vibrance = d.number("vibrance") ?? 0; p.saturation = d.number("Strt") ?? 0
            return .vibrance(p)

        case "hue2":
            guard try c.u16() == 2 else { return nil }
            let colorize = try c.u8() != 0
            _ = try c.u8()
            let ch = try c.i16(), cs = try c.i16(), cl = try c.i16()
            let mh = try c.i16(), ms = try c.i16(), ml = try c.i16()
            var p = HueSaturation()
            p.colorize = colorize
            p.master = HSLShift()
            if colorize { p.master.hue = Double(ch); p.master.saturation = Double(cs); p.master.lightness = Double(cl) }
            else { p.master.hue = Double(mh); p.master.saturation = Double(ms); p.master.lightness = Double(ml) }
            for i in 0..<6 {
                try c.skip(8)
                var s = HSLShift()
                s.hue = Double(try c.i16()); s.saturation = Double(try c.i16()); s.lightness = Double(try c.i16())
                p.ranges[i] = s
            }
            return .hueSaturation(p)

        case "blnc":
            var p = ColorBalance()
            p.shadows = [Double(try c.i16()), Double(try c.i16()), Double(try c.i16())]
            p.midtones = [Double(try c.i16()), Double(try c.i16()), Double(try c.i16())]
            p.highlights = [Double(try c.i16()), Double(try c.i16()), Double(try c.i16())]
            p.preserveLuminosity = c.remaining >= 1 ? try c.u8() != 0 : true
            return .colorBalance(p)

        case "blwh":
            let d = try PSDDescriptor.read(block: data)
            var p = BlackWhite()
            let def = BlackWhite().weights
            p.weights = ["Rd  ", "Yllw", "Grn ", "Cyn ", "Bl  ", "Mgnt"].enumerated().map { d.number($1) ?? def[$0] }
            p.tint = d.bool("useTint") ?? false
            if let t = d.object("tintColor"), let rgb = color(t) { p.tintColor = rgb }
            return .blackWhite(p)

        case "phfl":
            let version = try c.u16()
            var p = PhotoFilter()
            if version == 3 {
                let L = Double(try c.i32()) / 100, A = Double(try c.i32()) / 100, B = Double(try c.i32()) / 100
                p.color = labToRGB(L, A, B)
            } else {
                let space = try c.u16()
                let v = [Double(try c.u16()), Double(try c.u16()), Double(try c.u16()), Double(try c.u16())].map { $0 / 65535 }
                if let c = color(space: space, v) { p.color = c }
            }
            p.density = Double(try c.u32())
            p.preserveLuminosity = c.remaining >= 1 ? try c.u8() != 0 : true
            return .photoFilter(p)

        case "mixr":
            _ = try c.u16()
            var p = ChannelMixer()
            p.monochrome = try c.u16() != 0
            if ink {
                p.inks = try (0..<4).map { _ in try (0..<5).map { _ in Double(try c.i16()) } }
                return .channelMixer(p)
            }
            func row() throws -> [Double] {
                let r = Double(try c.i16()), g = Double(try c.i16()), b = Double(try c.i16())
                _ = try c.i16()
                return [r, g, b, Double(try c.i16())]
            }
            p.red = try row()
            if !p.monochrome || c.remaining >= 20 {
                if let g = try? row() { p.green = g }
                if let b = try? row() { p.blue = b }
            }
            return .channelMixer(p)

        case "selc":
            _ = try c.u16()
            var p = SelectiveColor()
            p.absolute = try c.u16() == 1
            try c.skip(8)
            for i in 0..<9 { p.cmyk[i] = [Double(try c.i16()), Double(try c.i16()), Double(try c.i16()), Double(try c.i16())] }
            return .selectiveColor(p)

        case "nvrt":
            return .invert
        case "post":
            return .posterize(levels: Double(try c.u16()))
        case "thrs":
            return .threshold(level: Double(try c.u16()))

        case "grdm":
            guard try c.u16() == 1 else { return nil }
            var p = GradientMap()
            p.reverse = try c.u8() != 0
            _ = try c.u8()
            _ = try c.unicode()
            let n = Int(try c.u16())
            var stops: [GradientStop] = []
            for _ in 0..<n {
                let loc = Double(try c.u32()) / 4096
                _ = try c.u32()
                let space = try c.u16()
                let v = [Double(try c.u16()), Double(try c.u16()), Double(try c.u16()), Double(try c.u16())].map { $0 / 65535 }
                try c.skip(2)
                let rgb = color(space: space, v) ?? (space == 8 ? RGB(1 - v[0], 1 - v[0], 1 - v[0]) : RGB(v[0], v[1], v[2]))
                stops.append(GradientStop(min(max(loc, 0), 1), rgb))
            }
            if stops.count >= 2 { p.stops = stops }
            return .gradientMap(p)

        default:
            return nil
        }
    }

    /// CIE L*a*b* (D50, Photoshop's) as sRGB 0…1, clamped.
    static func labToRGB(_ L: Double, _ a: Double, _ b: Double) -> RGB {
        let fy = (L + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func f(_ t: Double) -> Double { t > 6.0 / 29 ? t * t * t : 3 * (6.0 / 29) * (6.0 / 29) * (t - 4.0 / 29) }
        // D50 white, then Bradford-adapted XYZ (D50) → linear sRGB
        let X = 0.9642 * f(fx), Y = f(fy), Z = 0.8249 * f(fz)
        let r = 3.1339 * X - 1.6169 * Y - 0.4906 * Z
        let g = -0.9788 * X + 1.9161 * Y + 0.0335 * Z
        let bl = 0.0719 * X - 0.2290 * Y + 1.4052 * Z
        func enc(_ v: Double) -> Double {
            let c = min(max(v, 0), 1)
            return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        return RGB(enc(r), enc(g), enc(bl))
    }
}
