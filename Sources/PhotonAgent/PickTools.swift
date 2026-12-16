import CoreImage
import Foundation
import PhotonCore

/// Tools that look at the photo to pick something: Point Color swatches and the people AI masks see.
extension Operations {
    // MARK: Point Color

    static func addColorSwatch(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        guard e.pointColor.swatches.count < PointColorParams.maxSwatches else {
            throw AgentError.badArgument("Point Color holds at most \(PointColorParams.maxSwatches) swatches; remove one first.")
        }
        let hasPoint = a.has("point"), hasColor = a.has("color")
        guard hasPoint != hasColor else { throw AgentError.badArgument("Give either “point” (x,y on the edited view) or “color” (r,g,b, 0–1).") }
        let color: RGB
        if hasPoint {
            let n = try a.numbers(a.raw["point"]!, "point")
            guard n.count == 2, n.allSatisfy({ (0...1).contains($0) }) else { throw AgentError.badArgument("“point” is x,y as fractions (0…1) of the edited view.") }
            color = PointColor.sampleColor(try ref.source(), e, at: uncrop(n[0], n[1], e.crop))
        } else {
            let n = try a.numbers(a.raw["color"]!, "color")
            guard n.count == 3 else { throw AgentError.badArgument("“color” is r,g,b, each 0–1.") }
            color = RGB(n[0], n[1], n[2])
        }
        var sw = PointColorSwatch(color: color)
        if let v = try a.optDouble("hue_shift") { sw.hueShift = v }
        if let v = try a.optDouble("saturation_shift") { sw.saturationShift = v }
        if let v = try a.optDouble("luminance_shift") { sw.luminanceShift = v }
        if let v = try a.optDouble("range") { sw.range = v }
        e.pointColor.swatches.append(sw)
        try checkDevelopRanges(try filled(try JSON(encoding: e)))
        try ref.save(e)
        return ToolOutput(result(ref, ["swatch": try JSON(encoding: sw), "index": .number(Double(e.pointColor.swatches.count - 1)),
                                       "swatches": .number(Double(e.pointColor.swatches.count))]))
    }

    static func removeColorSwatch(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        let key = try a.string("swatch")
        let list = e.pointColor.swatches
        let i: Int
        if let n = Int(key) {
            guard list.indices.contains(n) else { throw AgentError.notFound("No swatch \(n): the photo has \(list.count).") }
            i = n
        } else if let found = list.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(key) == .orderedSame }) {
            i = found
        } else {
            throw AgentError.notFound("No swatch “\(key)” (use its index or id from get_settings).")
        }
        e.pointColor.swatches.remove(at: i)
        try ref.save(e)
        return ToolOutput(result(ref, ["removed": .number(Double(i)), "swatches": .number(Double(e.pointColor.swatches.count))]))
    }

    // MARK: People

    /// The people the people mask finds, left to right, with the same numbering it uses.
    static func detectPeople(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        let e = try ref.settings()
        let base = Pipeline.develop(src, e, maxDimension: 2560)
        // the key the renderer gives this photo's AI masks, so the detection is shared with them
        var h = Hasher(); h.combine(src.url); h.combine(e.quarterTurns); h.combine(e.transform)
        let people = AIMasks.detectPeople(in: base, key: "\(h.finalize())")
        func r(_ v: CGFloat) -> JSON { .number((Double(v) * 1000).rounded() / 1000) }
        let list: [JSON] = people.map { p in
            ["index": .number(Double(p.index)), "box": [r(p.bounds.minX), r(p.bounds.minY), r(p.bounds.width), r(p.bounds.height)],
             "hasFace": .bool(p.hasFace)]
        }
        return ToolOutput(result(ref, ["count": .number(Double(people.count)), "people": .array(list),
                                       "note": "Boxes are x,y,w,h fractions of the photo before crop, the frame masks use. Use an index in a mask like people:0:face+hair."]))
    }
}
