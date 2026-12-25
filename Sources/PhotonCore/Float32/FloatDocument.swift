import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Mode ▸ 32 Bits/Channel: documents of light.
//
// A 32-bit document's numbers are linear light in its profile's colours: 1 is white, and what is brighter goes on
// (`DocumentNumbers.light`). So everything that works on the document's numbers works on light, as Photoshop's 32-bit
// documents do: blend modes, soft edges, Levels, blurs. Layers keep their colours as they always did, in extended sRGB
// numbers that may pass 1. Pixel layers' bitmaps are 32-bit float TIFFs (FloatTIFF.swift). While they're painted on,
// they're the same 16-bit half floats a 16-bit document's are: about three decimal digits at any brightness.
//
// What a 32-bit document has is less than others, as in Photoshop: RGB and Grayscale only, fifteen blending modes
// (`BlendMode.inFloat`), five adjustments (`Adjustment.inFloat`).
//
// Up: what the layers hold stays, now read as light, so a Normal, opaque picture looks the same. Blending modes there
// aren't become Normal; adjustment layers there aren't go. Down: HDR Toning merges the layers and brings the light into
// what 8 or 16 bits hold; without merging, each layer ends at white.

public enum FloatDocumentError: Error, LocalizedError, Equatable {
    case mode(String)
    case command(String)
    case adjustment(String)
    case filter(String)
    case blend(String)
    public var errorDescription: String? {
        switch self {
        case .mode(let m): "A 32 Bits/Channel document is RGB or Grayscale: go to 8 or 16 Bits/Channel before \(m)."
        case .command(let c): "\(c) isn't available in a 32 Bits/Channel document: go to 8 or 16 Bits/Channel first."
        case .adjustment(let a): "\(a) isn't available in a 32 Bits/Channel document: it has Levels, Exposure, Hue/Saturation, Channel Mixer and Photo Filter."
        case .filter(let f): "\(f) isn't available in a 32 Bits/Channel document."
        case .blend(let b): "\(b) isn't available in a 32 Bits/Channel document: it has \(BlendMode.menuGroups.joined().filter { BlendMode.inFloat.contains($0) }.map(\.label).joined(separator: ", "))."
        }
    }
}

extension DocColorSpace {
    /// The profile's colours with no curve, open at both ends: a 32-bit document's numbers.
    public var lightSpace: CGColorSpace {
        switch self {
        case .sRGB, .grayGamma22, .grayGamma18, .cmyk, .lab: DocumentPixels.linearSRGB
        case .displayP3: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        case .adobeRGB: Self.adobeLight
        case .proPhotoRGB: Self.proPhotoLight
        }
    }
    private static let adobeLight = CGColorSpaceCreateExtendedLinearized(CGColorSpace(name: CGColorSpace.adobeRGB1998)!) ?? DocumentPixels.linearSRGB
    private static let proPhotoLight = CGColorSpaceCreateExtendedLinearized(CGColorSpace(name: CGColorSpace.rommrgb)!) ?? DocumentPixels.linearSRGB
}

/// View ▸ 32-bit Preview Options…: how a 32-bit document's light is shown on a screen. The document keeps it; the picture isn't changed.
public struct FloatPreview: Codable, Equatable, Hashable, Sendable {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case exposureAndGamma, highlightCompression
        public var label: String { self == .exposureAndGamma ? "Exposure and Gamma" : "Highlight Compression" }
    }
    public var method = Method.exposureAndGamma
    /// Stops, −20…20.
    public var exposure: Double = 0
    /// 0.1…10.
    public var gamma: Double = 1
    public init(method: Method = .exposureAndGamma, exposure: Double = 0, gamma: Double = 1) {
        self.method = method; self.exposure = min(max(exposure.isFinite ? exposure : 0, -20), 20); self.gamma = min(max(gamma.isFinite ? gamma : 1, 0.1), 10)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(method: (try? c.decodeIfPresent(Method.self, forKey: .method)) ?? .exposureAndGamma,
                  exposure: (try? c.decodeIfPresent(Double.self, forKey: .exposure)) ?? 0, gamma: (try? c.decodeIfPresent(Double.self, forKey: .gamma)) ?? 1)
    }

    /// `light` as it is shown. `more`: the status bar's 32-bit Exposure, in stops, which is the window's own.
    public func shown(_ light: CIImage, more: Double = 0) -> CIImage {
        switch method {
        case .exposureAndGamma: return ToneKernels.exposure(light, stops: exposure + more, gamma: gamma)
        case .highlightCompression:
            let i = more == 0 ? light : ToneKernels.exposure(light, stops: more, gamma: 1)
            return ToneKernels.compress(i, peak: ToneKernels.peak(i))
        }
    }
}

