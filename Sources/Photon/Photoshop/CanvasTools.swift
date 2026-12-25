import AppKit
import PhotonCore
import SwiftUI

/// Maps between canvas pixels (top-left origin) and the canvas view's points (top-left origin).
/// The canvas view (chrome agent) builds it from zoom, pan and view rotation every layout.
struct CanvasMapping: Equatable {
    /// View points per canvas pixel.
    var scale: CGFloat = 1
    /// View point where the canvas centre is drawn.
    var center: CGPoint = .zero
    /// View rotation, radians (display only).
    var rotation: CGFloat = 0
    var canvasSize: CGSize = .zero
    /// View ▸ Flip Horizontal: the turned canvas seen in a mirror (display only).
    var flipped = false

    func toView(_ p: CGPoint) -> CGPoint {
        let d = Self.turned(CGPoint(x: (p.x - canvasSize.width / 2) * scale, y: (p.y - canvasSize.height / 2) * scale), rotation, flipped)
        return CGPoint(x: center.x + d.x, y: center.y + d.y)
    }

    func toCanvas(_ v: CGPoint) -> CGPoint {
        let dx = (v.x - center.x) * (flipped ? -1 : 1), dy = v.y - center.y
        let c = cos(-rotation), s = sin(-rotation)
        let rx = dx * c - dy * s, ry = dx * s + dy * c
        return CGPoint(x: rx / scale + canvasSize.width / 2, y: ry / scale + canvasSize.height / 2)
    }

    /// A distance on the canvas as it lies on screen: turned, then mirrored.
    static func turned(_ d: CGPoint, _ rotation: CGFloat, _ flipped: Bool) -> CGPoint {
        let c = cos(rotation), s = sin(rotation)
        return CGPoint(x: (d.x * c - d.y * s) * (flipped ? -1 : 1), y: d.x * s + d.y * c)
    }

    /// The same as a transform (nothing moved or scaled).
    var turn: CGAffineTransform { CGAffineTransform(rotationAngle: rotation).concatenating(CGAffineTransform(scaleX: flipped ? -1 : 1, y: 1)) }
}

extension View {
    /// A picture the size the canvas has on screen, put where the canvas is.
    func onCanvas(_ m: CanvasMapping) -> some View {
        rotationEffect(.radians(m.rotation)).scaleEffect(x: m.flipped ? -1 : 1, y: 1).position(m.center)
    }
}

/// A pointer event on the document canvas.
struct CanvasEvent {
    /// Canvas px, top-left origin.
    var point: CGPoint
    /// View points, top-left origin (for screen-space thresholds and handles).
    var viewPoint: CGPoint
    var modifiers: NSEvent.ModifierFlags
    var clickCount: Int = 1
    var pressure: Double = 1
    /// The rest of what a pen tells (tilt, rotation, wheel); a mouse holds it upright.
    var hold = PenPoint()
    /// The pen as the brush engine takes it.
    var pen: PenPoint { var p = hold; p.pressure = pressure; return p }
}

/// What a tool does with the pointer on the canvas. One instance per tool kind, owned by the
/// feature that implements the tool. The canvas view routes events to `CanvasTools.handler`.
@MainActor protocol CanvasToolHandler: AnyObject {
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession)
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession)
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession)
    /// Pointer moved without a button (brush outline, hover highlights).
    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession)
    /// Return / Enter and Escape while this tool is active; true if handled.
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool
    /// Drawn above the canvas, in view coordinates (handles, outlines, previews).
    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView?
    var cursor: NSCursor { get }
    /// The cursor for the keys held now and what's under the pointer (Photoshop's cursors and
    /// their ⇧/⌥ badges). The canvas re-asks whenever the keys, the pointer or the tool change.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor
}

/// What a cursor depends on besides the tool.
struct CanvasCursorContext {
    /// The modifier keys held now (Caps Lock included).
    var modifiers: NSEvent.ModifierFlags
    /// Under the pointer: canvas px and view points (nil when the pointer isn't over the canvas).
    var point: CGPoint?
    var viewPoint: CGPoint?
    var mapping = CanvasMapping()

    var keys: PSCursorKeys { PSCursors.keys(modifiers) }
    /// Caps Lock: Photoshop's precise cursor.
    var precise: Bool { modifiers.contains(.capsLock) }

    /// Photoshop's cursor for `tool` in this state (PhotonCore's table), `mode` being the options
    /// bar's selection mode; `tweak` fills in what's under the pointer.
    @MainActor func standard(_ tool: PSTool, mode: SelectionOp = .replace,
                             _ tweak: (inout PSCursorLogic.Input) -> Void = { _ in }) -> NSCursor {
        PSCursors.cursor(spec(tool, mode: mode, tweak))
    }

