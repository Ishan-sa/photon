import PhotonCore
import SwiftUI

/// Photoshop mode's tools, in Photoshop's tool-bar groups with its single-key shortcuts.
/// Pressing a group's key again (or ⇧+key) cycles through that group, as in Photoshop.
/// `phase` says when a tool's behaviour ships; tools from later phases show but are disabled.
enum PSTool: String, CaseIterable, Identifiable, Codable {
    case move, artboard
    case rectMarquee, ellipseMarquee
    /// 1-px selections across the canvas (no key, as in Photoshop): Selection/SingleLineMarquee.swift.
    case singleRowMarquee, singleColumnMarquee
    case lasso, polygonLasso
    /// Edge-snapping lasso (Selection/MagneticLasso.swift, PhotonCore MagneticLasso).
    case magneticLasso
    case objectSelection, quickSelection, magicWand
    case crop
    /// Four corners made square (Crop/PerspectiveCropTool.swift).
    case perspectiveCrop
    /// Photoshop's Slice and Slice Select (C group; Artboards/SliceTools.swift).
    case slice, sliceSelect
    case eyedropper
    /// Up to 10 fixed colour samplers read out in the Info panel (Photoshop/Info/).
    case colorSampler
    /// Measures, and says what's level (Photoshop/Info/RulerTool.swift).
    case ruler
    /// Remarks and numbered markers kept in the document (Photoshop/Info/NoteTools.swift).
    case note, count
    /// Photoshop's Frame tool (Photoshop/Frames/FrameTool.swift).
    case frame
    case spotHealing, healing, remove
    /// Photoshop's Patch, Content-Aware Move and Red Eye (content-aware agent, ContentAware/).
    case patch, contentAwareMove, redEye
    case brush, pencil
    /// Photoshop's Mixer Brush (B group): Paint/MixerBrushTool.swift.
    case mixerBrush
    case cloneStamp
    /// Paints a History state or snapshot back (Photoshop/History/HistoryBrushTool.swift).
    case historyBrush
    case eraser
    /// Photoshop's other erasers (E): Paint/EraserTools.swift.
    case backgroundEraser, magicEraser
    case gradient, paintBucket
    /// Photoshop's Blur / Sharpen / Smudge group (no key): Paint/FocusTools.swift.
    case blur, sharpen, smudge
    /// Photoshop's O group, non-destructive here (Shortcuts/PSDodgeBurnTools.swift).
    case dodge, burn, sponge
    case pen, freeformPen, addAnchor, deleteAnchor, convertPoint
    case type, verticalType
    /// Type that becomes a selection (Type/TypeMaskOverlay.swift).
    case verticalTypeMask, typeMask
    case pathSelection, directSelection
    case rectangle, ellipse, polygon, line
    /// Photoshop 2021+'s Triangle and the Custom Shape tool (track 3, Shapes/CustomShapeTool.swift).
    case triangle, customShape
    case hand, rotateView
    case zoom

    var id: String { rawValue }

    /// The tool-bar column, top to bottom; each inner array is one flyout group.
    static let groups: [[PSTool]] = [
        [.move, .artboard],
        [.rectMarquee, .ellipseMarquee, .singleRowMarquee, .singleColumnMarquee],
        [.lasso, .polygonLasso, .magneticLasso],
        [.objectSelection, .quickSelection, .magicWand],
        [.crop, .perspectiveCrop, .slice, .sliceSelect],
        [.frame],
        [.eyedropper, .colorSampler, .ruler, .note, .count],
        [.spotHealing, .healing, .patch, .contentAwareMove, .redEye, .remove],
        [.brush, .pencil, .mixerBrush],
        [.cloneStamp],
        [.historyBrush],
        [.eraser, .backgroundEraser, .magicEraser],
        [.gradient, .paintBucket],
        [.blur, .sharpen, .smudge],
        [.dodge, .burn, .sponge],
        [.pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint],
        [.type, .verticalType, .verticalTypeMask, .typeMask],
        [.pathSelection, .directSelection],
        [.rectangle, .ellipse, .triangle, .polygon, .line, .customShape],
        [.hand, .rotateView],
        [.zoom],
    ]

