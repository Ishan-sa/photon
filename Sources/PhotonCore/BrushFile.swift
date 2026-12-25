import CoreGraphics
import Foundation

// Photoshop's .abr brushes. Versions 1 and 2 are a list of round ("computed") and sampled brushes;
// 6 and later are blocks: 'samp' the sampled tips, 'patt' the textures, 'desc' a descriptor with
// every brush's name and settings, 'phry' the groups. Adobe never described the later ones: this
// follows what other programs that read them have written down about them.

public enum BrushFile {
    public enum Problem: LocalizedError, Equatable {
        case notBrushes(String), version(String, Int), damaged(String), empty(String), nothingToWrite
        public var errorDescription: String? {
            switch self {
            case .notBrushes(let n): "“\(n)” isn't a brush file."
            case .version(let n, let v): "“\(n)” is a version \(v) brush file, which Photon can't read (it reads 1, 2, 6, 7, 9 and 10)."
            case .damaged(let n): "“\(n)” is damaged: none of its brushes could be read."
            case .empty(let n): "“\(n)” has no brushes in it."
            case .nothingToWrite: "There are no brushes to export."
            }
        }
    }

    /// A texture that came with the brushes.
    public struct FilePattern: @unchecked Sendable { public var id: String; public var name: String; public var image: CGImage }

    public struct Contents: Sendable {
        public var version = 0
        /// Groups as the file has them; brushes in none are loose.
        public var sheet = BrushSheet()
        public var patterns: [FilePattern] = []
        /// The pictures of its sampled tips, by id.
        var tips: [String: BrushTipImage] = [:]
        /// How many brushes couldn't be read.
        public var skipped = 0
        /// What came in differently: bristle and erodible tips are round here…
        public var notes: [String] = []
        /// "3 brushes couldn't be read. …", or nil when all is well.
        public var summary: String? {
            var n = notes
            if skipped > 0 { n.insert(skipped == 1 ? "1 brush couldn't be read." : "\(skipped) brushes couldn't be read.", at: 0) }
            return n.isEmpty ? nil : n.joined(separator: " ")
        }
    }

    public static func read(_ url: URL) throws -> Contents { try read(try Data(contentsOf: url, options: .mappedIfSafe), name: url.lastPathComponent) }

    public static func read(_ data: Data, name: String = "The file") throws -> Contents {
        var c = PSDCursor(data)
        guard let v = try? c.u16(), let n = try? c.u16() else { throw Problem.notBrushes(name) }
        var out = Contents()
        out.version = Int(v)
        switch v {
        case 1, 2: legacy(&c, version: Int(v), count: Int(n), into: &out)
        case 6, 7, 8, 9, 10:
            guard n == 1 || n == 2 else { throw Problem.notBrushes(name) }
            guard data.count >= 16, data.subdata(in: data.startIndex + 4..<data.startIndex + 8) == Data("8BIM".utf8) else { throw Problem.notBrushes(name) }
            blocks(&c, minor: Int(n), into: &out)
        case 3, 4, 5, 11...20: throw Problem.version(name, Int(v))
        default: throw Problem.notBrushes(name)
        }
        guard !out.sheet.all.isEmpty else { throw out.skipped > 0 || v < 6 && n > 0 ? Problem.damaged(name) : Problem.empty(name) }
        return out
    }

    // MARK: Versions 1 and 2

