import Foundation

/// Dragging effects between layers in the Layers panel, as in Photoshop: the fx icon or the
/// "Effects" row carries all of a layer's effects (they replace the target's), one effect row
/// carries that effect (added to the target's, replacing one of the same kind where a layer can
/// have only one). A plain drag moves them, ⌥-drag copies. Also `doc style … copy-to / move-to`.
public enum StyleTransfer {
    /// The kinds a layer can have more than one of (Photoshop's "+" in the Layer Style dialog).
    public static let repeatable: Set<LayerStyleKind> = [.stroke, .innerShadow, .colorOverlay, .gradientOverlay, .dropShadow]

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case noSuchLayer
        case sameLayer
        case noStyles
        case noSuchEffect(Int)
        case cannotHaveStyles(String)

        public var description: String {
            switch self {
            case .noSuchLayer: "There is no such layer."
            case .sameLayer: "The effects are already on that layer."
            case .noStyles: "The layer has no effects to move or copy."
            case .noSuchEffect(let n): "The layer has no effect #\(n + 1)."
            case .cannotHaveStyles(let name): "“\(name)” can't have layer styles (adjustment layers, the Background and fully locked layers can't, as in Photoshop)."
            }
        }
    }

    /// Photoshop: no styles on adjustment layers, the locked Background or fully locked layers.
    public static func canHaveStyles(_ l: DocLayer) -> Bool {
        if case .adjustment = l.content { return false }
        return !l.isBackground && !l.locks.all
    }

    /// Moves (`copy` false) or copies the effects of `source` onto `target`: all of them when
    /// `index` is nil, else the one at `index`.
    public static func transfer(from source: UUID, to target: UUID, index: Int? = nil, copy: Bool, in doc: inout PhotonDocument) throws {
        guard let s = doc.layer(source), let t = doc.layer(target) else { throw Failure.noSuchLayer }
        guard source != target else { throw Failure.sameLayer }
        guard !s.styles.isEmpty else { throw Failure.noStyles }
        guard canHaveStyles(t) else { throw Failure.cannotHaveStyles(t.name) }
        if let i = index {
            guard s.styles.indices.contains(i) else { throw Failure.noSuchEffect(i) }
            let st = s.styles[i]
            doc.update(target) { l in
                if !repeatable.contains(st.kind), let j = l.styles.firstIndex(where: { $0.kind == st.kind }) {
                    l.styles[j] = st
                } else {
                    l.styles.append(st)
                }
            }
            if !copy { doc.update(source) { $0.styles.remove(at: i) } }
        } else {
            doc.update(target) { $0.styles = s.styles }
            if !copy { doc.update(source) { $0.styles = [] } }
        }
    }

    /// The History step's name.
    public static func label(copy: Bool, one: Bool) -> String {
        copy ? (one ? "Copy Effect" : "Copy Effects") : (one ? "Move Effect" : "Move Effects")
    }
}
