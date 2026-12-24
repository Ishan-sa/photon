import CoreGraphics
import Foundation

// Artboards in PSD files: Photoshop stores an artboard as a layer group whose record carries an
// 'artb' block (older files 'artd' / 'abdd'): a descriptor with the artboard's rectangle, its
// preset name and its background (type 1 white, 2 black, 3 transparent, 4 other + colour).

enum PSDArtboard {
    static let keys = ["artb", "artd", "abdd"]

    /// The 'artb' block for an artboard.
    static func block(_ a: Artboard) -> PSDFile.Block {
        let r = a.rect
        let rect = PSDDescriptor("classFloatRect", [("Top ", .double(Double(r.minY))), ("Left", .double(Double(r.minX))),
                                                    ("Btom", .double(Double(r.maxY))), ("Rght", .double(Double(r.maxX)))])
        let c = a.background == .other ? a.color : (a.background == .black ? .black : .white)
        let clr = PSDEffects.colorDescriptor(c)
        let d = PSDDescriptor("artboard", [("artboardRect", .object(rect)), ("guideIndeces", .list([])),
                                           ("artboardPresetName", .text(a.presetName ?? "")), ("Clr ", .object(clr)),
                                           ("artboardBackgroundType", .long(a.background.psdType))])
        return PSDFile.Block(key: "artb", data: d.blockData)
    }

    /// The artboard a group record describes (nil: an ordinary group).
    static func read(_ rec: PSDLayerRecord) -> Artboard? {
        guard let data = keys.lazy.compactMap({ rec.block($0) }).first,
              let desc = try? PSDDescriptor.read(block: data), let r = desc.object("artboardRect"),
              let t = r.number("Top "), let l = r.number("Left"), let b = r.number("Btom"), let g = r.number("Rght"),
              g > l, b > t else { return nil }
        var a = Artboard(rect: CGRect(x: l, y: t, width: g - l, height: b - t))
        a.background = ArtboardBackgroundKind(psdType: Int(desc.number("artboardBackgroundType") ?? 1))
        if let c = desc.object("Clr ").flatMap(PSDAdjustments.color) {
            a.color = RGB(min(1, max(0, c.r)), min(1, max(0, c.g)), min(1, max(0, c.b)))
        }
        if case .text(let n)? = desc["artboardPresetName"], !n.isEmpty { a.presetName = n }
        return a
    }
}