    /// The T group: tools that edit type on the canvas.
    var isType: Bool { group.first == .type }
    /// New type runs down the page.
    var isVerticalType: Bool { self == .verticalType || self == .verticalTypeMask }
    /// Typing makes a selection, not a layer.
    var isTypeMask: Bool { self == .typeMask || self == .verticalTypeMask }

    var group: [PSTool] { Self.groups.first { $0.contains(self) } ?? [self] }

    var label: String {
        switch self {
        case .move: "Move Tool"
        case .artboard: "Artboard Tool"
        case .rectMarquee: "Rectangular Marquee Tool"
        case .ellipseMarquee: "Elliptical Marquee Tool"
        case .singleRowMarquee: "Single Row Marquee Tool"
        case .singleColumnMarquee: "Single Column Marquee Tool"
        case .lasso: "Lasso Tool"
        case .polygonLasso: "Polygonal Lasso Tool"
        case .magneticLasso: "Magnetic Lasso Tool"
        case .objectSelection: "Object Selection Tool"
        case .quickSelection: "Quick Selection Tool"
        case .magicWand: "Magic Wand Tool"
        case .crop: "Crop Tool"
        case .perspectiveCrop: "Perspective Crop Tool"
        case .slice: "Slice Tool"
        case .sliceSelect: "Slice Select Tool"
        case .eyedropper: "Eyedropper Tool"
        case .colorSampler: "Color Sampler Tool"
        case .ruler: "Ruler Tool"
        case .note: "Note Tool"
        case .count: "Count Tool"
        case .frame: "Frame Tool"
        case .historyBrush: "History Brush Tool"
        case .spotHealing: "Spot Healing Brush Tool"
        case .healing: "Healing Brush Tool"
        case .remove: "Remove Tool"
        case .patch: "Patch Tool"
        case .contentAwareMove: "Content-Aware Move Tool"
        case .redEye: "Red Eye Tool"
        case .brush: "Brush Tool"
        case .pencil: "Pencil Tool"
        case .mixerBrush: "Mixer Brush Tool"
        case .cloneStamp: "Clone Stamp Tool"
        case .eraser: "Eraser Tool"
        case .backgroundEraser: "Background Eraser Tool"
        case .magicEraser: "Magic Eraser Tool"
        case .gradient: "Gradient Tool"
        case .paintBucket: "Paint Bucket Tool"
        case .blur: "Blur Tool"
        case .sharpen: "Sharpen Tool"
        case .smudge: "Smudge Tool"
        case .dodge: "Dodge Tool"
        case .burn: "Burn Tool"
        case .sponge: "Sponge Tool"
        case .pen: "Pen Tool"
        case .freeformPen: "Freeform Pen Tool"
        case .addAnchor: "Add Anchor Point Tool"
        case .deleteAnchor: "Delete Anchor Point Tool"
        case .convertPoint: "Convert Point Tool"
        case .type: "Horizontal Type Tool"
        case .verticalType: "Vertical Type Tool"
        case .verticalTypeMask: "Vertical Type Mask Tool"
        case .typeMask: "Horizontal Type Mask Tool"
        case .pathSelection: "Path Selection Tool"
        case .directSelection: "Direct Selection Tool"
        case .rectangle: "Rectangle Tool"
        case .ellipse: "Ellipse Tool"
        case .polygon: "Polygon Tool"
        case .line: "Line Tool"
        case .triangle: "Triangle Tool"
        case .customShape: "Custom Shape Tool"
        case .hand: "Hand Tool"
        case .rotateView: "Rotate View Tool"
        case .zoom: "Zoom Tool"
        }
    }

    /// Its letter: Photoshop's (PhotonCore's PSCommandTable) or the user's; nil: none.
    @MainActor var key: Character? { PSKeySettings.shared.map.letter(tool: rawValue) }

