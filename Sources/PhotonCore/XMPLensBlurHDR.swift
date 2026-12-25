import Foundation
import ImageIO

/// Lens Blur and HDR as Lightroom and Camera Raw keep them (`crs:LensBlur`, `crs:HDREditMode`,
/// `crs:SDRBrightness`…), read and written. The names and numbers are from files other people published,
/// not from Adobe's documentation. What Lightroom has and Photon hasn't (the depth map it stores beside
/// its catalog, its brushes' masks) isn't read, and Photon's own brushes and Midtones aren't written.
public enum XMPLensBlurHDR {
    private static func number(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespaces) else { return nil }
        if s.lowercased() == "true" { return 1 }
        return Double(s.hasPrefix("+") ? String(s.dropFirst()) : s).flatMap { $0.isFinite ? $0 : nil }
    }
    private static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double { min(max(v, r.lowerBound), r.upperBound) }

    // MARK: Lens Blur

    /// The struct's fields to Photon's settings; nil when there's nothing in them.
    public static func lensBlur(_ f: [String: String]) -> LensBlurParams? {
        guard !f.isEmpty else { return nil }
        var p = LensBlurParams()
        p.active = number(f["Active"]) == 1
        if let a = number(f["BlurAmount"]) { p.amount = clamp(a, 0...100) }
        if let b = number(f["HighlightsBoost"]) { p.boost = clamp(b, 0...100) }
        // a FocalRangeSource of 0 is taken for Subject Focus; without one the range is as it was set
        if let t = f["FocalRange"], let r = FocalRange(text: t), number(f["FocalRangeSource"]) != 0 { p.range = r }
        let shape = number(f["BokehShape"]) ?? 0, detail = number(f["BokehShapeDetail"]) ?? 0, sphere = number(f["SphericalAberration"]) ?? 0
        p.shape = (number(f["CatEyeAmount"]) ?? 0) > 0 ? .catEye : shape == 1 ? .ring : sphere > 0 ? .bubble : detail > 0 ? .blade : .circle
        return p
    }

    public static func fields(_ p: LensBlurParams) -> [String: String] {
        func t(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
        var f = ["Version": "1", "Active": p.active ? "True" : "False", "BlurAmount": t(p.amount), "HighlightsThreshold": "50", "HighlightsBoost": t(p.boost),
                 "BokehShape": "0", "BokehShapeDetail": "0", "BokehAspect": "0", "BokehRotation": "0", "SphericalAberration": "0", "CatEyeAmount": "0", "CatEyeScale": "100"]
        if let r = p.range { f["FocalRange"] = r.text; f["FocalRangeSource"] = "2" } else { f["FocalRangeSource"] = "0" }
        switch p.shape {
        case .circle: break
        case .bubble: f["SphericalAberration"] = "80"
        case .blade: f["BokehShapeDetail"] = "1"; f["BokehRotation"] = "50"
        case .ring: f["BokehShape"] = "1"; f["BokehShapeDetail"] = "3"; f["SphericalAberration"] = "25"
        case .catEye: f["CatEyeAmount"] = "80"
        }
        return f
    }

    // MARK: HDR

    private static let sdr: [(String, WritableKeyPath<SDRRendition, Double>)] = [
        ("SDRBrightness", \.brightness), ("SDRContrast", \.contrast), ("SDRClarity", \.clarity), ("SDRHighlights", \.highlights),
        ("SDRShadows", \.shadows), ("SDRWhites", \.whites), ("SDRBlend", \.saturation),
    ]
    static let hdrKeys = ["HDREditMode", "HDRMaxValue"] + sdr.map(\.0)

    /// nil when none of the values says anything but "off".
    public static func hdr(_ v: [String: String]) -> HDRParams? {
        var h = HDRParams()
        h.enabled = number(v["HDREditMode"]) == 1
        if let m = number(v["HDRMaxValue"]) { h.limit = clamp(m, 0...HDRParams.maxLimit) }
        for (k, p) in sdr { if let n = number(v[k]) { h.sdr[keyPath: p] = clamp(n, -100...100) } }
        return h.enabled || !h.sdr.isDefault ? h : nil
    }

    public static func fields(_ h: HDRParams) -> [String: String] {
        guard !h.isDefault else { return [:] }
        func t(_ v: Double) -> String { v > 0 ? "+\(Int(v.rounded()))" : "\(Int(v.rounded()))" }
        var f = ["HDREditMode": h.enabled ? "1" : "0", "HDRMaxValue": String(format: "%+.2f", h.limit)]
        for (k, p) in sdr { f[k] = t(h.sdr[keyPath: p]) }
        return f
    }

    // MARK: XMP

    /// `crs:LensBlur`'s fields in a packet.
    static func lensBlurFields(_ meta: CGImageMetadata) -> [String: String] {
        guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "crs:LensBlur" as CFString) ?? find(meta), let d = CGImageMetadataTagCopyValue(tag) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in d {
            let name = k.split(separator: ":").last.map(String.init) ?? k
            if let s = v as? String { out[name] = s }
            else if CFGetTypeID(v as CFTypeRef) == CGImageMetadataTagGetTypeID(), let s = CGImageMetadataTagCopyValue(v as! CGImageMetadataTag) as? String { out[name] = s }
        }
        return out
    }

    private static func find(_ meta: CGImageMetadata) -> CGImageMetadataTag? {
        ((CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag]) ?? []).first {
            (CGImageMetadataTagCopyNamespace($0) as String?) == XMPDevelop.namespace && (CGImageMetadataTagCopyName($0) as String?) == "LensBlur"
        }
    }

    /// The packet with `e`'s Lens Blur and HDR in it and everything else as it was; `old` nil makes a new one.
    /// nil when `old` can't be read.
    public static func packet(_ e: EditSettings, into old: Data?) -> Data? {
        let meta: CGMutableImageMetadata
        if let old {
            guard let m = CGImageMetadataCreateFromXMPData(old as CFData), let c = CGImageMetadataCreateMutableCopy(m) else { return nil }
            meta = c
        } else { meta = CGImageMetadataCreateMutable() }
        put(e, into: meta)
        return CGImageMetadataCreateXMPData(meta, nil) as Data?
    }

    static func put(_ e: EditSettings, into meta: CGMutableImageMetadata) {
        let ns = XMPDevelop.namespace as CFString, prefix = "crs" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, prefix, nil)
        func put(_ name: String, _ type: CGImageMetadataType, _ value: CFTypeRef) {
            guard let t = CGImageMetadataTagCreate(ns, prefix, name as CFString, type, value) else { return }
            CGImageMetadataSetTagWithPath(meta, nil, "crs:\(name)" as CFString, t)
        }
        func remove(_ name: String) { CGImageMetadataRemoveTagWithPath(meta, nil, "crs:\(name)" as CFString) }
        if e.lensBlur == LensBlurParams() { remove("LensBlur") } else {
            let fields = Self.fields(e.lensBlur)
            var tags: [String: CGImageMetadataTag] = [:]
            for (k, v) in fields { tags[k] = CGImageMetadataTagCreate(ns, prefix, k as CFString, .string, v as CFString) }
            put("LensBlur", .structure, tags as CFDictionary)
        }
        for k in hdrKeys { remove(k) }
        for (k, v) in fields(e.hdr) { put(k, .string, v as CFString) }
    }

    /// Writes them to the `.xmp` beside a photo (made if there's none; the rest of one that's there stays).
    /// Only when asked: Photon doesn't write other programs' develop settings by itself.
    @discardableResult
    public static func save(_ e: EditSettings, besides photo: URL) throws -> URL {
        let url = LibraryMetadataXMP.sidecar(for: photo) ?? photo.deletingPathExtension().appendingPathExtension("xmp")
        let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard let d = packet(e, into: old) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path]) }
        if d != old { try SafeFiles.replacing(url) { try d.write(to: $0) } }
        return url
    }
}
