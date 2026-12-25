import Foundation
import ImageIO

/// Lightroom / Camera Raw develop settings (`crs:` properties) in a photo's XMP, mapped onto
/// Photon's settings, the same way a Lightroom catalog's are (`LightroomDevelop`): the sliders both have,
/// Lens Blur and HDR here, and masks, healing spots, curves, colour grading, the crop with its angle and Transform there. Read from the `.xmp` sidecar next to the photo first, then XMP inside the
/// file (DNG, JPEG, TIFF). Photon writes `crs:` settings only when
/// asked (`MetadataFiles.save`, by `XMPDevelopWriter`).
///
/// Used for a photo that has no Photon edits of its own yet: Lightroom's import reads the
/// develop settings an earlier Lightroom (or Bridge / Camera Raw) left with the photo.
public enum XMPDevelop {
    static let namespace = "http://ns.adobe.com/camera-raw-settings/1.0/"

    /// The settings in the photo's XMP, or nil when it has no develop settings Photon can use.
    public static func settings(for photo: URL) -> EditSettings? {
        let raw = PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased())
        if let s = LibraryMetadataXMP.sidecar(for: photo), let d = try? Data(contentsOf: s),
           let meta = CGImageMetadataCreateFromXMPData(d as CFData), let e = settings(meta, isRAW: raw, photo: photo) { return e }
        if let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil), let e = settings(meta, isRAW: raw, photo: photo) { return e }
        return nil
    }

    /// The `tree` of the packet `settings(for:)` takes its settings from.
    static func tree(for photo: URL) -> [String: LuaValue] {
        let raw = PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased())
        if let s = LibraryMetadataXMP.sidecar(for: photo), let d = try? Data(contentsOf: s),
           let meta = CGImageMetadataCreateFromXMPData(d as CFData), settings(meta, isRAW: raw) != nil { return tree(meta) }
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return [:] }
        return tree(meta)
    }

    /// The settings in an XMP packet (nil when it has no `crs:` develop values).
    public static func settings(xmp data: Data, isRAW: Bool) -> EditSettings? {
        guard let meta = CGImageMetadataCreateFromXMPData(data as CFData) else { return nil }
        return settings(meta, isRAW: isRAW)
    }

    /// The `crs:` values, by property name.
    static func values(_ meta: CGImageMetadata) -> [String: String] {
        var out: [String: String] = [:]
        CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { _, tag in
            guard (CGImageMetadataTagCopyNamespace(tag) as String?) == namespace,
                  let name = CGImageMetadataTagCopyName(tag) as String? else { return true }
            if let v = CGImageMetadataTagCopyValue(tag) as? String { out[name] = v }
            return true
        }
        return out
    }

    /// `photo`: the picture they belong to, whose size and turn the masks and the crop need; without it only the sliders come.
    static func settings(_ meta: CGImageMetadata, isRAW: Bool, photo: URL? = nil) -> EditSettings? {
        let v = values(meta), blur = XMPLensBlurHDR.lensBlurFields(meta)
        guard !v.isEmpty || !blur.isEmpty, v["AlreadyApplied"]?.lowercased() != "true" else { return nil }
        var found = settings(v, isRAW: isRAW)
        if let p = XMPLensBlurHDR.lensBlur(blur), p != LensBlurParams() { found = found ?? EditSettings(); found?.lensBlur = p }
        // (a file saved with every slider at its start, or with only a curve, says so)
        guard let sliders = found ?? (v["HasSettings"]?.lowercased() == "true" ? EditSettings() : nil) else { return nil }
        guard let photo, let about = LightroomDevelop.Photo(photo, isRAW: isRAW, shown: orientation(meta)) else { return sliders }
        return LightroomDevelop.convert(tree(meta), photo: about)?.settings ?? sliders
    }

    /// How Lightroom turned the photo (`tiff:Orientation`), when the XMP says.
    private static func orientation(_ meta: CGImageMetadata) -> Int? {
        (CGImageMetadataCopyStringValueWithPath(meta, nil, "tiff:Orientation" as CFString) as String?).flatMap { Int($0) }.flatMap { (1...8).contains($0) ? $0 : nil }
    }

    /// Every `crs:` value with what's under it, as the table a Lightroom catalog keeps the same settings in.
    static func tree(_ meta: CGImageMetadata) -> [String: LuaValue] {
        var out: [String: LuaValue] = [:]
        CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { _, tag in
            if (CGImageMetadataTagCopyNamespace(tag) as String?) == namespace, let n = CGImageMetadataTagCopyName(tag) as String? {
                out[n] = value(CGImageMetadataTagCopyValue(tag), under: n, depth: 0)
            }
            return true
        }
        return out
    }

    private static func value(_ v: CFTypeRef?, under name: String, depth: Int) -> LuaValue {
        guard let v, depth < 12 else { return .null }
        if CFGetTypeID(v) == CGImageMetadataTagGetTypeID() { return value(CGImageMetadataTagCopyValue(v as! CGImageMetadataTag), under: name, depth: depth) }
        if let s = v as? String {
            switch s.lowercased() { case "true": return .bool(true); case "false": return .bool(false); default: return .string(s) }
        }
        if let a = v as? [AnyObject] {
            // a curve's points are "x, y" here, and one number after the other in a catalog
            if name.hasPrefix("ToneCurve") {
                return .table(array: a.flatMap { p in (value(p, under: "", depth: depth + 1).string ?? "").split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) } }, fields: [:])
            }
            return .table(array: a.map { value($0, under: "", depth: depth + 1) }, fields: [:])
        }
        if let d = v as? [String: AnyObject] {
            var f: [String: LuaValue] = [:]
            for (k, x) in d { let n = k.split(separator: ":").last.map(String.init) ?? k; f[n] = value(x, under: n, depth: depth + 1) }
            return .table(array: [], fields: f)
        }
        return (v as? NSNumber).map { .number($0.doubleValue) } ?? .null
    }

    /// Maps Camera Raw property values onto Photon's settings. nil when none of them is one Photon maps.
    static func settings(_ v: [String: String], isRAW: Bool) -> EditSettings? {
        // an export: they're how the picture was made, and are in its pixels
        if v["AlreadyApplied"]?.lowercased() == "true" { return nil }
        var e = EditSettings()
        var used = false
        func num(_ k: String) -> Double? {
            guard let s = v[k]?.trimmingCharacters(in: .whitespaces) else { return nil }
            return Double(s.hasPrefix("+") ? String(s.dropFirst()) : s)
        }
        func set(_ k: String, _ range: ClosedRange<Double>, _ apply: (Double) -> Void) {
            guard let n = num(k), n.isFinite else { return }
            apply(min(max(n, range.lowerBound), range.upperBound))
            used = true
        }
        let pm: ClosedRange<Double> = -100...100
        set("Exposure2012", -5...5) { e.light.exposure = $0 }
        set("Contrast2012", pm) { e.light.contrast = $0 }
        set("Highlights2012", pm) { e.light.highlights = $0 }
        set("Shadows2012", pm) { e.light.shadows = $0 }
        set("Whites2012", pm) { e.light.whites = $0 }
        set("Blacks2012", pm) { e.light.blacks = $0 }
        set("Texture", pm) { e.light.texture = $0 }
        set("Clarity2012", pm) { e.light.clarity = $0 }
        set("Dehaze", pm) { e.light.dehaze = $0 }
        set("Vibrance", pm) { e.light.vibrance = $0 }
        set("Saturation", pm) { e.light.saturation = $0 }

        // white balance: a RAW's is absolute (Kelvin, tint); other photos' is relative (−100…100)
        let wb = v["WhiteBalance"]?.lowercased()
        if isRAW {
            if let wb, wb != "as shot", let k = num("Temperature"), let t = num("Tint"), k.isFinite, t.isFinite {
                let w = AdobeWhiteBalance.decoder(kelvin: k, tint: t)
                e.light.whiteBalance = WhiteBalance(kelvin: w.kelvin, tint: w.tint)
                used = true
            }
        } else if wb != "as shot" {
            set("Temperature", pm) { e.light.temperature = $0 }
            set("Tint", pm) { e.light.tint = $0 }
        }
        if v["ConvertToGrayscale"]?.lowercased() == "true" { e.light.treatment.monochrome = true; used = true }

        // HSL: Lightroom's eight bands, in Photon's order
        let bands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
        for (i, b) in bands.enumerated() {
            set("HueAdjustment" + b, pm) { e.hsl.hue[i] = $0 }
            set("SaturationAdjustment" + b, pm) { e.hsl.saturation[i] = $0 }
            set("LuminanceAdjustment" + b, pm) { e.hsl.luminance[i] = $0 }
        }

        set("Sharpness", 0...150) { e.detail.sharpenAmount = $0 }
        set("SharpenRadius", 0.5...3) { e.detail.sharpenRadius = $0 }
        set("SharpenDetail", 0...100) { e.detail.sharpenDetail = $0 }
        set("SharpenEdgeMasking", 0...100) { e.detail.sharpenMasking = $0 }
        set("LuminanceSmoothing", 0...100) { e.detail.noiseLuminance = $0 }
        set("ColorNoiseReduction", 0...100) { e.detail.noiseColor = $0 }

        if isRAW, let on = num("LensProfileEnable") { e.lens.profile = on == 1; used = true }
        set("LensProfileVignettingScale", LensShading.amountRange) { e.lens.profileVignetting = $0 }
        if let ca = v["AutoLateralCA"] { e.lens.removeChromaticAberration = ca == "1" || ca.lowercased() == "true"; used = used || e.lens.removeChromaticAberration }
        set("DefringePurpleAmount", 0...20) { e.lens.purpleAmount = $0 }
        set("DefringePurpleHueLo", 0...100) { e.lens.purpleHueLow = $0 }
        set("DefringePurpleHueHi", 0...100) { e.lens.purpleHueHigh = $0 }
        set("DefringeGreenAmount", 0...20) { e.lens.greenAmount = $0 }
        set("DefringeGreenHueLo", 0...100) { e.lens.greenHueLow = $0 }
        set("DefringeGreenHueHi", 0...100) { e.lens.greenHueHigh = $0 }

        set("PostCropVignetteAmount", pm) { e.effects.vignetteAmount = $0 }
        set("PostCropVignetteMidpoint", 0...100) { e.effects.vignetteMidpoint = $0 }
        set("PostCropVignetteRoundness", pm) { e.effects.vignetteRoundness = $0 }
        set("PostCropVignetteFeather", 0...100) { e.effects.vignetteFeather = $0 }
        set("PostCropVignetteHighlightContrast", 0...100) { e.effects.vignetteHighlights = $0 }
        set("GrainAmount", 0...100) { e.effects.grainAmount = $0 }
        set("GrainSize", 0...100) { e.effects.grainSize = $0 }
        set("GrainFrequency", 0...100) { e.effects.grainRoughness = $0 }

        if let h = XMPLensBlurHDR.hdr(v) { e.hdr = h; used = true }

        // an unrotated crop (Lightroom keeps a rotated crop's corners in the rotated frame)
        if v["HasCrop"]?.lowercased() == "true", (num("CropAngle") ?? 0) == 0,
           let l = num("CropLeft"), let t = num("CropTop"), let r = num("CropRight"), let b = num("CropBottom"),
           r > l, b > t, l >= 0, t >= 0, r <= 1, b <= 1 {
            e.crop.x = l; e.crop.y = t; e.crop.w = r - l; e.crop.h = b - t
            e.crop.ratio = .free
            used = true
        }
        return used ? e : nil
    }
}

