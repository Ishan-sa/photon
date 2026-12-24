import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Mode ▸ CMYK Color: converting what a document holds into inks and back, and what a CMYK
// document has. `DocumentColorProfile.convert` does the walking.

enum InkMode {
    /// A colour converted between profiles one of which is CMYK. RGB results clip to the profile.
    static func converted(_ c: RGB, from: DocColorSpace, to: DocColorSpace, intent: RenderingIntent, blackPoint: Bool) -> RGB {
        let look = from.ink.map { $0.color($0.ink(c), intent: intent, blackPoint: blackPoint).plain } ?? from.gray.map { $0.color($0.numbers(c)) } ?? c.plain
        if let p = to.ink { return p.color(p.separate(look, intent: intent, blackPoint: blackPoint)) }
        return DocumentPixels.compositorColor(DocumentPixels.documentNumbers(look, in: to), from: to)
    }

    /// A stored bitmap converted the same way, as a new asset; nil when it can't be read.
    static func converted(_ id: String, from: DocColorSpace, to: DocColorSpace, bits: Int, intent: RenderingIntent, blackPoint: Bool,
                          dither: Bool, package: DocumentPackage) throws -> String? {
        let light: CIImage
        if let own = from.ink, let b = package.inkBitmap(id) {
            let p = b.picture(own)
            light = own.look(cmy: p.cmy, k: p.k, intent: intent, blackPoint: blackPoint)
        } else {
            guard let img = CIImage(contentsOf: package.assetURL(id)) else { return nil }
            light = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        let format = DocPixelFormat(space: to, bits: bits)
        if let p = to.ink {
            guard let b = InkPicture(light: light, profile: p, intent: intent, blackPoint: blackPoint).bitmap(bits: bits, dither: dither) else { return nil }
            return try package.addAsset(ink: b)
        }
        guard let cg = DocumentColorProfile.convertedBitmap(light, format, dither: dither, gray: from.isGray) else { return nil }
        return try package.addAsset(image: cg, format: format)
    }

    /// An adjustment's settings for the mode it is going to. Levels' and Curves' Red, Green and Blue
    /// become Cyan, Magenta and Yellow (their numbers run the same way: 255 is no ink), and Black goes
    /// with CMYK. The Channel Mixer's rows are turned from light into ink.
    static func converted(_ a: Adjustment, from: DocColorSpace, to: DocColorSpace) -> Adjustment {
        if from.isLab != to.isLab, !from.isCMYK, !to.isCMYK { return to.isLab ? a.byLabChannel : a.fromLabChannels }
        guard from.isCMYK != to.isCMYK else { return a }
        if from.isLab { return a.fromLabChannels }                        // (to CMYK)
        switch a {
        case .levels(var p): p.black = nil; return to.isLab ? Adjustment.levels(p).byLabChannel : .levels(p)
        case .curves(var p): p.black = nil; return to.isLab ? Adjustment.curves(p).byLabChannel : .curves(p)
        case .channelMixer(var m):
            if to.isCMYK {
                func row(_ r: [Double]) -> [Double] { [r[0], r[1], r[2], 0, 100 - r[0] - r[1] - r[2] - r[3]] }
                m.inks = m.monochrome ? nil : [row(m.red), row(m.green), row(m.blue), [0, 0, 0, 100, 0]]
            } else {
                let r = m.inkRows
                func row(_ r: [Double]) -> [Double] { [r[0], r[1], r[2], 100 - r[0] - r[1] - r[2] - r[4]] }
                m.red = row(r[0]); m.green = row(r[1]); m.blue = row(r[2]); m.inks = nil
            }
            return .channelMixer(m)
        default: return a
        }
    }
}

extension Adjustment.Kind {
    /// Whether a document with this profile can have the adjustment (Photoshop dims the others).
    public func available(in space: DocColorSpace) -> Bool {
        if space.isGray { return !needsColor }
        if space.isCMYK {
            switch self {
            case .vibrance, .blackWhite, .exposure, .colorLookup, .develop: return false
            default: return true
            }
        }
        if space.isLab {
            switch self {
            case .vibrance, .blackWhite, .channelMixer, .selectiveColor, .colorLookup, .develop: return false
            default: return true
            }
        }
        return true
    }
}

extension SmartFilterKind {
    /// Whether a document with this profile can have the filter (Photoshop dims the others).
    public func available(in space: DocColorSpace) -> Bool { !(space.hasPlanes && Self.needsRGB.contains(self)) }
    static let needsRGB: Set<SmartFilterKind> = [.lensFlare, .lensCorrection, .oilPaint]
    /// In a Lab document these work on how the picture looks: they make blacks, whites and colours of
    /// their own, which aren't L, a and b.
    static let worksOnTheLook: Set<SmartFilterKind> = needsRGB.union([.emboss, .findEdges, .colorHalftone, .mezzotint, .differenceClouds, .solarize, .traceContour, .custom, .extrude, .highPass, .shadowsHighlights])
}

extension DocumentMode {
    /// Image ▸ Mode ▸ CMYK Color with the working profile, or another CMYK `profile`.
    public static func toCMYK(_ doc: inout PhotonDocument, profile: DocColorSpace = .workingCMYK, intent: RenderingIntent = .relativeColorimetric,
                              blackPoint: Bool = true, flatten: Bool = false, dither: Bool = true, renderer: DocumentRenderer) throws {
        guard !doc.canvas.isCMYK, profile.isCMYK else { return }
        try DocumentColorProfile.convert(&doc, to: profile, intent: intent, blackPointCompensation: blackPoint, dither: dither, flatten: flatten, renderer: renderer)
    }
}