    private static func legacy(_ c: inout PSDCursor, version: Int, count: Int, into out: inout Contents) {
        for i in 0..<count {
            guard let type = try? c.u16(), let size = try? Int(c.u32()), size <= c.remaining else { out.skipped += count - i; return }
            let end = c.pos + size
            defer { c.pos = end }
            var b = PSDCursor(c.data, from: c.offset, to: c.offset + size)
            do {
                try b.skip(4)
                let spacing = Double(try b.u16()) / 100
                if type == 1 {
                    let d = Double(try b.u16()), round = Double(try b.u16()), angle = Double(try b.i16()), hard = Double(try b.u16())
                    let tip = BrushTip(diameter: min(max(d, 1), 5000), hardness: min(hard / 100, 1), spacing: spacing > 0 ? min(max(spacing, 0.01), 10) : nil,
                                       angle: min(max(angle, -180), 180), roundness: min(max(round / 100, 0.01), 1))
                    out.sheet.loose.append(BrushPreset("\(hard >= 100 ? "Hard" : "Soft") Round \(Int(d))", BrushSettings(tip: tip)))
                } else if type == 2 {
                    let name = version == 2 ? try b.unicode() : ""
                    try b.skip(1 + 8)
                    let t = try sample(&b)
                    BrushTips.add(t)
                    out.tips[t.id] = t
                    let tip = BrushTip(diameter: Double(max(t.width, t.height)), spacing: spacing > 0 ? min(max(spacing, 0.01), 10) : nil, sample: t.id)
                    out.sheet.loose.append(BrushPreset(name.isEmpty ? "Sampled Brush \(i + 1)" : name, BrushSettings(tip: tip)))
                } else { out.skipped += 1 }
            } catch { out.skipped += 1 }
        }
    }

    /// Bounds, depth, compression and pixels, as every version has them.
    private static func sample(_ c: inout PSDCursor) throws -> BrushTipImage {
        let top = try c.i32(), left = try c.i32(), bottom = try c.i32(), right = try c.i32()
        let depth = Int(try c.u16()), how = try c.u8()
        let (w, wo) = right.subtractingReportingOverflow(left), (h, ho) = bottom.subtractingReportingOverflow(top)
        guard !wo, !ho, w > 0, h > 0, w <= BrushTipImage.maxSide * 2, h <= BrushTipImage.maxSide * 2, depth == 8 || depth == 16, how <= 1 else { throw PSDError.truncated }
        let row = w * depth / 8
        var bytes: Data
        if how == 0 {
            bytes = try c.bytes(row * h)
        } else {
            let lengths = try (0..<h).map { _ in Int(try c.u16()) }
            guard lengths.reduce(0, +) <= c.remaining else { throw PSDError.truncated }
            bytes = Data(capacity: row * h)
            for n in lengths { bytes.append(contentsOf: PackBits.decode(try c.bytes(n), count: row)) }
        }
        let px: [UInt16] = bytes.withUnsafeBytes { p in
            guard depth == 16 else { return p.map { UInt16($0) * 257 } }
            var v = (0..<(w * h)).map { UInt16(p[2 * $0]) << 8 | UInt16(p[2 * $0 + 1]) }
            // Photoshop's 16 bits go to 32768; some writers use all of them
            if !v.contains(where: { $0 > 32768 }) { v = v.map { UInt16(min((UInt32($0) * 65535 + 16384) / 32768, 65535)) } }
            return v
        }
        guard let t = BrushTipImage(width: w, height: h, pixels: px, deep: depth == 16) else { throw PSDError.truncated }
        return t
    }

    // MARK: Versions 6 and later