extension Sidecar {
    /// The photo's Photon edits; for a photo Photon has no sidecar for, the develop settings
    /// Lightroom left in its XMP (nil when there are none either).
    public static func loadOrXMP(for photo: URL) throws -> EditSettings? {
        if let s = try load(for: photo) { return s }
        guard VirtualCopy.parse(photo) == nil else { return nil }
        return XMPDevelop.settings(for: photo)
    }

    /// `loadOrXMP` without side effects: a sidecar that can't be read gives nil and stays where it is.
    public static func peekOrXMP(for photo: URL) -> EditSettings? {
        if let s = peek(for: photo) { return s }
        guard VirtualCopy.parse(photo) == nil, !hasFile(for: photo) else { return nil }
        return XMPDevelop.settings(for: photo)
    }
}

/// Lightroom's Preferences ▸ General ▸ Import Options that the library and import share (the app
/// and photon-cli read the same setting).
public enum LibraryPreferences {
    static let separateJPEGsKey = "import.treatJPEGsAsSeparate"

    /// "Treat JPEG files next to raw files as separate photos" (off by default, as in Lightroom):
    /// off, a JPEG with a RAW's name is that RAW's sidecar (one photo, "ARW + JPG"); on, its own photo.
    public static var separateJPEGs: Bool {
        get { CloudProvider.store.bool(forKey: separateJPEGsKey) }
        set { CloudProvider.store.set(newValue, forKey: separateJPEGsKey) }
    }
}
