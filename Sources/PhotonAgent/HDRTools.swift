import CoreImage
import Foundation
import PhotonCore

/// HDR editing from the command line and MCP, and Lens Blur and HDR in a Lightroom sidecar.
///
///     photon-cli hdr a.heic --limit 2 --sdr-brightness 10
///     photon-cli export a.heic --hdr-output --format avif
///     photon-cli save-xmp a.dng
enum HDRTools {
    private static func prop(_ type: JSON, _ description: String) -> JSON { .object(["type": type, "description": .string(description)]) }

    private static let sdr: [(String, String, WritableKeyPath<SDRRendition, Double>)] = [
        ("sdr_brightness", "Brightness", \.brightness), ("sdr_contrast", "Contrast", \.contrast), ("sdr_clarity", "Clarity", \.clarity), ("sdr_highlights", "Highlights", \.highlights),
        ("sdr_shadows", "Shadows", \.shadows), ("sdr_midtones", "Midtones", \.midtones), ("sdr_whites", "Whites", \.whites), ("sdr_saturation", "Colour saturation", \.saturation),
    ]

    static let all: [Tool] = [
        Tool(name: "hdr", command: "hdr",
             summary: "Lightroom's HDR button: edits the photo in HDR, highlights brighter than SDR white kept. Any setting given turns it on. The sdr_ settings are how the photo looks on screens without HDR (Preview for SDR Display). Says whether the file has HDR light of its own, how much of the photo is brighter than SDR white and by how many stops. Export with hdr_output to keep it.",
             properties: [
                "photo": prop("string", "Path to a photo, or a virtual copy's id."),
                "on": prop("boolean", "Turns HDR on without changing a setting."), "off": prop("boolean", "Turns it off, keeping its settings."),
                "limit": prop("number", "HDR Limit: how many stops above SDR white the photo may go, 0–4 (default 4)."),
             ].merging(sdr.map { ($0.0, prop("number", "The SDR look's \($0.1), −100…100.")) }) { a, _ in a },
             required: ["photo"], positionals: ["photo"], aliases: [:], run: hdr),
        Tool(name: "save_xmp", command: "save-xmp",
             summary: "Writes the photo's Lens Blur and HDR settings into the .xmp sidecar beside it, as Lightroom and Camera Raw keep them (making the sidecar when there is none, leaving everything else in it). Only these two: Photon's other edits stay in its own sidecar.",
             properties: ["photo": prop("string", "Path to a photo.")], required: ["photo"], positionals: ["photo"], aliases: [:], run: saveXMP),
    ]

    static func hdr(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let before = try ref.settings()
        var e = before, set = try a.bool("on")
        let off = try a.bool("off")
        if set, off { throw AgentError.badArgument("Give on or off, not both.") }
        if let v = try a.optDouble("limit") { try Operations.checkRange("limit", v, 0...HDRParams.maxLimit); e.hdr.limit = v; set = true }
        for (k, _, p) in sdr { if let v = try a.optDouble(k) { try Operations.checkRange(k, v, -100...100); e.hdr.sdr[keyPath: p] = v; set = true } }
        if off { e.hdr.enabled = false } else if set { e.hdr.enabled = true }
        if e != before { try ref.save(e) }
        let src = try ref.source()
        var o: [String: JSON] = ["hdr": try JSON(encoding: e.hdr), "changed": .bool(e != before), "fileHasHDR": .bool(src.hasHDR)]
        if let k = src.hdrKind { o["fileHDR"] = .string(k.rawValue) }
        if e.hdr.enabled { o["histogram"] = stats(src, e) }
        return ToolOutput(Operations.result(ref, o))
    }

    /// What of the photo is above SDR white.
    static func stats(_ src: SourceImage, _ e: EditSettings) -> JSON {
        let h = HDRHistogram.compute(Pipeline.render(src, Upright.resolved(e, src), maxDimension: Histogram.maxEdge, hdr: .hdr), limit: e.hdr.limit, context: Operations.histogramContext)
        func r(_ v: Double, _ k: Double) -> JSON { .number((v * k).rounded() / k) }
        return .object(["aboveSDRWhitePercent": r(Double(h.aboveSDR) * 100, 100), "atHDRLimitPercent": r(Double(h.clipped) * 100, 100), "stopsAboveSDRWhite": r(Double(h.topStops), 100)])
    }

    static func saveXMP(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        guard !ref.item.isVirtualCopy else { throw AgentError.badArgument("A virtual copy has no .xmp of its own: that's the photo's.") }
        let e = try ref.settings()
        guard !e.lensBlur.strokes.isEmpty || e.lensBlur != LensBlurParams() || !e.hdr.isDefault || LibraryMetadataXMP.sidecar(for: ref.master) != nil else {
            throw AgentError.badArgument("\(ref.master.lastPathComponent) has no Lens Blur or HDR settings to write.")
        }
        let url = try XMPLensBlurHDR.save(e, besides: ref.master)
        var o: [String: JSON] = ["xmp": .string(url.path)]
        if !e.lensBlur.strokes.isEmpty { o["warnings"] = [.string("Refine's brush strokes aren't written: Lightroom keeps them in a form of its own.")] }
        return ToolOutput(Operations.result(ref, o))
    }
}
