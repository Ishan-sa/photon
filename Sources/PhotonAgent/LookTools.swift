import CoreImage
import Foundation
import PhotonCore

/// Auto tone and the histogram, for agents.
extension Operations {
    // MARK: Auto tone

    static let toneKeys = ["exposure", "contrast", "highlights", "shadows", "whites", "blacks"]

    static func autoTone(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        var e = try ref.settings()
        e.light = AutoTone.estimate(src, e)
        try validate(e)
        try ref.save(e)
        let light = try JSON(encoding: e.light)
        return ToolOutput(result(ref, Dictionary(uniqueKeysWithValues: toneKeys.map { ($0, light[$0] ?? .null) })))
    }

    // MARK: Histogram

    /// Like the app's histogram: a linear working space at half float.
    nonisolated(unsafe) static let histogramContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
    ])

    /// A compact reading of a histogram: clipping, luminance percentiles and means in display
    /// values (0–255), and the luminance spread over 16 even buckets (percent of pixels each).
    static func histogramStats(_ h: Histogram) -> JSON {
        let width = 256.0 / Double(Histogram.bins)
        func centre(_ bin: Int) -> Double { (Double(bin) + 0.5) * width }
        func mean(_ c: [Float]) -> Double {
            let total = c.reduce(0, +)
            guard total > 0 else { return 0 }
            return (c.enumerated().reduce(0.0) { $0 + centre($1.offset) * Double($1.element) } / Double(total)).rounded()
        }
        let lum = h.luminance
        let total = Double(lum.reduce(0, +))
        var percentiles: [String: JSON] = [:]
        if total > 0 {
            for p in [1, 5, 25, 50, 75, 95, 99] {
                var acc = 0.0, bin = lum.count - 1
                for (i, c) in lum.enumerated() {
                    acc += Double(c)
                    if acc >= total * Double(p) / 100 { bin = i; break }
                }
                percentiles["p\(p)"] = .number(centre(bin).rounded())
            }
        }
        let per = max(1, lum.count / 16)
        let buckets: [JSON] = stride(from: 0, to: lum.count, by: per).map { i in
            let share = total > 0 ? Double(lum[i..<min(i + per, lum.count)].reduce(0, +)) / total * 100 : 0
            return .number((share * 10).rounded() / 10)
        }
        func pct(_ f: Float) -> JSON { .number((Double(f) * 10000).rounded() / 100) }
        return [
            "highlightClippingPercent": pct(h.highlightClipping),
            "shadowClippingPercent": pct(h.shadowClipping),
            "crushedShadowsPercent": pct(h.crushedShadows),
            "luminancePercentiles": .object(percentiles),
            "meanLuminance": .number(mean(lum)),
            "meanRGB": [.number(mean(h.red)), .number(mean(h.green)), .number(mean(h.blue))],
            "luminanceBuckets": .array(buckets),
        ]
    }

    static func histogram(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let name = try a.optString("view") ?? "edited"
        guard let view = View(rawValue: name), view != .guides else { throw AgentError.badArgument("“view” is edited or original.") }
        let img = try renderView(ref, view: view, longEdge: Int(Histogram.maxEdge)).image
        var o = histogramStats(Histogram.compute(img, context: histogramContext)).object ?? [:]
        o["view"] = .string(view.rawValue)
        return ToolOutput(result(ref, o))
    }
}