extension DocumentMode {
    /// What going to 32 Bits/Channel would change in the layers.
    public static func adjustmentsNotInFloat(_ doc: PhotonDocument) -> [DocLayer] {
        doc.allLayers.filter { if case .adjustment(let a) = $0.content { return !a.inFloat }; return false }
    }

    /// To 32 bits. The pixels stay as they are stored; they are read as light from here on.
    static func toFloat(_ doc: inout PhotonDocument) throws {
        guard !doc.canvas.colorSpace.hasPlanes else { throw FloatDocumentError.mode("\(doc.canvas.modeName) Color can't have 32 bits; use RGB Color") }
        drop(&doc) { !$0.inFloat }
        func fix(_ l: inout DocLayer) {
            if !BlendMode.inFloat.contains(l.blend) { l.blend = .normal }
            if case .group(var g) = l.content {
                for k in g.children.indices { fix(&g.children[k]) }
                l.content = .group(g)
            }
        }
        for k in doc.layers.indices { fix(&doc.layers[k]) }
    }

    /// Image ▸ Mode ▸ 8 or 16 Bits/Channel on a 32-bit document, by way of HDR Toning: its layers merged (over white, as Flatten Image)
    /// and toned into the range those have.
    public static func tone(_ doc: inout PhotonDocument, _ toning: HDRToning, to bits: Int, dither: Bool = true, renderer: DocumentRenderer) throws {
        let b = DocCanvas.validDepth(bits)
        if let s = doc.canvas.special { throw SpecialModeError.option("\(s.kind.command) documents can't be toned.") }
        guard !doc.canvas.colorSpace.hasPlanes else { throw NeedsColor("HDR Toning", in: doc.canvas.colorSpace) }
        let r = doc.canvasRect, white = CIImage(color: .white).cropped(to: r)
        let light = renderer.render(doc, scale: 1).composited(over: white).cropped(to: r)
        var c = doc.canvas
        c.bitDepth = b
        c.floatPreview = nil
        guard let cg = DocumentColorProfile.convertedBitmap(toning.apply(to: light), c.pixelFormat, dither: dither, gray: c.isGray) else {
            throw PixelAdjustError.failed("Couldn't tone the picture.")
        }
        let asset = try renderer.package.addAsset(image: cg, format: c.pixelFormat)
        doc.canvas = c
        var bg = DocumentLayerOps.bitmapLayer(asset: asset, name: "Background", canvas: c)
        bg.isBackground = true
        doc.layers = [bg]
        doc.pruneLinks()
        renderer.package.deepMasks = c.deepMasks
        renderer.invalidate()
    }

    /// The document without the adjustment layers `gone` picks. A layer clipped to one is released.
    static func drop(_ doc: inout PhotonDocument, _ gone: (Adjustment) -> Bool) {
        func keep(_ layers: [DocLayer]) -> [DocLayer] {
            var out: [DocLayer] = [], baseGone = false
            for var l in layers {
                if !l.clipped { baseGone = false }
                if case .adjustment(let a) = l.content, gone(a) { if !l.clipped { baseGone = true }; continue }
                if baseGone { l.clipped = false }
                if case .group(var g) = l.content { g.children = keep(g.children); l.content = .group(g) }
                out.append(l)
            }
            return out
        }
        guard doc.allLayers.contains(where: { if case .adjustment(let a) = $0.content { return gone(a) }; return false }) else { return }
        doc.layers = keep(doc.layers)
        if doc.layers.isEmpty {
            doc.layers = [DocLayer(.paint(PaintContent(width: doc.canvas.width, height: doc.canvas.height, transform: .centred(in: doc.canvas))), name: "Layer 1")]
        }
        DocumentLayerOps.normalizeClipping(in: &doc)
        doc.pruneLinks()
    }
}
