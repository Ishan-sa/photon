import CoreGraphics
import Foundation
import PhotonCore

/// `doc filter … adaptive-wide-angle`: what needs the layer's photo (Auto's lens profile), and how the constraints came out.
enum DocWideAngle {
    static func checked(_ f: SmartFilter, layer l: DocLayer, doc d: DocOperations.Doc) throws -> SmartFilter {
        var f = f
        let size = DocumentRenderer.bounds(of: l, in: d.doc)?.size ?? d.doc.size
        let c = WideAngle.Correction(rawValue: Int(f.value("correction"))) ?? .perspective
        if c == .auto, f.wideAngle?.profile == nil, let p = WideAngle.profile(for: LensProfileContext.layer(l, in: d.doc, package: d.package)) {
            f.wideAngle = f.wideAngle ?? WideAngle()
            f.wideAngle?.profile = p
        }
        if let why = WideAngle.problem(c, size: size, profile: f.wideAngle?.profile) { throw AgentError.badArgument(why) }
        return f
    }

    static func constraints(_ f: SmartFilter, size: CGSize) -> JSON {
        guard let g = f.wideAngle, size.width > 0, size.height > 0 else { return .array([]) }
        let r = WideAngleResult.of(f, width: size.width, height: size.height)
        func px(_ v: Double) -> JSON { .number((v * size.width * 100).rounded() / 100) }
        return .array(g.lines.enumerated().map { i, l in
            var o: [String: JSON] = ["line": .number(Double(i + 1)), "orientation": .string(l.orientation.word), "used": .bool(r.lineValid[i])]
            if r.lineValid[i], let s = r.stray(l) { o["straightWithin"] = px(s) }
            return .object(o)
        } + g.polygons.enumerated().map { i, p in
            .object(["polygon": .number(Double(i + 1)), "corners": .number(Double(p.points.count)), "used": .bool(r.polygonValid[i])])
        })
    }
}