    private static func blocks(_ c: inout PSDCursor, minor: Int, into out: inout Contents) {
        var tips: [String: BrushTipImage] = [:], order: [String] = [], brushes: PSDDescriptor?, tree: PSDDescriptor?, bad = 0
        while c.remaining >= 12 {
            guard let sig = try? c.key(), sig == "8BIM", let key = try? c.key(), let said = try? Int(c.u32()) else { bad += 1; break }
            let size = min(said, c.remaining), from = c.offset
            switch key {
            case "samp":
                var s = PSDCursor(c.data, from: from, to: from + size)
                while s.remaining > 4 {
                    guard let n = try? Int(s.u32()), n > 0 else { break }
                    let end = min(s.pos + (n + 3) & ~3, s.end)
                    if let (id, t) = try? { () throws -> (String, BrushTipImage) in
                        let id = try s.pascal(pad: 1)
                        try s.skip(minor == 1 ? 10 : 264)
                        return (id, try sample(&s))
                    }() { tips[id] = t; order.append(id) } else { bad += 1 }
                    s.pos = end
                }
            case "patt":
                out.patterns += PSDEffects.readPatterns([PSDFile.Block(key: "Patt", data: c.data.subdata(in: c.pos..<(c.pos + size)))])
                    .map { FilePattern(id: safe($0.id), name: $0.name, image: $0.image) }
            case "desc": brushes = try? PSDDescriptor.read(block: c.data.subdata(in: c.pos..<(c.pos + size)))
            case "phry": tree = try? PSDDescriptor.read(block: c.data.subdata(in: c.pos..<(c.pos + size)))
            default: break
            }
            c.pos += size
            try? c.skip(min((4 - size % 4) % 4, c.remaining))
        }
        for t in tips.values { BrushTips.add(t); out.tips[t.id] = t }
        var r = Reader(tips: tips, patterns: out.patterns)
        var list: [BrushPreset?] = []
        if case .list(let l)? = brushes?["Brsh"] {
            list = l.map { if case .object(let o) = $0 { return r.preset(o) } else { return nil } }
        }
        if list.isEmpty {
            // no descriptor (or a damaged one): the tips themselves
            for (i, id) in order.enumerated() where tips[id] != nil {
                let t = tips[id]!
                list.append(BrushPreset("Sampled Brush \(i + 1)", BrushSettings(tip: BrushTip(diameter: Double(max(t.width, t.height)), sample: t.id))))
            }
            if brushes == nil, !list.isEmpty { out.notes.append("The brushes' names and settings couldn't be read.") }
        }
        // a sampled brush whose tip was the damaged part is counted once
        out.skipped = max(list.filter { $0 == nil }.count, list.isEmpty ? bad : 0)
        out.notes += r.notes
        out.sheet = grouped(list, tree)
    }

    private static func grouped(_ list: [BrushPreset?], _ tree: PSDDescriptor?) -> BrushSheet {
        guard case .list(let l)? = tree?["hierarchy"] else { return BrushSheet(loose: list.compactMap { $0 }) }
        var s = BrushSheet(), open: [String] = [], at: [Int] = [], i = 0
        for case .object(let o) in l {
            switch o.classID {
            case "Grup":
                open.append(text(o["Nm  "]) ?? "Group")
                at.append(s.groups.count)
                // groups in groups lie side by side here, named with the ones they were in
                s.groups.append(BrushGroup(open.joined(separator: " / ")))
            case "groupEnd": if !open.isEmpty { open.removeLast(); at.removeLast() }
            default:
                if i < list.count, let p = list[i] { if let g = at.last { s.groups[g].brushes.append(p) } else { s.loose.append(p) } }
                i += 1
            }
        }
        s.loose += list.dropFirst(i).compactMap { $0 }
        s.groups.removeAll { $0.brushes.isEmpty }
        return s
    }

    static func text(_ v: PSDValue?) -> String? { if case .text(let t)? = v { return t }; return nil }

