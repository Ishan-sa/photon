import CoreGraphics
import Foundation

// Compose mode's canvas context menus (right-click or ⌃-click on the canvas), as plain data:
// which items Photoshop shows for the tool and the state, in its order, with its separators and
// keys. The app fills a `CanvasMenuState` at the click, builds an NSMenu from `CanvasMenuModel.menu`
// and runs each item's id (Photoshop/Chrome/CanvasContextMenu.swift). Items Photon has no command
// for are left out; items Photoshop greys out in a state show disabled.

/// One row of a canvas menu: an item, or a separator (`id` empty).
public struct CanvasMenuItem: Equatable, Sendable, CustomStringConvertible {
    /// The action the app runs ("select.deselect", "transform.skew", "pick.<layer id>"…).
    public var id: String
    public var title: String
    public var enabled: Bool
    public var checked: Bool
    /// Photoshop's key for the command (shown in the menu).
    public var shortcut: PSKeyCombo?

    public init(id: String, title: String, enabled: Bool = true, checked: Bool = false, shortcut: PSKeyCombo? = nil) {
        self.id = id; self.title = title; self.enabled = enabled; self.checked = checked; self.shortcut = shortcut
    }

    public static let separator = CanvasMenuItem(id: "", title: "")
    public var isSeparator: Bool { id.isEmpty }

    /// "Deselect ⌘D", "[✓] Faux Bold", "(disabled) Reselect", "—".
    public var description: String {
        if isSeparator { return "—" }
        return (enabled ? "" : "(disabled) ") + (checked ? "[✓] " : "") + title + (shortcut.map { " " + $0.symbol } ?? "")
    }
}

/// What the canvas shows on a right-click.
public enum CanvasMenu: Equatable, Sendable {
    /// Nothing (Photoshop shows no menu for this tool or state).
    case none
    case items([CanvasMenuItem])
    /// The painting tools: Photoshop's brush preset picker as a popover at the pointer.
    case brushPicker

    public var items: [CanvasMenuItem] {
        if case .items(let i) = self { return i }
        return []
    }
}

/// The state at the click, read by the app.
public struct CanvasMenuState: Sendable {
    /// The active tool, grouped the way Photoshop's menus are.
    public enum Tool: String, Sendable, CaseIterable {
        case move
        /// Marquees, lassos, Object Selection, Magic Wand.
        case selection
        /// Brush, Pencil, Eraser, Clone Stamp, History Brush, healing, Dodge/Burn/Sponge, Quick
        /// Selection: the brush preset picker.
        case painting
        case type
        /// Pen, Freeform Pen and the anchor tools.
        case pen
        /// Path Selection and Direct Selection.
        case pathSelection
        /// Rectangle, Ellipse, Polygon, Line.
        case shape
        case crop
        case perspectiveCrop
        case zoom
        case hand
        case other
    }

    public struct LayerPick: Equatable, Sendable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public struct TypeState: Equatable, Sendable {
        public var fauxBold = false
        public var fauxItalic = false
        public var vertical = false
        public var antiAlias: TextAntiAlias = .sharp
        public var isParagraph = false
        public var canWarpText = true
        public init(fauxBold: Bool = false, fauxItalic: Bool = false, vertical: Bool = false, antiAlias: TextAntiAlias = .sharp,
                    isParagraph: Bool = false, canWarpText: Bool = true) {
            self.fauxBold = fauxBold; self.fauxItalic = fauxItalic; self.vertical = vertical; self.antiAlias = antiAlias
            self.isParagraph = isParagraph; self.canWarpText = canWarpText
        }
    }

