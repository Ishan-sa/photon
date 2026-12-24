import Foundation
import PhotonCore

/// `photon-cli doc convert-profile <doc> <profile> [--intent …] [--no-bpc] [--flatten]`,
/// `photon-cli doc assign-profile <doc> <profile>` and their MCP tools: Photoshop's Edit ▸ Convert
/// to Profile and Edit ▸ Assign Profile on a Compose document. Profiles: sRGB, displayP3,
/// adobeRGB, proPhotoRGB, the grey grayGamma22 and grayGamma18, cmyk or a CMYK profile by name or .icc file, and lab. No profile: shows the document's.
enum DocProfileTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let names = (DocColorSpace.allCases + DocColorSpace.grays).map(\.rawValue) + ["cmyk", "lab"]
    static let profile = prop("string", "sRGB, displayP3, adobeRGB or proPhotoRGB (Photoshop's names work too: “Adobe RGB (1998)”, “ProPhoto RGB”…); grayGamma22 or grayGamma18 for Grayscale documents; for CMYK ones cmyk (Generic CMYK), an installed CMYK profile's name, or the path of a .icc file.")

    static let all: [Tool] = [
        Tool(name: "photon_doc_convert_profile", command: "doc convert-profile",
             summary: "Converts a document to another profile (between RGB and a grey one it changes the mode, as doc mode does), as Photoshop's Edit ▸ Convert to Profile: the document's numbers are rewritten in the new profile and its layers keep their colours (those outside a smaller gamut clip; image layers keep their own, as smart objects do). Blend modes, opacity and adjustment layers work on the new numbers, so a layered document can look different: flatten keeps its look. Pixel layers' bitmaps are rewritten in the new profile at the document's bit depth. intent: perceptual, saturation, relative (default) or absolute. CMYK profiles have a table for each intent, and black_point_compensation puts black on the darkest the inks reach. The RGB and grey ones are matrix profiles, so perceptual and saturation give the relative result (as Photoshop's ACE engine); absolute keeps the source's white point (sRGB and Adobe RGB are D65, ProPhoto D50, Display P3 records D50), so sRGB → ProPhoto turns blue and ProPhoto → sRGB yellow. black_point_compensation (default on) changes nothing between RGB and grey ones. dither (default on): Use Dither for 8-bit documents. flatten: Flatten Image to Preserve Appearance first. No profile: shows the document's.",
             properties: [
                "doc": DocTools.doc, "profile": profile,
                "intent": prop("string", "perceptual, saturation, relative (default) or absolute."),
                "black_point_compensation": prop("boolean", "Use Black Point Compensation (default true)."),
                "dither": prop("boolean", "Use Dither (default true; 8-bit documents)."),
                "flatten": prop("boolean", "Flatten Image to Preserve Appearance."),
             ], required: ["doc"], positionals: ["doc", "profile"], aliases: ["bpc": "black_point_compensation"], run: convert),
        Tool(name: "photon_doc_assign_profile", command: "doc assign-profile",
             summary: "Assigns a document another profile of its own mode, as Photoshop's Edit ▸ Assign Profile: its numbers stay and are read in the new profile, so its look changes (pixel layers are re-tagged; text, shape, fill, paint and layer style colours and image layers are re-read). No profile: shows the document's.",
             properties: ["doc": DocTools.doc, "profile": profile],
             required: ["doc"], positionals: ["doc", "profile"], aliases: [:], run: assign),
    ]

    static func parse(_ s: String) throws -> DocColorSpace {
        if s.lowercased().hasSuffix(".icc") || s.lowercased().hasSuffix(".icm") {
            guard let data = try? Data(contentsOf: Operations.path(s)), let p = InkProfile.register(data) else { throw AgentError.badArgument("“\(s)” isn't a CMYK profile.") }
            return .cmyk(p.id)
        }
        guard let p = DocColorSpace.parse(s) else {
            throw AgentError.badArgument("“\(s)” isn't a profile Photon has: \(names.joined(separator: ", ")).")
        }
        return p
    }

    static func describe(_ p: DocColorSpace) -> JSON {
        ["profile": .string(p.rawValue), "name": .string(p.profileName)]
    }

    static func convert(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas.colorSpace
        var o: [String: JSON] = ["before": describe(before)]
        if let s = try a.optString("profile") {
            let p = try parse(s)
            let intent = try a.optString("intent").map { s -> RenderingIntent in
                guard let i = RenderingIntent.parse(s) else { throw AgentError.badArgument("“\(s)”: intent is perceptual, saturation, relative or absolute.") }
                return i
            } ?? .relativeColorimetric
            let bpc = a.has("black_point_compensation") ? try a.bool("black_point_compensation") : true
            let flatten = try a.bool("flatten")
            let dither = a.has("dither") ? try a.bool("dither") : true
            do {
                try DocumentColorProfile.convert(&d.doc, to: p, intent: intent, blackPointCompensation: bpc, dither: dither, flatten: flatten,
                                                 renderer: DocumentRenderer(package: d.package))
            } catch { throw AgentError.badArgument(error.localizedDescription) }
            try DocOperations.save(d)
            o["intent"] = .string(intent.rawValue)
            o["effectiveIntent"] = .string(intent.effective.rawValue)
            o["whitePointShift"] = .bool(intent.effective == .absoluteColorimetric && DocumentColorProfile.whiteShift(from: before, to: p) != nil)
            o["blackPointCompensation"] = .bool(bpc)
            o["flattened"] = .bool(flatten)
        }
        o["after"] = describe(d.doc.canvas.colorSpace)
        return try DocOperations.result(d, o)
    }

    static func assign(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        var o: [String: JSON] = ["before": describe(d.doc.canvas.colorSpace)]
        if let s = try a.optString("profile") {
            let p = try parse(s)
            do { try DocumentColorProfile.assign(&d.doc, to: p, package: d.package) } catch {
                throw AgentError.badArgument(error.localizedDescription)
            }
            try DocOperations.save(d)
        }
        o["after"] = describe(d.doc.canvas.colorSpace)
        return try DocOperations.result(d, o)
    }
}
