import Foundation
import PhotonCore

/// The settings tree agents edit, including the parts the sidecar leaves out while they're at
/// their defaults (white balance, profile, treatment), and the checks for the newer Develop
/// sections: Tone Curve, Point Color, Color Grading, Calibration and the top of Basic.
extension Operations {
    /// Every settable key with its default: EditSettings as encoded, plus the Basic panel parts
    /// `LightParams` only writes when they're in use.
    static func schema() throws -> JSON {
        try JSON(encoding: EditSettings()).merging([
            "light": [
                "whiteBalance": ["kelvin": nil, "tint": nil, "mode": nil],
                "profile": try JSON(encoding: ProfileSetting()),
                "treatment": try JSON(encoding: Treatment()),
            ],
            // and the sections a sidecar only has once they're used
            "lensBlur": try JSON(encoding: LensBlurParams()).merging(["range": nil]),
            "hdr": try JSON(encoding: HDRParams()),
        ])
    }

    /// A settings tree with every key present, so dotted paths and patches can reach any of them.
    static func filled(_ tree: JSON) throws -> JSON { try schema().merging(tree) }

    /// Leading path words that stand for a section.
    static let prefixAliases = ["curve": "toneCurve", "grading": "colorGrading", "wb": "light.whiteBalance", "mix": "light.treatment.mix", "blur": "lensBlur", "sdr": "hdr.sdr"]

    static let toneCurveChannels = ["rgb", "red", "green", "blue"]
    static let gradeWheels = ["shadows", "midtones", "highlights", "global"]

    /// `curve` arguments: "rgb=0,0;64,50;192,210;255,255" strings, or {"rgb": [[0,0],[64,50],…]}.
    static func curves(_ a: Arguments) throws -> [(String, JSON)] {
        guard let v = a.raw["curve"], !v.isNull else { return [] }
        func points(_ channel: String, _ pts: [[Double]]) throws -> (String, JSON) {
            guard toneCurveChannels.contains(channel) else {
                throw AgentError.badArgument("No tone curve “\(channel)”: use \(toneCurveChannels.joined(separator: ", ")).")
            }
            guard pts.count >= 2 else { throw AgentError.badArgument("The \(channel) curve needs at least 2 points.") }
            let sorted = pts.sorted { $0[0] < $1[0] }
            return (channel, .array(sorted.map { ["x": .number($0[0]), "y": .number($0[1])] }))
        }
        if let o = v.object {
            return try o.sorted { $0.key < $1.key }.map { ch, pts in
                guard let list = pts.array else { throw AgentError.badArgument("Curve “\(ch)” is a list of [x, y] points.") }
                return try points(ch, try list.map { p in
                    let n = try a.numbers(p, "curve")
                    guard n.count == 2 else { throw AgentError.badArgument("A curve point is [x, y].") }
                    return n
                })
            }
        }
        return try a.strings("curve").map { s in
            guard let eq = s.firstIndex(of: "=") else { throw AgentError.badArgument("“\(s)”: write channel=x,y;x,y…") }
            let pts = try s[s.index(after: eq)...].split(separator: ";").map { p -> [Double] in
                let n = p.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == 2 else { throw AgentError.badArgument("“\(p)”: a curve point is x,y.") }
                return n
            }
            return try points(String(s[..<eq]).trimmingCharacters(in: .whitespaces), pts)
        }
    }