    public struct PathState: Equatable, Sendable {
        /// The target path (Work Path, a saved path, a vector mask or a shape's path) has anchors.
        public var hasPath = false
        public var overAnchor = false
        public var overSegment = false
        /// The path is a shape layer's (Free Transform Path transforms the layer).
        public var isShape = false
        /// A pixel layer to fill or stroke on (Fill Path / Stroke Path).
        public var canPaint = true
        /// The path is a vector mask already, or there's no layer for one.
        public var canMakeVectorMask = true
        public var canDelete = true
        public init(hasPath: Bool = false, overAnchor: Bool = false, overSegment: Bool = false, isShape: Bool = false,
                    canPaint: Bool = true, canMakeVectorMask: Bool = true, canDelete: Bool = true) {
            self.hasPath = hasPath; self.overAnchor = overAnchor; self.overSegment = overSegment; self.isShape = isShape
            self.canPaint = canPaint; self.canMakeVectorMask = canMakeVectorMask; self.canDelete = canDelete
        }
    }

    public var tool: Tool
    public var hasDocument = true

    // Free Transform (⌘T, or a handle of Show Transform Controls dragged)
    public var transforming = false
    public var canWarp = false
    public var canContentAwareScale = false
    /// Free Transform is in Warp mode (Split Warp works on the warp); a split line is under the pointer.
    public var warping = false
    public var overWarpSplit = false
    /// Edit ▸ Puppet Warp applies to the active layer.
    public var canPuppetWarp = false
    /// So does Edit ▸ Perspective Warp.
    public var canPerspectiveWarp = false
    /// Move tool, Show Transform Controls on, the pointer inside the selected layers' box.
    public var insideTransformControls = false
    /// Layers Free Transform can work on are selected.
    public var canTransform = false

    /// The Move tool's layer picker: the layers under the pointer, top first.
    public var layersUnderPointer: [LayerPick] = []

    // Selections
    public var hasSelection = false
    public var canReselect = false
    public var hasSavedSelections = false
    /// An active layer to fill, copy or cut from.
    public var hasLayer = false
    public var canLastFilter = false
    public var canSelectAndMask = true
    public var canContentAwareFill = false
    /// Edit ▸ Fade… is available (right after a filter, stroke, fill or adjustment).
    public var canFade = false

    /// The Type tool on a text layer (being edited, or the active layer).
    public var type: TypeState?
    /// The pen, path and shape tools.
    public var path: PathState?
    /// The Crop tool's box is out.
    public var cropActive = false
    /// Perspective Crop has its four corners; its grid shows.
    public var canCommitCrop = false
    public var cropGrid = true

    public init(tool: Tool) { self.tool = tool }
}

public enum CanvasMenuModel {
    /// The menu for a state: Photoshop's, item for item.
    public static func menu(_ s: CanvasMenuState) -> CanvasMenu {
        guard s.hasDocument else { return .none }
        if s.transforming { return .items(transform(s)) }
        switch s.tool {
        case .move:
            if s.insideTransformControls, s.canTransform { return .items(transform(s)) }
            return s.layersUnderPointer.isEmpty ? .none : .items(layerPicker(s.layersUnderPointer))
        case .selection: return .items(selection(s))
        case .painting: return .brushPicker
        case .type: return s.type.map { .items(type($0)) } ?? .none
        case .pen, .pathSelection, .shape:
            guard let p = s.path, p.hasPath else { return .none }
            return .items(path(p, tool: s.tool))
        case .crop: return .items(crop(s))
        case .perspectiveCrop:
            return .items([item("crop.perspective.commit", "Crop", enabled: s.canCommitCrop), item("crop.perspective.cancel", "Cancel", enabled: s.cropActive),
                           sep, item("crop.perspective.grid", "Show Grid", checked: s.cropGrid)])
        case .zoom: return .items(zoom(hand: false))
        case .hand: return .items(zoom(hand: true))
        case .other: return .none
        }
    }

    private static func item(_ id: String, _ title: String, enabled: Bool = true, checked: Bool = false, keyOf: String? = nil) -> CanvasMenuItem {
        CanvasMenuItem(id: id, title: title, enabled: enabled, checked: checked,
                       shortcut: PSKeymap.live.shown(keyOf ?? id).first)
    }
    private static let sep = CanvasMenuItem.separator

    // MARK: Free Transform

