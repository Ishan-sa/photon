import Foundation

/// Blending Options in a PSD layer record (Adobe Photoshop File Formats Specification, "Additional
/// Layer Information", adobe.com/devnet-apps/photoshop/fileformatashtml; key names and layouts as
/// psd-tools and ag-psd read them):
///
///   'knko'  Knockout: 1 byte (0 none, 1 shallow, 2 deep; readers that treat it as a flag see any
///           knockout as on) + 3 bytes padding
///   'infx'  Blend Interior Elements (Blend Interior Effects as Group): 1 byte + 3 padding
///   'clbl'  Blend Clipping Elements (Blend Clipped Layers as Group): 1 byte + 3 padding
///   'tsly'  Transparency Shapes Layer: 1 byte + 3 padding
///   'lmgm'  Layer Mask as Global Mask (Layer Mask Hides Effects): 1 byte + 3 padding
///   'vmgm'  Vector Mask as Global Mask (Vector Mask Hides Effects): 1 byte + 3 padding
///   'brst'  Channel Blending Restrictions: one 4-byte channel number (0 R, 1 G, 2 B; C, M, Y, K are 0…3) per channel
///           left out of the blend
///
/// and Blend If as the record's blending ranges: composite grey then each channel, a source
/// (This Layer) and a destination (Underlying Layer) range each, 4 bytes: black low, black high,
/// white low, white high (0…255).
enum PSDBlending {
    static func flagBlock(_ key: String, _ v: UInt8) -> PSDFile.Block {
        PSDFile.Block(key: key, data: Data([v, 0, 0, 0]))
    }

    /// The blocks for a layer's Advanced Blending (none when it has Photoshop's defaults).
    static func blocks(_ b: AdvancedBlending?) -> [PSDFile.Block] {
        guard let b, !b.isDefault else { return [] }
        let ko: UInt8 = switch b.knockout { case .none: 0; case .shallow: 1; case .deep: 2 }
        var out = [flagBlock("knko", ko), flagBlock("infx", b.blendInteriorAsGroup ? 1 : 0), flagBlock("clbl", b.blendClippedAsGroup ? 1 : 0),
                   flagBlock("tsly", b.transparencyShapesLayer ? 1 : 0), flagBlock("lmgm", b.layerMaskHidesEffects ? 1 : 0),
                   flagBlock("vmgm", b.vectorMaskHidesEffects ? 1 : 0)]
        if !b.allChannels {
            var d = PSDBytes()
            for (i, on) in [b.red, b.green, b.blue, b.black ?? true].enumerated() where !on { d.u32(UInt32(i)) }
            out.append(PSDFile.Block(key: "brst", data: d.data))
        }
        return out
    }

    /// A record's Advanced Blending; nil when it has none of the blocks (or only defaults).
    static func read(_ rec: PSDLayerRecord) -> AdvancedBlending? {
        func flag(_ key: String) -> Bool? { rec.block(key).flatMap { $0.first }.map { $0 != 0 } }
        var b = AdvancedBlending()
        if let k = rec.block("knko")?.first { b.knockout = k == 0 ? .none : k == 1 ? .shallow : .deep }
        if let v = flag("infx") { b.blendInteriorAsGroup = v }
        if let v = flag("clbl") { b.blendClippedAsGroup = v }
        if let v = flag("tsly") { b.transparencyShapesLayer = v }
        if let v = flag("lmgm") { b.layerMaskHidesEffects = v }
        if let v = flag("vmgm") { b.vectorMaskHidesEffects = v }
        if let d = rec.block("brst") {
            var c = PSDCursor(d)
            while c.remaining >= 4, let ch = try? c.u32() {
                switch ch {
                case 0: b.red = false
                case 1: b.green = false
                case 2: b.blue = false
                case 3: b.black = false
                default: break
                }
            }
        }
        return b.isDefault ? nil : b
    }

    // MARK: Blend If

    /// The blending ranges data (without its length) for Blend If; everything blends when nil.
    /// `gray`: a Grayscale file's, the composite and its one channel.
    static func ranges(_ b: BlendIf?, gray: Bool = false, ink: Bool = false) -> Data {
        var d = PSDBytes()
        func put(_ r: BlendIfRange) {
            func byte(_ v: Double) -> UInt8 { UInt8(min(max(v, 0), 255).rounded()) }
            d.bytes([byte(r.blackLow), byte(r.blackHigh), byte(r.whiteLow), byte(r.whiteHigh)])
        }
        let b = b ?? BlendIf()
        for ch in gray ? [.gray, .red] : ink ? BlendIfChannel.inkCases : BlendIfChannel.allCases {          // grey (composite), red, green, blue
            put(b[ch].this); put(b[ch].underlying)
        }
        return d.data
    }

    /// Blend If from a record's blending ranges; nil when everything blends.
    static func blendIf(_ d: Data?, gray: Bool = false, ink: Bool = false) -> BlendIf? {
        guard let d, d.count >= 8 else { return nil }
        var c = PSDCursor(d)
        func range() -> BlendIfRange? {
            guard c.remaining >= 4, let a = try? c.u8(), let b = try? c.u8(), let w0 = try? c.u8(), let w1 = try? c.u8() else { return nil }
            return BlendIfRange(Double(a), Double(max(a, b)), Double(min(w0, w1)), Double(w1))
        }
        var out = BlendIf()
        for ch in ink ? BlendIfChannel.inkCases : BlendIfChannel.allCases {
            guard let t = range(), let u = range() else { break }
            out[ch].this = t; out[ch].underlying = u
        }
        if gray {                                    // one channel: whichever of the two has the range
            var one = BlendIf()
            one.gray = out.gray.isDefault ? out.red : out.gray
            out = one
        }
        return out.isDefault ? nil : out
    }
}