    /// Checks for the newer sections, on the tree before it's decoded (the decoders clamp or
    /// fall back quietly).
    static func checkDevelopRanges(_ tree: JSON) throws {
        func num(_ v: JSON?, _ name: String, _ r: ClosedRange<Double>) throws {
            guard let v, !v.isNull else { return }
            guard let n = v.number else { throw AgentError.badArgument("\(name) must be a number.") }
            try checkRange(name, n, r)
        }
        // Tone Curve
        let tc = tree["toneCurve"]
        for k in ["highlights", "lights", "darks", "shadows"] { try num(tc?[k], "toneCurve.\(k)", -100...100) }
        for k in ["shadowSplit", "midSplit", "highlightSplit"] { try num(tc?[k], "toneCurve.\(k)", 0...100) }
        if let s = tc?["shadowSplit"]?.number, let m = tc?["midSplit"]?.number, let h = tc?["highlightSplit"]?.number, !(s <= m && m <= h) {
            throw AgentError.badArgument("The tone curve splits must stay in order: shadowSplit ≤ midSplit ≤ highlightSplit (now \(s), \(m), \(h)).")
        }
        for ch in toneCurveChannels {
            guard let pts = tc?[ch], !pts.isNull else { continue }
            guard let list = pts.array, list.count >= 2 else { throw AgentError.badArgument("toneCurve.\(ch) needs at least 2 points {x, y}.") }
            var last = -1.0
            for (i, p) in list.enumerated() {
                guard let x = p["x"]?.number, let y = p["y"]?.number else { throw AgentError.badArgument("toneCurve.\(ch).\(i) is {x, y}.") }
                try checkRange("toneCurve.\(ch).\(i).x", x, 0...255); try checkRange("toneCurve.\(ch).\(i).y", y, 0...255)
                guard x > last else { throw AgentError.badArgument("toneCurve.\(ch): points must have different x values, left to right.") }
                last = x
            }
        }
        // Point Color
        if let sw = tree["pointColor"]?["swatches"], !sw.isNull {
            guard let list = sw.array else { throw AgentError.badArgument("pointColor.swatches is a list.") }
            guard list.count <= PointColorParams.maxSwatches else {
                throw AgentError.badArgument("Point Color holds at most \(PointColorParams.maxSwatches) swatches.")
            }
            for (i, s) in list.enumerated() {
                let n = "pointColor.swatches.\(i)"
                guard let c = s["color"], let r = c["r"]?.number, let g = c["g"]?.number, let b = c["b"]?.number else {
                    throw AgentError.badArgument("\(n).color is {r, g, b}, each 0–1.")
                }
                for (k, v) in [("r", r), ("g", g), ("b", b)] { try checkRange("\(n).color.\(k)", v, 0...1) }
                for k in ["hueShift", "saturationShift", "luminanceShift"] { try num(s[k], "\(n).\(k)", -100...100) }
                try num(s["range"], "\(n).range", 0...100)
            }
        }
        // Color Grading
        let cg = tree["colorGrading"]
        for w in gradeWheels {
            try num(cg?[w]?["hue"], "colorGrading.\(w).hue", 0...360)
            try num(cg?[w]?["saturation"], "colorGrading.\(w).saturation", 0...100)
            try num(cg?[w]?["luminance"], "colorGrading.\(w).luminance", -100...100)
        }
        try num(cg?["blending"], "colorGrading.blending", 0...100)
        try num(cg?["balance"], "colorGrading.balance", -100...100)
        // Calibration
        for (k, v) in tree["calibration"]?.object ?? [:] { try num(v, "calibration.\(k)", -100...100) }
        // Lens Blur, HDR
        let lb = tree["lensBlur"]
        for k in ["amount", "boost"] { try num(lb?[k], "lensBlur.\(k)", 0...100) }
        if let s = lb?["shape"], !s.isNull, s.string.flatMap(BokehShape.init(rawValue:)) == nil {
            throw AgentError.badArgument("lensBlur.shape is one of \(BokehShape.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        if let r = lb?["range"], !r.isNull {
            guard let n = r["near"]?.number, let f = r["far"]?.number, n <= f, (0...100).contains(n), (0...100).contains(f) else {
                throw AgentError.badArgument("lensBlur.range is {nearEdge, near, far, farEdge}: depths from 0 (near) to 100 (far), near ≤ far; or null for Subject Focus.")
            }
        }
        try num(tree["hdr"]?["limit"], "hdr.limit", 0...HDRParams.maxLimit)
        for (k, v) in tree["hdr"]?["sdr"]?.object ?? [:] { try num(v, "hdr.sdr.\(k)", -100...100) }
        // Basic: white balance, profile, treatment
        let wb = tree["light"]?["whiteBalance"]
        try num(wb?["kelvin"], "light.whiteBalance.kelvin", WhiteBalance.kelvinRange)
        try num(wb?["tint"], "light.whiteBalance.tint", WhiteBalance.tintRange)
        if let m = wb?["mode"], !m.isNull, m.string.flatMap(WhiteBalanceMode.init(rawValue:)) == nil {
            throw AgentError.badArgument("light.whiteBalance.mode is one of \(WhiteBalanceMode.allCases.map(\.rawValue).joined(separator: ", ")) (or null for as shot).")
        }
        if let p = tree["light"]?["profile"] {
            if let name = p["name"], !name.isNull, !Profiles.all.contains(where: { $0.id == name.string }) {
                throw AgentError.badArgument("Unknown profile \(name.serialized()). Use one of \(Profiles.all.map(\.id).joined(separator: ", ")).")
            }
            try num(p["amount"], "light.profile.amount", 0...200)
        }
        if let mix = tree["light"]?["treatment"]?["mix"], !mix.isNull {
            guard let a = mix.array, a.count == ColorBand.allCases.count else {
                throw AgentError.badArgument("light.treatment.mix is \(ColorBand.allCases.count) numbers, one per band (\(bandNames)).")
            }
            for (i, v) in a.enumerated() { try num(v, "light.treatment.mix.\(ColorBand(rawValue: i)!.label.lowercased())", -100...100) }
        }
    }

    /// Notes for settings that are saved but don't change this photo.
    static func warnings(_ e: EditSettings, isRAW: Bool) -> [String] {
        var w: [String] = []
        if !isRAW, e.light.whiteBalance.kelvin != nil || e.light.whiteBalance.tint != nil {
            w.append("Kelvin white balance only applies to RAW files; on this photo use temperature and tint (relative, ±100).")
        }
        if !isRAW, !e.lens.profile { w.append("The lens profile only applies to RAW files.") }
        return w
    }
}