    /// Photoshop's Free Transform menu. The Split
    /// Warp items split where the menu was opened; Remove Warp Split takes the split line there.
    static func transform(_ s: CanvasMenuState) -> [CanvasMenuItem] {
        let can = s.transforming || s.canTransform
        let split = can && (s.warping || s.canWarp)
        return [
            item("transform.free", "Free Transform", enabled: can, keyOf: "edit.freeTransform"),
            item("transform.scale", "Scale", enabled: can),
            item("transform.rotate", "Rotate", enabled: can),
            item("transform.skew", "Skew", enabled: can),
            item("transform.distort", "Distort", enabled: can),
            item("transform.perspective", "Perspective", enabled: can),
            item("transform.warp", "Warp", enabled: can && s.canWarp),
            item("transform.splitHorizontal", "Split Warp Horizontally", enabled: split),
            item("transform.splitVertical", "Split Warp Vertically", enabled: split),
            item("transform.splitCrosswise", "Split Warp Crosswise", enabled: split),
            item("transform.removeWarpSplit", "Remove Warp Split", enabled: s.warping && s.overWarpSplit),
            sep,
            item("edit.contentAwareScale", "Content-Aware Scale", enabled: s.canContentAwareScale),
            item("edit.puppetWarp", "Puppet Warp", enabled: s.canPuppetWarp),
            item("edit.perspectiveWarp", "Perspective Warp", enabled: s.canPerspectiveWarp),
            sep,
            item("transform.rotate180", "Rotate 180°", enabled: can),
            item("transform.rotateCW", "Rotate 90° Clockwise", enabled: can),
            item("transform.rotateCCW", "Rotate 90° Counter Clockwise", enabled: can),
            sep,
            item("transform.flipH", "Flip Horizontal", enabled: can),
            item("transform.flipV", "Flip Vertical", enabled: can),
        ]
    }

    // MARK: Move tool

    /// The layers under the pointer; choosing one makes it the active layer.
    static func layerPicker(_ layers: [CanvasMenuState.LayerPick]) -> [CanvasMenuItem] {
        layers.map { CanvasMenuItem(id: "pick." + $0.id, title: $0.name) }
    }

    // MARK: Selection tools

    static func selection(_ s: CanvasMenuState) -> [CanvasMenuItem] {
        if s.hasSelection {
            return [
                item("select.deselect", "Deselect"),
                item("select.inverse", "Select Inverse"),
                item("select.feather", "Feather…"),
                item("select.selectAndMask", "Select and Mask…", enabled: s.canSelectAndMask),
                item("selection.save", "Save Selection…"),
                item("selection.makeWorkPath", "Make Work Path"),
                sep,
                item("layer.viaCopy", "Layer via Copy", enabled: s.hasLayer),
                item("layer.viaCut", "Layer via Cut", enabled: s.hasLayer),
                item("layer.newDialog", "New Layer…"),
                sep,
                item("edit.freeTransform", "Free Transform", enabled: s.canTransform),
                item("select.transformSelection", "Transform Selection"),
                sep,
                item("edit.fill", "Fill…", enabled: s.hasLayer),
                item("selection.stroke", "Stroke…", enabled: s.hasLayer),
                sep,
                item("filter.last", "Last Filter", enabled: s.canLastFilter),
                item("edit.fade", "Fade…", enabled: s.canFade),
                sep,
                item("selection.contentAwareFill", "Content-Aware Fill…", enabled: s.canContentAwareFill),
            ]
        }
        return [
            item("select.all", "Select All"),
            item("select.reselect", "Reselect", enabled: s.canReselect),
            sep,
            item("selection.colorRange", "Color Range…"),
            item("selection.load", "Load Selection…", enabled: s.hasSavedSelections),
            sep,
            item("layer.newDialog", "New Layer…"),
            sep,
            item("edit.fill", "Fill…", enabled: s.hasLayer),
            sep,
            item("filter.last", "Last Filter", enabled: s.canLastFilter),
            item("edit.fade", "Fade…", enabled: s.canFade),
        ]
    }

    // MARK: Type

    static let antiAliasTitles: [(TextAntiAlias, String)] = [(.none, "None"), (.sharp, "Sharp"), (.crisp, "Crisp"), (.strong, "Strong"), (.smooth, "Smooth")]

