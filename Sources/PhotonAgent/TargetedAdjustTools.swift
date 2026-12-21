import CoreGraphics
import Foundation
import PhotonCore

/// Lightroom's Targeted Adjustment Tool from the command line and MCP: name a spot on the photo
/// and how much, and the sliders for what's there move (the Tone Curve region of its brightness,
/// or the HSL / B&W Mix bands of its colour).
///
///     photon-cli target-adjust a.jpg saturation --at 0.4,0.6 --amount 20
enum TargetedAdjustTools {
    private static let kinds = TargetedAdjustment.allCases.map(\.rawValue)

    static let all: [Tool] = [
        Tool(name: "targeted_adjust", command: "target-adjust",
             summary: "Lightroom's Targeted Adjustment Tool: samples the photo at a point and moves the sliders for what is there by `amount` (as dragging up that far would): toneCurve moves the parametric region of its brightness (shadows, darks, lights, highlights); hue, saturation, luminance and bwMix move the HSL or B&W Mix bands of its colour, shared between the two nearest bands. Returns what it sampled and the values after.",
             properties: [
                "photo": .object(["type": "string", "description": "Path to a photo, or a virtual copy's id."]),
                "kind": .object(["type": "string", "description": .string("What to adjust: " + kinds.joined(separator: ", ") + "."),
                                 "enum": .array(kinds.map { .string($0) })]),
                "at": .object(["type": ["string", "array"], "description": "The point as fractions of the photo before crop: \"x,y\" (0,0 top left) or [x, y].",
                               "items": ["type": "number"]]),
                "amount": .object(["type": ["number", "string"], "description": "How far, in slider units: + raises, − lowers (e.g. 20 or -15)."]),
             ],
             required: ["photo", "kind", "at", "amount"], positionals: ["photo", "kind"], aliases: [:], run: adjust),
    ]

    static func adjust(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let kindName = try a.string("kind")
        guard let kind = TargetedAdjustment(rawValue: kindName) ?? TargetedAdjustment.allCases.first(where: { $0.label.lowercased() == kindName.lowercased() }) else {
            throw AgentError.badArgument("No kind “\(kindName)”. Kinds: \(kinds.joined(separator: ", ")).")
        }
        let at = try point(a)
        guard (0...1).contains(at.x), (0...1).contains(at.y) else { throw AgentError.badArgument("“at” is fractions of the photo, 0–1.") }
        guard let amount = try a.optDouble("amount") else { throw AgentError.badArgument("Missing “amount”.") }
        try Operations.checkRange("amount", amount, -200...200)
        let before = try ref.settings()
        let color = AutoWhiteBalance.sampleColor(try ref.source(), before, at: at)
        let target = kind.target(for: color, in: before)
        let after = kind.apply(target, to: before, dy: -amount / TargetedAdjustment.perPoint)
        if after != before { try ref.save(after) }
        var out: [String: JSON] = ["kind": .string(kind.rawValue), "sampled": .array([.number(color.r), .number(color.g), .number(color.b)])]
        switch kind {
        case .toneCurve:
            let names = ["shadows", "darks", "lights", "highlights"]
            if let r = target.region { out["region"] = .string(names[r]) }
            out["toneCurve"] = .object(["shadows": .number(after.toneCurve.shadows), "darks": .number(after.toneCurve.darks),
                                        "lights": .number(after.toneCurve.lights), "highlights": .number(after.toneCurve.highlights)])
        default:
            let values: [Double] = switch kind {
            case .hue: after.hsl.hue
            case .saturation: after.hsl.saturation
            case .luminance: after.hsl.luminance
            default: after.light.treatment.mix
            }
            out["bands"] = .object(Dictionary(uniqueKeysWithValues: ColorBand.allCases.compactMap { b -> (String, JSON)? in
                (target.bands?[b.rawValue] ?? 0) > 0 ? (b.label.lowercased(), .number(values[b.rawValue])) : nil
            }))
        }
        return ToolOutput(Operations.result(ref, out))
    }

    private static func point(_ a: Arguments) throws -> CGPoint {
        guard let v = a.raw["at"] else { throw AgentError.badArgument("Missing “at”.") }
        let n = try a.numbers(v, "at")
        guard n.count == 2 else { throw AgentError.badArgument("“at” is the point as \"x,y\" fractions of the photo.") }
        return CGPoint(x: n[0], y: n[1])
    }
}
