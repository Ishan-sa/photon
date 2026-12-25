import Foundation

/// The Layers panel's filter bar: which layers are listed. Only the list changes, never the picture.
public enum LayerFilter: Equatable, Sendable {
    /// The filter's own layer kinds: fill layers count as adjustments, artboards and groups as neither.
    public enum Kind: String, CaseIterable, Sendable {
        case pixel, adjustment, type, shape, smartObject
        public func matches(_ l: DocLayer) -> Bool {
            switch (self, l.content) {
            case (.pixel, .paint), (.adjustment, .adjustment), (.adjustment, .fill), (.type, .text), (.shape, .shape), (.smartObject, .image): true
            default: false
            }
        }
    }

    public enum Attribute: String, CaseIterable, Sendable {
        case visible, locked, empty, linked, clipped, layerMask, vectorMask, layerEffects, advancedBlending
        public var label: String {
            switch self {
            case .visible: "Visible"
            case .locked: "Locked"
            case .empty: "Empty"
            case .linked: "Linked"
            case .clipped: "Clipped"
            case .layerMask: "Layer Mask"
            case .vectorMask: "Vector Mask"
            case .layerEffects: "Layer Effects"
            case .advancedBlending: "Advanced Blending"
            }
        }
    }

    public enum SmartObject: String, CaseIterable, Sendable {
        case upToDate, outOfDate, missing, embedded
        public var label: String {
            switch self {
            case .upToDate: "Up-To-Date Linked"
            case .outOfDate: "Out-Of-Date Linked"
            case .missing: "Missing Linked"
            case .embedded: "Embedded"
            }
        }
        init(_ s: LinkedAssets.State) {
            switch s {
            case .linked: self = .upToDate
            case .modified: self = .outOfDate
            case .missing: self = .missing
            case .embedded: self = .embedded
            }
        }
    }

    /// Any of these kinds; none = every layer.
    case kind(Set<Kind>)
    /// The name contains this, whatever its case and accents; empty = every layer.
    case name(String)
    case effect(LayerStyleKind)
    case mode(BlendMode)
    /// `not`: the layers without it ("is not").
    case attribute(Attribute, not: Bool = false)
    case color(LayerColorLabel)
    case smartObject(SmartObject)
    /// Select ▸ Isolate Layers: the ones that were selected.
    case selected(Set<UUID>)
    case artboard(UUID)

    /// The bar's menu, in its order.
    public enum Family: String, CaseIterable, Sendable {
        case kind = "Kind", name = "Name", effect = "Effect", mode = "Mode", attribute = "Attribute", color = "Color", smartObject = "Smart Object"
        case selected = "Selected", artboard = "Artboard"
    }
    public var family: Family {
        switch self {
        case .kind: .kind
        case .name: .name
        case .effect: .effect
        case .mode: .mode
        case .attribute: .attribute
        case .color: .color
        case .smartObject: .smartObject
        case .selected: .selected
        case .artboard: .artboard
        }
    }

    /// False when it lists every layer.
    public var narrows: Bool {
        switch self {
        case .kind(let k): !k.isEmpty
        case .name(let n): !n.trimmingCharacters(in: .whitespaces).isEmpty
        default: true
        }
    }

    /// Whether the filter itself picks `l`. The panel shows the groups it sits in too.
    public func matches(_ l: DocLayer, in doc: PhotonDocument, package: DocumentPackage) -> Bool {
        switch self {
        case .kind(let k): return k.isEmpty || k.contains { $0.matches(l) }
        case .name(let n):
            let n = n.trimmingCharacters(in: .whitespaces)
            return n.isEmpty || l.name.range(of: n, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        case .effect(let k): return l.styles.contains { $0.kind == k }
        case .mode(let m):
            if case .group(let g) = l.content, g.passThrough { return false }
            return l.blend == m
        case .attribute(let a, let not): return Self.has(a, l) != not
        case .color(let c): return l.colorLabel == c
        case .smartObject(let s):
            guard case .image(let i) = l.content else { return false }
            return SmartObject(LinkedAssets.state(i, package: package)) == s
        case .selected(let ids): return ids.contains(l.id)
        case .artboard(let id): return l.id == id || doc.layer(id)?.children.contains { Self.holds($0, l.id) } == true
        }
    }

    private static func holds(_ l: DocLayer, _ id: UUID) -> Bool { l.id == id || l.children.contains { holds($0, id) } }

    static func has(_ a: Attribute, _ l: DocLayer) -> Bool {
        switch a {
        case .visible: return l.visible
        case .locked: return l.locks.any || l.isBackground
        case .empty:
            switch l.content {
            case .paint(let p): return p.bitmapAssetID == nil && p.strokes.isEmpty && p.fills.isEmpty
            case .group(let g): return g.children.isEmpty
            case .text(let t): return t.plainText.isEmpty
            case .shape(let s): return s.path.isEmpty
            default: return false
            }
        case .linked: return l.link != nil
        case .clipped: return l.clipped
        case .layerMask: return l.mask != nil
        case .vectorMask: return l.vectorMask != nil
        case .layerEffects: return !l.styles.isEmpty
        case .advancedBlending: return l.advancedBlending != nil || l.blendIf != nil
        }
    }

    /// Every layer it picks, top first.
    public func layers(in doc: PhotonDocument, package: DocumentPackage) -> [DocLayer] {
        doc.allLayers.filter { matches($0, in: doc, package: package) }
    }

    /// From words such as "kind:type,shape", "name:sky", "effect:dropShadow", "mode:multiply",
    /// "attribute:locked", "attribute:not:visible", "color:red" or "smart:missing".
    public init?(_ s: String) {
        let p = s.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.count == 2, !p[1].isEmpty else { return nil }
        func plain(_ s: some StringProtocol) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        func one<T: RawRepresentable & CaseIterable>(_ w: String) -> T? where T.RawValue == String { T.allCases.first { plain($0.rawValue) == plain(w) } }
        switch p[0].lowercased() {
        case "kind":
            let words = p[1].split(separator: ","), kinds: [Kind] = words.compactMap { one(String($0)) }
            guard kinds.count == words.count else { return nil }
            self = .kind(Set(kinds))
        case "name": self = .name(p[1])
        case "effect": guard let k: LayerStyleKind = one(p[1]) else { return nil }; self = .effect(k)
        case "mode", "blend": guard let m = BlendMode.parse(p[1]) else { return nil }; self = .mode(m)
        case "attribute":
            let not = p[1].lowercased().hasPrefix("not:")
            guard let a: Attribute = one(not ? String(p[1].dropFirst(4)) : p[1]) else { return nil }
            self = .attribute(a, not: not)
        case "color", "colour": guard let c: LayerColorLabel = one(p[1]) else { return nil }; self = .color(c)
        case "smart": guard let k: SmartObject = one(p[1]) else { return nil }; self = .smartObject(k)
        default: return nil
        }
    }

    public static let help = "kind:pixel|adjustment|type|shape|smartObject (several: a comma between), name:<text>, effect:<style>, mode:<blend>, attribute:[not:]visible|locked|empty|linked|clipped|layerMask|vectorMask|layerEffects|advancedBlending, color:<label>, smart:upToDate|outOfDate|missing|embedded"
}