    static func type(_ t: CanvasMenuState.TypeState) -> [CanvasMenuItem] {
        var out = [
            item("type.fauxBold", "Faux Bold", checked: t.fauxBold),
            item("type.fauxItalic", "Faux Italic", checked: t.fauxItalic),
            sep,
            item("type.rasterize", "Rasterize Type"),
            item("type.workPath", "Create Work Path"),
            item("type.convertToShape", "Convert to Shape"),
            sep,
            item("type.horizontal", "Horizontal", checked: !t.vertical),
            item("type.vertical", "Vertical", checked: t.vertical),
            sep,
        ]
        out += antiAliasTitles.map { aa, title in item("type.aa." + aa.rawValue, title, checked: t.antiAlias == aa) }
        out += [
            sep,
            item("type.toggleParagraph", t.isParagraph ? "Convert to Point Text" : "Convert to Paragraph Text"),
            sep,
            item("type.warp", "Warp Text…", enabled: t.canWarpText),
        ]
        return out
    }

    // MARK: Paths

    static func path(_ p: CanvasMenuState.PathState, tool: CanvasMenuState.Tool) -> [CanvasMenuItem] {
        var out: [CanvasMenuItem] = []
        if tool != .shape {
            if p.overAnchor { out.append(item("path.deleteAnchor", "Delete Anchor Point")) }
            if p.overSegment { out.append(item("path.addAnchor", "Add Anchor Point")) }
            if !out.isEmpty { out.append(sep) }
        }
        out += [
            item("path.delete", "Delete Path", enabled: p.canDelete),
            sep,
            item("path.makeSelection", "Make Selection"),
            item("path.fill", "Fill Path", enabled: p.canPaint),
            item("path.stroke", "Stroke Path", enabled: p.canPaint),
            sep,
            item("path.vectorMask", "Create Vector Mask", enabled: p.canMakeVectorMask),
            sep,
            item("path.freeTransform", "Free Transform Path", enabled: p.isShape, keyOf: "edit.freeTransform"),
        ]
        return out
    }

    // MARK: Crop

    /// Photoshop's ratio presets (width : height); "Original Ratio" is the canvas's.
    public static let cropRatios: [(id: String, title: String, ratio: Double?)] = [
        ("crop.ratio.original", "Original Ratio", nil),
        ("crop.ratio.1x1", "1 : 1 (Square)", 1),
        ("crop.ratio.4x5", "4 : 5 (8 : 10)", 4.0 / 5),
        ("crop.ratio.5x7", "5 : 7", 5.0 / 7),
        ("crop.ratio.2x3", "2 : 3 (4 : 6)", 2.0 / 3),
        ("crop.ratio.16x9", "16 : 9", 16.0 / 9),
    ]

    static func crop(_ s: CanvasMenuState) -> [CanvasMenuItem] {
        cropRatios.map { item($0.id, $0.title) } + [sep, item("crop.reset", "Reset", enabled: s.cropActive)]
    }

    /// The largest box of `ratio` (w : h) centred in `rect`. The orientation follows the box's
    /// (a portrait box gets 4 : 5 upright, a landscape one 5 : 4), as Photoshop's presets do.
    public static func fit(ratio: Double, in rect: CGRect) -> CGRect {
        guard ratio > 0, rect.width > 0, rect.height > 0 else { return rect }
        let flip = (rect.height > rect.width && ratio > 1) || (rect.width > rect.height && ratio < 1)
        let r = flip ? 1 / ratio : ratio
        var w = rect.width, h = w / r
        if h > rect.height { h = rect.height; w = h * r }
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    // MARK: Zoom and Hand

    static func zoom(hand: Bool) -> [CanvasMenuItem] {
        var out: [CanvasMenuItem] = []
        if !hand { out += [item("view.zoomIn", "Zoom In"), item("view.zoomOut", "Zoom Out"), sep] }
        out += [item("view.fit", "Fit on Screen"), item("view.actualPixels", "100%"), item("view.200", "200%")]
        return out
    }
}