    var symbol: String {
        switch self {
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .artboard: "rectangle.on.rectangle"
        case .rectMarquee: "rectangle.dashed"
        case .ellipseMarquee: "circle.dashed"
        case .singleRowMarquee: "rectangle.split.1x2"
        case .singleColumnMarquee: "rectangle.split.2x1"
        case .lasso: "lasso"
        case .polygonLasso: "skew"
        case .magneticLasso: "lasso.and.sparkles"
        case .objectSelection: "square.dashed.inset.filled"
        case .quickSelection: "paintbrush.pointed"
        case .magicWand: "wand.and.stars"
        case .crop: "crop"
        case .perspectiveCrop: "trapezoid.and.line.vertical"
        case .slice: "square.split.diagonal"
        case .sliceSelect: "square.split.diagonal.fill"
        case .eyedropper: "eyedropper"
        case .colorSampler: "eyedropper.halffull"
        case .ruler: "ruler"
        case .note: "note.text"
        case .count: "number"
        case .frame: "xmark.rectangle"
        case .historyBrush: "paintbrush.pointed.fill"
        case .spotHealing: "bandage"
        case .healing: "bandage.fill"
        case .remove: "eraser.line.dashed"
        case .patch: "square.on.square.dashed"
        case .contentAwareMove: "arrow.up.and.down.and.arrow.left.and.right.circle"
        case .redEye: "eye"
        case .brush: "paintbrush"
        case .pencil: "pencil"
        case .mixerBrush: "paintpalette"
        case .cloneStamp: "seal"
        case .eraser: "eraser"
        case .backgroundEraser: "eraser.line.dashed.fill"
        case .magicEraser: "eraser.fill"
        case .gradient: "square.bottomhalf.filled"
        case .paintBucket: "drop"
        case .blur: "drop.fill"
        case .sharpen: "triangle"
        case .smudge: "hand.point.up.left"
        case .dodge: "sun.max.circle"
        case .burn: "flame"
        case .sponge: "drop.halffull"
        case .pen: "pencil.tip"
        case .freeformPen: "scribble"
        case .addAnchor: "plus.circle"
        case .deleteAnchor: "minus.circle"
        case .convertPoint: "chevron.up"
        case .type: "textformat"
        case .verticalType: "textformat.size"
        case .verticalTypeMask: "text.viewfinder"
        case .typeMask: "textformat.abc.dottedunderline"
        case .pathSelection: "cursorarrow"
        case .directSelection: "cursorarrow.rays"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .polygon: "hexagon"
        case .line: "line.diagonal"
        case .triangle: "triangle"
        case .customShape: "seal"
        case .hand: "hand.raised"
        case .rotateView: "rotate.right"
        case .zoom: "magnifyingglass"
        }
    }

    /// The design's phase that makes this tool work (later ones show disabled until then).
    var phase: Int {
        switch self {
        case .move, .crop, .eyedropper, .spotHealing, .healing, .remove, .brush, .cloneStamp, .eraser,
             .gradient, .hand, .rotateView, .zoom, .objectSelection: 1
        case .rectMarquee, .ellipseMarquee, .lasso, .polygonLasso, .quickSelection, .magicWand,
             .pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint, .pathSelection, .directSelection: 2
        case .artboard, .perspectiveCrop, .slice, .sliceSelect: 3
        case .singleRowMarquee, .singleColumnMarquee, .magneticLasso, .mixerBrush, .blur, .sharpen, .smudge: 3
        case .backgroundEraser, .magicEraser: 3
        case .pencil, .paintBucket, .dodge, .burn, .sponge, .patch, .contentAwareMove, .redEye, .historyBrush, .colorSampler, .ruler, .note, .count, .frame, .type, .verticalType, .verticalTypeMask, .typeMask, .rectangle, .ellipse, .polygon, .line, .triangle, .customShape: 3
        }
    }

    /// Phases shipped so far; raise as each phase lands.
    static var shippedPhase = 3
    var isAvailable: Bool { phase <= Self.shippedPhase }
}