    func spec(_ tool: PSTool, mode: SelectionOp = .replace, _ tweak: (inout PSCursorLogic.Input) -> Void = { _ in }) -> PSCursorSpec {
        var i = PSCursorLogic.Input(tool: tool.rawValue, keys: keys, mode: mode)
        tweak(&i)
        return PSCursorLogic.spec(i)
    }
}

extension CanvasToolHandler {
    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {}
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool { false }
    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? { nil }
    var cursor: NSCursor { .arrow }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor { cursor }
}

@MainActor enum CanvasTools {
    /// The handler for the session's tool on this document. Free Transform, when active, takes
    /// over whatever the tool. Hand, Zoom and Rotate View are handled by the canvas view itself.
    static func handler(for tool: PSTool, doc: DocumentModel) -> CanvasToolHandler? {
        if doc.transformState.isActive { return TransformToolHandler.shared }
        if PuppetWarpWorkspace.isActive(doc) { return PuppetToolHandler.shared }                // track 3: Edit ▸ Puppet Warp
        if PerspectiveWarpWorkspace.isActive(doc) { return PerspectiveWarpToolHandler.shared }   // Edit ▸ Perspective Warp
        if BlurGalleryWorkspace.isActive(doc) { return tool == .hand || tool == .zoom ? nil : BlurGalleryToolHandler.shared }   // Filter ▸ Blur Gallery
        if ContentAwareScaleMode.isActive(doc) { return ContentAwareScaleHandler.shared }    // content-aware agent: ⌥⇧⌘C
        if let m = SkyReplacementDialog.current, m.doc === doc { return tool == .hand || tool == .zoom ? nil : SkyToolHandler.shared }   // Edit ▸ Sky Replacement
        if let m = ReplaceColorDialog.current, m.doc === doc { return tool == .hand || tool == .zoom ? nil : ReplaceColorToolHandler.shared }   // its eyedroppers
        if HueRangePicker.shared.isActive(doc) { return tool == .hand || tool == .zoom ? nil : HueRangeToolHandler.shared }   // Hue/Saturation's eyedroppers
        if doc.maskToolState.pickingColorRange { return MaskPaintToolHandler.shared }   // Color Range's pick
        switch tool {
        case .move: return MoveToolHandler.shared
        case .crop: return PSCropToolHandler.shared
        case .perspectiveCrop: return PerspectiveCropToolHandler.shared
        // Brush/Pencil/Eraser/Gradient decide per target: paint layer pixels, or a mask (painting agent)
        case .brush, .pencil, .eraser, .gradient: return PaintToolHandler.shared
        case .paintBucket: return PaintBucketToolHandler.shared
        case .backgroundEraser: return BackgroundEraserToolHandler.shared     // Paint/EraserTools.swift
        case .magicEraser: return MagicEraserToolHandler.shared
        case .dodge, .burn, .sponge: return DodgeBurnToolHandler.shared        // shortcuts agent
        case .blur, .sharpen, .smudge, .mixerBrush: return PixelBrushToolHandler.shared   // Paint/PixelBrushTools.swift
        case .type, .verticalType, .typeMask, .verticalTypeMask: return TypeToolHandler.shared
        case .rectangle, .ellipse, .polygon, .line, .triangle, .customShape: return ShapeToolHandler.shared
        case .objectSelection: return ObjectSelectToolHandler.shared
        case .spotHealing, .healing, .remove, .cloneStamp: return RetouchToolHandler.shared
        case .patch, .contentAwareMove, .redEye: return ContentAwareToolHandler.shared      // content-aware agent
        case .eyedropper: return EyedropperToolHandler.shared
        case .rectMarquee, .ellipseMarquee: return MarqueeToolHandler.shared
        case .singleRowMarquee, .singleColumnMarquee: return SingleLineMarqueeHandler.shared
        case .lasso, .polygonLasso: return LassoToolHandler.shared
        case .magneticLasso: return MagneticLassoToolHandler.shared
        case .magicWand: return MagicWandToolHandler.shared
        case .quickSelection: return QuickSelectionToolHandler.shared
        case .pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint: return PenToolHandler.shared
        case .pathSelection, .directSelection: return PathSelectionToolHandler.shared
        case .historyBrush: return HistoryBrushToolHandler.shared                  // history agent
        case .colorSampler: return ColorSamplerToolHandler.shared                  // info agent
        case .ruler: return RulerToolHandler.shared                                // Info/RulerTool.swift
        case .note: return NoteToolHandler.shared                                  // Info/NoteTools.swift
        case .count: return CountToolHandler.shared
        case .frame: return FrameToolHandler.shared                                // Frames/FrameTool.swift
        case .artboard: return ArtboardToolHandler.shared                          // artboards & slice (Artboards/)
        case .slice, .sliceSelect: return SliceToolHandler.shared
        default: return nil
        }
    }
}