    /// A pattern's id is a file's name in the library.
    static func safe(_ id: String) -> String {
        let ok = String(id.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)) }.prefix(80))
        return ok.isEmpty ? UUID().uuidString : ok
    }

    /// `BrushControl` in the order the files number them.
    static let controls: [BrushControl] = [.off, .fade, .penPressure, .penTilt, .stylusWheel, .initialDirection, .direction, .initialRotation, .rotation]
    static let mixes: [(BrushMix, String)] = [(.multiply, "Mltp"), (.subtract, "blendSubtraction"), (.darken, "Drkn"), (.overlay, "Ovrl"), (.colorDodge, "CDdg"), (.colorBurn, "CBrn"),
                                              (.linearBurn, "linearBurn"), (.hardMix, "hardMix"), (.linearHeight, "linearHeight"), (.height, "Hght")]

    private struct Reader {
        let tips: [String: BrushTipImage], patterns: [FilePattern]
        var notes: [String] = []

        mutating func note(_ s: String) { if !notes.contains(s) { notes.append(s) } }
        func pct(_ o: PSDDescriptor, _ k: String, _ or: Double = 0, _ range: ClosedRange<Double> = 0...1) -> Double {
            min(max((o.number(k) ?? or * 100) / 100, range.lowerBound), range.upperBound)
        }

        func dynamic(_ o: PSDDescriptor?, most: Double = 1, minimum: Double? = nil) -> BrushDynamic {
            guard let o else { return BrushDynamic(minimum: minimum ?? 0) }
            let c = Int(o.number("bVTy") ?? 0)
            return BrushDynamic(jitter: pct(o, "jitter", 0, 0...most), control: c >= 0 && c < controls.count ? controls[c] : .off,
                                fade: min(max(Int(o.number("fStp") ?? 25), 1), 9999), minimum: minimum ?? pct(o, "Mnm "))
        }

        /// nil: its picture is missing.
        mutating func tip(_ o: PSDDescriptor) -> BrushTip? {
            var t = BrushTip(diameter: min(max(o.number("Dmtr") ?? 30, 1), 5000), hardness: pct(o, "Hrdn", 1), spacing: nil,
                             angle: min(max(o.number("Angl") ?? 0, -360), 360), roundness: pct(o, "Rndn", 1, 0.01...1))
            if o.bool("Intr") != false { t.spacing = pct(o, "Spcn", 0.25, 0.01...10) }
            t.flipX = o.bool("flipX") ?? false; t.flipY = o.bool("flipY") ?? false
            switch o.classID {
            case "sampledBrush":
                guard let id = text(o["sampledData"]), let s = tips[id] else { return nil }
                t.sample = s.id
            case "computedBrush": break
            case "dBrush": note("Bristle tips came in as round ones.")
            case "dTips": note("Erodible and airbrush tips came in as round ones.")
            default: break
            }
            return t
        }

        mutating func preset(_ o: PSDDescriptor) -> BrushPreset? {
            guard let b = o.object("Brsh"), let t = tip(b) else { return nil }
            var s = BrushSettings(tip: t)
            if o.bool("useTipDynamics") == true {
                var d = ShapeDynamics()
                d.size = dynamic(o.object("szVr"), minimum: pct(o, "minimumDiameter"))
                d.tiltScale = pct(o, "tiltScale", 1, 1...2)
                d.angle = dynamic(o.object("angleDynamics"))
                d.roundness = dynamic(o.object("roundnessDynamics"), minimum: pct(o, "minimumRoundness", 0.25))
                d.flipXJitter = o.bool("flipX") ?? false; d.flipYJitter = o.bool("flipY") ?? false
                d.projection = o.bool("brushProjection") ?? false
                s.shape = d
            }
            if o.bool("useScatter") == true {
                var d = BrushScatter()
                d.scatter = dynamic(o.object("scatterDynamics"), most: 10)
                d.bothAxes = o.bool("bothAxes") ?? false
                d.count = min(max(Int(o.number("Cnt ") ?? 1), 1), 16)
                d.countJitter = dynamic(o.object("countDynamics"))
                s.scatter = d
            }
            if o.bool("useTexture") == true, let p = o.object("Txtr") {
                let id = text(p["Idnt"]) ?? "", name = text(p["Nm  "]) ?? "Pattern"
                let builtIn = BuiltInPattern.allCases.first { "photon-builtin-" + $0.rawValue == id }
                if builtIn != nil || patterns.contains(where: { $0.id == safe(id) }) || PatternLibrary.shared.url(for: safe(id)) != nil {
                    var d = BrushTexture(builtIn.map { PatternFill($0) } ?? PatternFill(patternID: safe(id), name: name))
                    d.pattern.scale = min(max(o.number("textureScale") ?? 100, 1), 1000)
                    d.invert = o.bool("InvT") ?? false
                    d.brightness = min(max(o.number("textureBrightness") ?? 0, -150), 150)
                    d.contrast = min(max(o.number("textureContrast") ?? 0, -50), 100)
                    d.eachTip = o.bool("TxtC") ?? false
                    d.mode = mix(o["textureBlendMode"]) ?? .multiply
                    d.depth = pct(o, "textureDepth", 1)
                    d.depthJitter = dynamic(o.object("textureDepthDynamics"), minimum: pct(o, "minimumDepth"))
                    s.texture = d
                } else { note("The texture “\(name)” isn't in the file, so its brush came in without it.") }
            }
            if let d = o.object("dualBrush"), d.bool("useDualBrush") == true {
                if let q = d.object("Brsh"), var t = tip(q) {
                    if d.number("Spcn") != nil { t.spacing = pct(d, "Spcn", 0.25, 0.01...10) }
                    var x = DualBrush(t)
                    x.mode = mix(d["BlnM"]) ?? .multiply
                    x.flip = d.bool("Flip") ?? false
                    if d.bool("useScatter") == true {
                        x.scatter = dynamic(d.object("scatterDynamics"), most: 10).jitter
                        x.bothAxes = d.bool("bothAxes") ?? false
                        x.count = min(max(Int(d.number("Cnt ") ?? 1), 1), 16)
                    }
                    s.dual = x
                } else { note("A dual brush's second tip couldn't be read.") }
            }
            if o.bool("useColorDynamics") == true {
                var d = ColorDynamics()
                d.foregroundBackground = dynamic(o.object("clVr"))
                d.hue = pct(o, "H   "); d.saturation = pct(o, "Strt"); d.brightness = pct(o, "Brgh"); d.purity = pct(o, "purity", 0, -1...1)
                d.perTip = o.bool("colorDynamicsPerTip") ?? true
                s.color = d
            }
            if o.bool("usePaintDynamics") == true {
                var d = BrushTransfer()
                d.opacity = dynamic(o.object("opVr")); d.flow = dynamic(o.object("prVr")); d.wetness = dynamic(o.object("wtVr")); d.mix = dynamic(o.object("mxVr"))
                s.transfer = d
            }
            if o.bool("useBrushPose") == true {
                var d = BrushPose()
                d.tiltX = min(max((o.number("brushPoseTiltX") ?? 0) / 100, -1), 1); d.tiltY = min(max((o.number("brushPoseTiltY") ?? 0) / 100, -1), 1)
                d.rotation = min(max(o.number("brushPoseAngle") ?? 0, -360), 360); d.pressure = pct(o, "brushPosePressure", 1)
                d.overrideTiltX = o.bool("overridePoseTiltX") ?? false; d.overrideTiltY = o.bool("overridePoseTiltY") ?? false
                d.overrideRotation = o.bool("overridePoseAngle") ?? false; d.overridePressure = o.bool("overridePosePressure") ?? false
                s.pose = d
            }
            s.noise = o.bool("Nose") ?? false; s.wetEdges = o.bool("Wtdg") ?? false; s.buildUp = o.bool("Rpt ") ?? false
            s.protectTexture = o.bool("protectTexture") ?? false
            var p = BrushPreset(text(o["Nm  "]).flatMap { $0.isEmpty ? nil : $0 } ?? "Brush", s)
            p.keepsSize = o.bool("useBrushSize") ?? true
            if let q = o.object("toolOptions") {
                func share(_ k: String) -> Double? { q.number(k).map { min(max($0 / 100, 0.01), 1) } }
                p.tool = BrushToolOptions(opacity: share("Opct"), flow: share("flow"), mode: q["Md  "].map { PSDEffects.blend($0).0 })
                s.smoothing = q.bool("smoothing") ?? s.smoothing; p.brush.smoothing = s.smoothing
                if p.tool == BrushToolOptions() { p.tool = nil }
            }
            return p
        }

        func mix(_ v: PSDValue?) -> BrushMix? {
            guard case .enumerated(_, let e)? = v else { return nil }
            return mixes.first { $0.1.caseInsensitiveCompare(e) == .orderedSame }?.0 ?? (e == "Sbtr" ? .subtract : e == "linearDodge" || e == "Nrml" ? .multiply : nil)
        }
    }

    // MARK: Writing

    /// The brushes as a version 10 file, the one Photoshop CC writes, groups and all.
    public static func data(_ sheet: BrushSheet, assets: URL? = nil) throws -> Data {
        guard !sheet.all.isEmpty else { throw Problem.nothingToWrite }
        var b = PSDBytes()
        b.u16(10); b.u16(2)
        func block(_ key: String, _ d: Data) {
            b.key("8BIM"); b.key(key); b.u32(UInt32(d.count)); b.bytes(d); b.zeros((4 - d.count % 4) % 4)
        }
        // each picture once, under an id like Photoshop's
        var ids: [String: String] = [:], samples = PSDBytes()
        for id in sheet.all.flatMap(\.brush.samples) where ids[id] == nil {
            guard let t = BrushTips.image(id) else { continue }
            let key = "$" + uuid(id)
            ids[id] = key
            let one = sample(t, key: key)
            samples.u32(UInt32(one.count)); samples.bytes(one); samples.zeros((4 - one.count % 4) % 4)
        }
        block("samp", samples.data)
        var textures: [PatternFill] = []
        for t in sheet.all.compactMap(\.brush.texture?.pattern) where !textures.contains(where: { $0.patternID == t.patternID }) { textures.append(t) }
        block("patt", PSDEffects.pattBlock(textures, assets: assets)?.data ?? Data())
        block("desc", PSDDescriptor("null", [("Brsh", .list(sheet.all.map { .object(preset($0, ids)) }))]).blockData)
        var tree: [PSDValue] = []
        let one = PSDValue.object(PSDDescriptor("preset"))
        for g in sheet.groups {
            tree.append(.object(PSDDescriptor("Grup", [("Nm  ", .text(g.name)), ("zuid", .text(g.id.uuidString.lowercased()))])))
            tree += g.brushes.map { _ in one }
            tree.append(.object(PSDDescriptor("groupEnd")))
        }
        tree += sheet.loose.map { _ in one }
        block("phry", PSDDescriptor("null", [("hierarchy", .list(tree))]).blockData)
        return b.data
    }

    public static func write(_ sheet: BrushSheet, to url: URL) throws {
        let d = try data(sheet)
        try SafeFiles.replacing(url) { try d.write(to: $0) }
    }

    /// The tip's name made into the uuid Photoshop has there; the same tip always gets the same one.
    private static func uuid(_ id: String) -> String {
        var h = Array(id.dropFirst(4).prefix(24)).map(String.init) + Array(repeating: "0", count: 32)
        h = Array(h.prefix(32))
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { h[$0].joined() }.joined(separator: "-")
    }

    /// A tip as minor version 2 keeps them: its id, then a list of 58 channels of which only the user mask is there.
    static func sample(_ t: BrushTipImage, key: String) -> Data {
        var px = PSDBytes()
        func rect(_ b: inout PSDBytes) { b.u32(0); b.u32(0); b.u32(UInt32(t.height)); b.u32(UInt32(t.width)) }
        rect(&px); px.u16(t.deep ? 16 : 8); px.u8(1)
        let bytes = t.width * (t.deep ? 2 : 1)
        let rows = (0..<t.height).map { y -> [UInt8] in
            var r = [UInt8](repeating: 0, count: bytes)
            for x in 0..<t.width {
                let v = t.pixels[y * t.width + x]
                if t.deep { let q = UInt16((UInt32(v) * 32768 + 32767) / 65535); r[2 * x] = UInt8(q >> 8); r[2 * x + 1] = UInt8(q & 255) } else { r[x] = UInt8(v >> 8) }
            }
            return PackBits.encode(r)
        }
        for r in rows { px.u16(UInt16(r.count)) }
        for r in rows { px.bytes(r) }

        var b = PSDBytes()
        b.u8(UInt8(key.utf8.count)); b.bytes(Array(key.utf8))
        b.u32(3)
        b.u32(UInt32(16 + 4 + 56 * 4 + 12 + px.data.count + 4))
        rect(&b)
        b.u32(56)
        b.zeros(56 * 4)
        b.u32(1); b.u32(UInt32(4 + px.data.count)); b.u32(t.deep ? 16 : 8)
        b.bytes(px.data)
        b.u32(0)                      // no sheet mask
        return b.data
    }

    private static func pct(_ v: Double) -> PSDValue { .unitFloat(unit: "#Prc", value: v * 100) }

    private static func dynamic(_ d: BrushDynamic) -> PSDValue {
        .object(PSDDescriptor("brVr", [("bVTy", .long(controls.firstIndex(of: d.control) ?? 0)), ("fStp", .long(d.fade)), ("jitter", pct(d.jitter)), ("Mnm ", pct(d.minimum))]))
    }

    private static func tip(_ t: BrushTip, _ ids: [String: String], name: String) -> PSDValue {
        var i: [(String, PSDValue)] = [("Dmtr", .unitFloat(unit: "#Pxl", value: t.diameter))]
        let sampled = t.sample.flatMap { ids[$0] }
        if sampled == nil { i.append(("Hrdn", pct(t.hardness))) }
        i += [("Angl", .unitFloat(unit: "#Ang", value: t.angle)), ("Rndn", pct(t.roundness))]
        if sampled != nil { i.append(("Nm  ", .text(name))) }
        i += [("Spcn", pct(t.spacing ?? 0.25)), ("Intr", .bool(t.spacing != nil)), ("flipX", .bool(t.flipX)), ("flipY", .bool(t.flipY))]
        if let sampled { i.append(("sampledData", .text(sampled))) }
        return .object(PSDDescriptor(sampled == nil ? "computedBrush" : "sampledBrush", i))
    }

    private static func blend(_ m: BrushMix) -> PSDValue { .enumerated(type: "BlnM", value: mixes.first { $0.0 == m }!.1) }

    private static func preset(_ p: BrushPreset, _ ids: [String: String]) -> PSDDescriptor {
        let s = p.brush, off = BrushDynamic()
        var i: [(String, PSDValue)] = [("Nm  ", .text(p.name)), ("Brsh", tip(s.tip, ids, name: p.name))]
        i.append(("useTipDynamics", .bool(s.shape != nil)))
        let sh = s.shape ?? ShapeDynamics()
        i += [("flipX", .bool(sh.flipXJitter)), ("flipY", .bool(sh.flipYJitter)), ("brushProjection", .bool(sh.projection)),
              ("minimumDiameter", pct(sh.size.minimum)), ("minimumRoundness", pct(sh.roundness.minimum)), ("tiltScale", pct(sh.tiltScale)),
              ("szVr", dynamic(sh.size)), ("angleDynamics", dynamic(sh.angle)), ("roundnessDynamics", dynamic(sh.roundness))]
        i.append(("useScatter", .bool(s.scatter != nil)))
        let sc = s.scatter ?? BrushScatter()
        i += [("Spcn", pct(s.tip.spacing ?? 0.25)), ("Cnt ", .long(sc.count)), ("bothAxes", .bool(sc.bothAxes)), ("countDynamics", dynamic(sc.countJitter)), ("scatterDynamics", dynamic(sc.scatter))]
        if let d = s.dual {
            var second = BrushScatter(d.scatter); second.scatter.jitter = d.scatter
            i.append(("dualBrush", .object(PSDDescriptor("dualBrush", [
                ("useDualBrush", .bool(true)), ("Flip", .bool(d.flip)), ("Brsh", tip(d.tip, ids, name: p.name)), ("BlnM", blend(d.mode)),
                ("useScatter", .bool(d.scatter > 0 || d.count > 1)), ("Spcn", pct(d.tip.spacing ?? 0.25)), ("Cnt ", .long(d.count)), ("bothAxes", .bool(d.bothAxes)),
                ("countDynamics", dynamic(off)), ("scatterDynamics", dynamic(second.scatter)),
            ]))))
        } else { i.append(("dualBrush", .object(PSDDescriptor("dualBrush", [("useDualBrush", .bool(false))])))) }
        i.append(("brushGroup", .object(PSDDescriptor("brushGroup", [("useBrushGroup", .bool(false))]))))
        i.append(("useTexture", .bool(s.texture != nil)))
        if let t = s.texture {
            i += [("TxtC", .bool(t.eachTip)), ("interpretation", .bool(true)), ("textureBlendMode", blend(t.mode)), ("textureDepth", pct(t.depth)),
                  ("minimumDepth", pct(t.depthJitter.minimum)), ("textureDepthDynamics", dynamic(t.depthJitter)), ("Txtr", PSDEffects.pattern(t.pattern)),
                  ("textureScale", .unitFloat(unit: "#Prc", value: t.pattern.scale)), ("InvT", .bool(t.invert)), ("protectTexture", .bool(s.protectTexture)),
                  ("textureBrightness", .long(Int(t.brightness))), ("textureContrast", .long(Int(t.contrast)))]
        }
        i.append(("usePaintDynamics", .bool(s.transfer != nil)))
        let tr = s.transfer ?? BrushTransfer()
        i += [("prVr", dynamic(tr.flow)), ("opVr", dynamic(tr.opacity)), ("wtVr", dynamic(tr.wetness)), ("mxVr", dynamic(tr.mix))]
        i.append(("useColorDynamics", .bool(s.color != nil)))
        if let c = s.color {
            i += [("clVr", dynamic(c.foregroundBackground)), ("H   ", pct(c.hue)), ("Strt", pct(c.saturation)), ("Brgh", pct(c.brightness)), ("purity", pct(c.purity)),
                  ("colorDynamicsPerTip", .bool(c.perTip))]
        }
        i += [("Wtdg", .bool(s.wetEdges)), ("Nose", .bool(s.noise)), ("Rpt ", .bool(s.buildUp)), ("useBrushSize", .bool(p.keepsSize)), ("useBrushPose", .bool(s.pose != nil))]
        if let q = s.pose {
            i += [("overridePoseAngle", .bool(q.overrideRotation)), ("overridePoseTiltX", .bool(q.overrideTiltX)), ("overridePoseTiltY", .bool(q.overrideTiltY)),
                  ("overridePosePressure", .bool(q.overridePressure)), ("brushPosePressure", pct(q.pressure)), ("brushPoseTiltX", .long(Int((q.tiltX * 100).rounded()))),
                  ("brushPoseTiltY", .long(Int((q.tiltY * 100).rounded()))), ("brushPoseAngle", .long(Int(q.rotation.rounded())))]
        }
        if p.tool != nil || !s.smoothing {
            var o: [(String, PSDValue)] = [("brushPreset", .bool(true))]
            if let v = p.tool?.flow { o.append(("flow", .long(Int((v * 100).rounded())))) }
            if let v = p.tool?.opacity { o.append(("Opct", .long(Int((v * 100).rounded())))) }
            if let m = p.tool?.mode { o.append(("Md  ", PSDEffects.blend(m))) }
            o.append(("smoothing", .bool(s.smoothing)))
            i.append(("toolOptions", .object(PSDDescriptor("PbTl", o))))
        }
        return PSDDescriptor("brushPreset", i)
    }
}
