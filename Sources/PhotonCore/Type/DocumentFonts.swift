import CoreText
import Foundation

// Type ▸ Manage Missing Fonts, Update All Text Layers: the fonts a document's type is set in.

public enum DocumentFonts {
    public struct Use: Equatable, Sendable {
        /// The PostScript name the document has.
        public var font: String
        public var layers: [UUID]
        /// It is on this Mac.
        public var isHere: Bool
    }

    public static func isHere(_ font: String) -> Bool { PSDType.hasFont(font) }

    /// By name, the missing ones first.
    public static func used(in doc: PhotonDocument) -> [Use] {
        var by: [String: [UUID]] = [:]
        for l in doc.allLayers {
            guard case .text(let t) = l.content else { continue }
            for f in Set(t.runs.map(\.font)) { by[f, default: []].append(l.id) }
        }
        return by.map { Use(font: $0.key, layers: $0.value, isHere: isHere($0.key)) }
            .sorted { $0.isHere != $1.isHere ? !$0.isHere : $0.font.localizedStandardCompare($1.font) == .orderedAscending }
    }
    public static func missing(in doc: PhotonDocument) -> [Use] { used(in: doc).filter { !$0.isHere } }

    /// Sets what is in one font in another; how many layers changed.
    @discardableResult public static func replace(_ fonts: [String: String], in doc: inout PhotonDocument) -> Int {
        let ppi = doc.canvas.ppi
        var n = 0
        for l in doc.allLayers {
            guard case .text(let t) = l.content, t.runs.contains(where: { r in fonts[r.font].map { $0 != r.font } ?? false }) else { continue }
            let u = t.styled { r in
                guard let f = fonts[r.font], f != r.font else { return }
                r.font = f
                r.alternate = nil; r.axes = nil                    // another font's glyphs and axes
            }
            doc.update(l.id) { $0.content = .text(u.kept(at: t, ppi: ppi)) }
            n += 1
        }
        return n
    }

    /// Type ▸ Update All Text Layers: type that came with a PSD, shown as Photoshop drew it, is drawn here.
    @discardableResult public static func updateAll(in doc: inout PhotonDocument) -> Int {
        var n = 0
        for l in doc.allLayers {
            guard case .text(var t) = l.content, t.psd != nil else { continue }
            t.psd = nil
            doc.update(l.id) { $0.content = .text(t) }
            n += 1
        }
        return n
    }
}
