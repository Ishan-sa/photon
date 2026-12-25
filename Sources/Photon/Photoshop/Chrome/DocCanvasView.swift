import AppKit
import CoreImage
import Metal
import PhotonCore
import QuartzCore
import SwiftUI

// The Photoshop-mode canvas: the document composite over a checkerboard, on the pasteboard grey,
// with Photoshop's zoom, pan and view rotation. Renders off the main thread at the view's scale
// (only the visible part when zoomed in), and routes the pointer to the active tool.

/// The screen's backing scale, for 100% = one canvas pixel per screen pixel.
@MainActor enum PSView {
    static var backing: CGFloat {
        get { PSChromeState.shared.backing }
        set { PSChromeState.shared.backing = newValue }
    }
    /// The canvas area's size (the same for every tab), for documents whose tab hasn't been laid out.
    static var lastViewSize: CGSize {
        get { PSChromeState.shared.canvasArea }
        set { PSChromeState.shared.canvasArea = newValue }
    }
}

// MARK: - View math (zoom, pan, rotation), stored per document

extension DocumentModel {
    /// Photoshop's zoom presets (1 = 100%).
    static let zoomSteps: [CGFloat] = [1.0 / 16, 1.0 / 12, 1.0 / 8, 1.0 / 6, 1.0 / 4, 1.0 / 3, 1.0 / 2, 2.0 / 3,
                                       1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 32]
    static let maxZoom: CGFloat = 32

    var canvasSize: CGSize { document.size }

    /// View points per canvas pixel when fitted on screen.
    func fitScale(in view: CGSize? = nil) -> CGFloat {
        let v = view ?? (viewSize.width > 0 ? viewSize : PSView.lastViewSize)
        return ViewTransform.fitScale(canvasSize, in: v, rotation: viewRotation)
    }

    /// The mapping for a view of `view` points (the canvas view builds this every layout).
    func mapping(view: CGSize, backing: CGFloat? = nil) -> CanvasMapping {
        let backing = backing ?? PSView.backing
        let scale = zoom.map { $0 / backing } ?? fitScale(in: view)
        if let m = cropMapping(view: view, scale: scale) { return m }             // the picture turning under the crop box (Crop/)
        let lim = ViewTransform.panLimit(canvasSize, in: view, scale: scale, rotation: viewRotation)
        let p = CGSize(width: min(lim.width, max(-lim.width, pan.width)), height: min(lim.height, max(-lim.height, pan.height)))
        return CanvasMapping(scale: scale, center: CGPoint(x: view.width / 2 + p.width, y: view.height / 2 + p.height),
                             rotation: viewRotation, canvasSize: canvasSize, flipped: viewFlipped)
    }

    var mapping: CanvasMapping { mapping(view: viewSize) }

    /// Zoom as a fraction of 100%, fit included.
    var effectiveZoom: CGFloat { zoom ?? fitScale() * PSView.backing }

    /// Sets the zoom, keeping the canvas point under `anchor` (view points; default the centre) still.
    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        guard canvasSize.width > 0, viewSize.width > 0 else { zoom = z; return }
        let m = mapping
        let a = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let p = m.toCanvas(a)
        let fit = fitScale() * PSView.backing
        let nz = min(Self.maxZoom, max(min(fit, 1) / 4, z))
        let s = nz / PSView.backing
        let q = CanvasMapping.turned(CGPoint(x: (p.x - canvasSize.width / 2) * s, y: (p.y - canvasSize.height / 2) * s), m.rotation, m.flipped)
        zoom = nz
        setPan(CGSize(width: a.x - viewSize.width / 2 - q.x, height: a.y - viewSize.height / 2 - q.y))
    }

    func zoom(by factor: CGFloat, anchor: CGPoint? = nil) { setZoom(effectiveZoom * factor, anchor: anchor) }

    /// ⌘+ / ⌘−: the next Photoshop preset in or out.
    func zoomStep(_ direction: Int, anchor: CGPoint? = nil) {
        let z = effectiveZoom
        let next = direction > 0
            ? Self.zoomSteps.first { $0 > z * 1.01 } ?? Self.maxZoom
            : Self.zoomSteps.last { $0 < z * 0.99 } ?? Self.zoomSteps[0]
        setZoom(next, anchor: anchor)
    }

    /// ⌘0
    func fitOnScreen() { zoom = nil; pan = .zero; cropState.centreView() }
    /// ⌘1
    func actualPixels(anchor: CGPoint? = nil) { setZoom(1, anchor: anchor) }

    /// Stores a pan, clamped so the canvas keeps covering the view where it can.
    func setPan(_ p: CGSize) {
        let scale = zoom.map { $0 / PSView.backing } ?? fitScale()
        if panCropView(p, scale: scale) { return }
        let lim = ViewTransform.panLimit(canvasSize, in: viewSize, scale: scale, rotation: viewRotation)
        pan = CGSize(width: min(lim.width, max(-lim.width, p.width)), height: min(lim.height, max(-lim.height, p.height)))
    }

    func panBy(_ dx: CGFloat, _ dy: CGFloat) {
        let m = mapping
        setPan(CGSize(width: m.center.x - viewSize.width / 2 + dx, height: m.center.y - viewSize.height / 2 + dy))
    }

    /// Turns the view about the window centre (the document isn't rotated).
    func setViewRotation(_ angle: CGFloat) {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi } else if a < -.pi { a += 2 * .pi }
        let m = mapping
        let off = ViewTransform.rotate(CGPoint(x: m.center.x - viewSize.width / 2, y: m.center.y - viewSize.height / 2), viewFlipped ? viewRotation - a : a - viewRotation)
        viewRotation = a
        setPan(CGSize(width: off.x, height: off.y))
    }

    func resetViewRotation() { setViewRotation(0) }

    var viewRotationDegrees: Int { Int((viewRotation * 180 / .pi).rounded()) }

    /// "33.3%" / "100%".
    var zoomLabel: String { Self.zoomLabel(effectiveZoom) }
    static func zoomLabel(_ zoom: CGFloat) -> String {
        let z = zoom * 100
        return z >= 10 ? String(format: "%.0f%%", z) : String(format: "%.1f%%", z)
    }
}

// MARK: - SwiftUI

/// The canvas with the active tool's overlay above it.
struct DocCanvasView: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession

    var body: some View {
        GeometryReader { g in
            let _ = doc.followLive()
            let m = doc.mapping(view: g.size)
            ZStack(alignment: .topLeading) {
                DocCanvasRepresentable(doc: doc, session: session, state: CanvasViewState(
                    revision: doc.revision, zoom: doc.zoom, pan: doc.pan, rotation: doc.viewRotation, flipped: doc.viewFlipped, pattern: doc.patternPreview, crop: doc.cropState.placement,
                    tool: session.tool, spaceHand: session.spaceHand, transforming: doc.transformState.isActive,
                    proof: PSViewOptions.shared.proof(for: doc), tempZoom: PSViewOptions.shared.tempZoom != nil,
                    channels: doc.shownColorChannels, spots: doc.shownSpots, spotTick: doc.liveSpots?.tick ?? 0, light: FloatLooks.shared[doc]))
                ChannelsOverlay(doc: doc, mapping: m)                     // alpha channels (Channels/)
                // \ shows the active layer's mask in red whatever the tool, like Photoshop's rubylith
                if doc.maskToolState.viewMaskOnly { DocMaskViewOverlay(doc: doc, mapping: m) }   // ⌥-click a mask thumbnail: the mask alone
                CalculationsOverlay(doc: doc, mapping: m)                 // the open Calculations dialog's result
                if doc.maskToolState.showOverlay { DocMaskRedOverlay(doc: doc, mapping: m).allowsHitTesting(false) }
                // marching ants / Quick Mask, whatever the tool (View ▸ Extras hides the edges)
                if PSViewOptions.shared.showsSelectionEdges || doc.quickMask { SelectionOverlay(doc: doc, mapping: m).allowsHitTesting(false) }
                if let h = CanvasTools.handler(for: PSCropToolHandler.overlayTool(session.tool, doc: doc), doc: doc), let overlay = h.overlay(doc: doc, session: session, mapping: m) {
                    // Caps Lock (precise cursor) hides the brush outlines: redrawn when it flips
                    overlay.allowsHitTesting(false).id(PSCursorState.shared.capsLock)
                }
                EdgesOverlay(doc: doc, mapping: m)                        // layer edges, the pixel grid (View/)
                PSViewExtrasOverlay(doc: doc, mapping: m)                 // shortcuts agent: grid, guides, rulers
                SmartGuidesOverlay(doc: doc, mapping: m)
                FramesOverlay(doc: doc, session: session, mapping: m)          // empty frames, the one selected (Frames/)
                RemarksOverlay(doc: doc, session: session, mapping: m)         // notes and counts (Info/NoteTools.swift)
                ArtboardSliceOverlay(doc: doc, session: session, mapping: m)   // artboard names, slices (Artboards/)
                if let r = session.brushResizeRing, r.docID == doc.id {
                    Circle().stroke(Color.white, lineWidth: 1.5)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 0.5).padding(1.5))
                        .frame(width: max(4, session.brushSize * m.scale), height: max(4, session.brushSize * m.scale))
                        .position(r.anchor)
                        .allowsHitTesting(false)
                }
            }
        }
        .clipped()
    }
}

/// What the canvas view redraws on (read in the parent's body, so changes reach the NSView).
struct CanvasViewState: Equatable {
    var revision: Int
    var zoom: CGFloat?
    var pan: CGSize
    var rotation: CGFloat
    var flipped = false
    var pattern = false
    /// The crop box the picture moves and turns under (Crop/).
    var crop: PSCropState.Placement? = nil
    var tool: PSTool
    var spaceHand: Bool
    var transforming: Bool
    /// View ▸ Proof Colors / Gamut Warning (nil = off).
    var proof: SoftProofSettings? = nil
    /// ⌘Space / ⌥⌘Space held.
    var tempZoom = false
    /// The colour channels that show (Channels/).
    var channels = ColorChannels.all
    /// The spot channels that show, and an edit under way on them.
    var spots: [NamedSelection] = []
    var spotTick = 0
    /// How a 32-bit document's light is shown (Float32/).
    var light = FloatLook()
}

/// ⌃⌥-drag brush resize in progress (the ring is drawn where it started).
struct PSBrushResize: Equatable {
    var docID: UUID
    var anchor: CGPoint
    var startSize: Double
    var startHardness: Double
}

extension DocumentSession {
    /// The ⌃⌥-drag resize ring (chrome-only state; kept on the session by key so the view can draw it).
    var brushResizeRing: PSBrushResize? {
        get { PSChromeState.shared.brushResize }
        set { PSChromeState.shared.brushResize = newValue }
    }
}

/// Small bits of chrome state that aren't part of the shared session's public shape.
@MainActor @Observable final class PSChromeState {
    static let shared = PSChromeState()
    var brushResize: PSBrushResize?
    /// Screen backing scale of the canvas's window (observed, so zoom labels follow a move between screens).
    var backing: CGFloat = NSScreen.main?.backingScaleFactor ?? 2
    var canvasArea = CGSize(width: 1000, height: 700)
    /// Tool bar flyout open on this group index.
    var flyout: Int?
}

struct DocCanvasRepresentable: NSViewRepresentable {
    let doc: DocumentModel
    let session: DocumentSession
    /// Set for a window that isn't the active one (Arrange/).
    var passive: DocView?
    let state: CanvasViewState

    func makeNSView(context: Context) -> DocCanvasNSView {
        let v = DocCanvasNSView(passive: passive)
        v.attach(doc: doc, session: session)
        return v
    }

    func updateNSView(_ v: DocCanvasNSView, context: Context) {
        v.attach(doc: doc, session: session)
        v.refresh()
    }
}

// MARK: - The AppKit view

final class DocCanvasNSView: NSView, PSCursorClient {
    /// Every live canvas view (debug snapshots, eyedropper).
    static let live = NSHashTable<DocCanvasNSView>.weakObjects()
    /// The canvases of the windows beside the active one: they only show, and a click makes theirs active.
    static let passives = NSHashTable<DocCanvasNSView>.weakObjects()
    static var everyone: [DocCanvasNSView] { live.allObjects + passives.allObjects }
    private let passive: DocView?

    private(set) weak var doc: DocumentModel?
    private weak var session: DocumentSession?

    private let canvasLayer = CALayer()
    private let imageLayer = CALayer()
    /// The brush stroke being painted (Paint/StrokeTiles.swift).
    private let strokeLayer = StrokeTileLayer()
    /// The checkerboard; with artboards it shows inside them only (the rest is pasteboard).
    private let checkerLayer = CALayer()
    private let checkerMask = CAShapeLayer()
    /// Pattern Preview: the canvas again and again round itself (View/PatternTiles.swift).
    private let tiles = PatternTileLayer()
    private var checkerScale: CGFloat = 0
    private(set) var mapping = CanvasMapping()

    // Render state
    private struct RenderKey: Equatable {
        var docID: UUID
        var revision: Int
        var scale: CGFloat
        var rect: CGRect           // canvas px, top-left origin
        var proof: SoftProofSettings? = nil
        var channels = ColorChannels.all
        var spots: [NamedSelection] = []
        var spotTick = 0
        var light = FloatLook()
        var pattern = false
    }
    private var shown: RenderKey?
    private var inFlight: RenderKey?
    /// A render is running or waiting (the perf harness waits for the view to be up to date).
    var isRendering: Bool { inFlight != nil || pending != nil }
    private var pending: (key: RenderKey, job: () -> Void)?
    private(set) var lastFrame: CanvasFrame?
    private let pool = CanvasFramePool()
    private static let queue = DispatchQueue(label: "photon.ps.canvas", qos: .userInteractive)
    static let context: CIContext = {
        if let d = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: d, options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()

    // Pointer state
    private enum Drag {
        case pan(start: CGSize, from: CGPoint)
        case zoom(start: CGFloat, from: CGPoint, scrubbed: Bool)
        case rotate(startView: CGFloat, startPointer: CGFloat)
        case resize(PSBrushResize)
        case guide                       // shortcuts agent: PSViewOptions.guideDrag
        case tool
        /// Bird's Eye View: H held, the whole image while the button is down, back to `zoom` at
        /// the spot the frame was left on.
        case birdsEye(zoom: CGFloat)
    }
    /// Bird's Eye View's frame: the part of the image the view showed before.
    private let birdsEyeFrame: CAShapeLayer = {
        let l = CAShapeLayer()
        l.fillColor = nil
        l.strokeColor = NSColor.white.cgColor
        l.lineWidth = 1
        l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0.9
        l.shadowRadius = 1
        l.shadowOffset = .zero
        l.isHidden = true
        l.zPosition = 10
        return l
    }()
    private var drag: Drag?
    /// ⌘ held with a painting tool at mouse-down: this drag is the Move tool's (Photoshop).
    private var borrowedHandler: CanvasToolHandler?
    /// A drag is on in some canvas (a held tool key released now returns after it).
    static var isDragging: Bool { live.allObjects.contains { $0.drag != nil } }
    private var gestureRotation: CGFloat = 0
    private var gestureRotating = false
    private var tracking: NSTrackingArea?

    init(passive: DocView? = nil) {
        self.passive = passive
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = PSLook.pasteboard.cgColor
        canvasLayer.masksToBounds = true
        canvasLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest           // pixels stay sharp past 100%, as in Photoshop
        imageLayer.minificationFilter = .linear              // it is drawn at the zoom it shows at
        canvasLayer.addSublayer(checkerLayer)
        canvasLayer.addSublayer(imageLayer)
        canvasLayer.addSublayer(strokeLayer)
        layer?.addSublayer(tiles)
        layer?.addSublayer(canvasLayer)
        layer?.addSublayer(birdsEyeFrame)
        if passive != nil { Self.passives.add(self); return }
        Self.live.add(self)
        PSModifierMonitor.register(self)
        registerForDraggedTypes([NSPasteboard.PasteboardType(PresetDrag.type)])        // swatches and gradients (Swatches/PresetPanels.swift)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func attach(doc: DocumentModel, session: DocumentSession) {
        if self.doc !== doc {
            shown = nil; lastFrame = nil; imageLayer.contents = nil; tiles.image = nil; moves = []
            strokeLayer.reset()
            if PaintPreview.shared.docID == doc.id { strokeLayer.touch(PaintPreview.shared.allTiles) }
            // the window was just made active, or stopped being it: its picture goes on showing till this canvas has its own
            if let v = Self.everyone.first(where: { $0 !== self && $0.doc === doc && $0.window != nil && $0.lastFrame != nil }), let f = v.lastFrame, !(v.shown?.pattern ?? false) {
                imageLayer.contents = f.surface; lastFrame = f; shown = v.shown; moves = v.moves
            }
        }
        self.doc = doc
        self.session = session
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBacking()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, Self.speaker === self {
            Self.speaker = nil
            for v in Self.live.allObjects where v !== self && v.window != nil { v.publishSize() }
        }
        updateBacking()
    }

    private func updateBacking() {
        guard let b = window?.backingScaleFactor else { return }
        if PSView.backing != b { PSView.backing = b }
        layer?.contentsScale = b
        canvasLayer.contentsScale = b
        checkerScale = 0
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    /// How often the canvas put itself in place, and how often that changed something other views
    /// watch. AppKit and SwiftUI ask for it in the middle of laying out the window, where that's a
    /// crash waiting to happen (`AfterLayout`), so the second must stay 0 (`--ps-layout-stress`).
    static var placed = 0, changedWhilePlacing = 0

    /// Lays the canvas out for the document's current view and asks for a fresh render if needed.
    func refresh() {
        guard let doc, bounds.width > 0 else { return }
        let before = (doc.viewSize, doc.viewScale, PSView.lastViewSize)
        defer {
            Self.placed += 1
            if before != (doc.viewSize, doc.viewScale, PSView.lastViewSize) { Self.changedWhilePlacing += 1 }
        }
        let m = passive?.mapping(in: bounds.size) ?? doc.mapping(view: bounds.size)
        mapping = m
        publishSize()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = CGSize(width: m.canvasSize.width * m.scale, height: m.canvasSize.height * m.scale)
        canvasLayer.bounds = CGRect(origin: .zero, size: size)
        canvasLayer.position = m.center
        canvasLayer.setAffineTransform(m.turn)
        updateChecker()
        layoutChecker(doc, m)
        tiles.place(m, in: bounds, on: showsPattern, checker: checkerLayer.backgroundColor)
        if let s = shown { placeImage(rect: s.rect) }
        if PaintPreview.shared.docID == doc.id { strokeLayer.place(scale: m.scale) }
        CATransaction.commit()
        requestRender()
        window?.invalidateCursorRects(for: self)
    }

    /// The canvas whose size is the document's `viewSize`. A document shown twice has one size to
    /// store: if both canvases wrote theirs, each would undo the other's for ever.
    private static weak var speaker: DocCanvasNSView?

    var speaks: Bool { Self.speaker === self }

    private func isSpeaker() -> Bool {
        guard let window else { return false }
        if let s = Self.speaker, s !== self, let other = s.window, other !== window, other.isKeyWindow || !window.isKeyWindow { return false }
        Self.speaker = self
        return true
    }

    /// Tells the rest of the app the canvas's size and scale, once the window has finished laying
    /// out. `refresh` runs inside AppKit's layout pass; changing data other views show from there
    /// asks for another pass in the middle of this one, and AppKit stops the app for it.
    private func publishSize() {
        if let passive {
            guard passive.size != bounds.size || (passive.leads && passive.doc.viewScale != mapping.scale) else { return }
            AfterLayout.run(self) { v in if v.bounds.width > 0, v.window != nil { v.passive?.laidOut(v.bounds.size) } }
            return
        }
        guard let doc, doc.viewSize != bounds.size || PSView.lastViewSize != bounds.size || doc.viewScale != mapping.scale else { return }
        AfterLayout.run(self) { v in
            guard let doc = v.doc, v.bounds.width > 0, v.isSpeaker() else { return }
            if doc.viewSize != v.bounds.size { doc.viewSize = v.bounds.size }
            if PSView.lastViewSize != v.bounds.size { PSView.lastViewSize = v.bounds.size }
            let scale = doc.mapping(view: v.bounds.size).scale
            if doc.viewScale != scale { doc.viewScale = scale }
        }
    }

    private func updateChecker() {
        let b = window?.backingScaleFactor ?? PSView.backing
        guard checkerScale != b else { return }
        checkerScale = b
        let n = PSLook.checkSize
        let img = NSImage(size: NSSize(width: n * 2, height: n * 2), flipped: false) { r in
            PSLook.checkLight.setFill(); r.fill()
            PSLook.checkDark.setFill()
            NSRect(x: 0, y: 0, width: n, height: n).fill()
            NSRect(x: n, y: n, width: n, height: n).fill()
            return true
        }
        checkerLayer.backgroundColor = NSColor(patternImage: img).cgColor
        canvasLayer.backgroundColor = PSLook.pasteboard.cgColor
    }

    /// Artboards: the checkerboard only inside them (Photoshop shows the pasteboard around them).
    private func layoutChecker(_ doc: DocumentModel, _ m: CanvasMapping) {
        checkerLayer.frame = canvasLayer.bounds
        let rects = doc.document.artboards.filter(\.visible).compactMap(\.artboardRect)
        if rects.isEmpty {
            checkerLayer.mask = nil
        } else {
            let p = CGMutablePath()
            for r in rects { p.addRect(CGRect(x: r.minX * m.scale, y: r.minY * m.scale, width: r.width * m.scale, height: r.height * m.scale)) }
            checkerMask.frame = checkerLayer.bounds
            checkerMask.path = p
            checkerLayer.mask = checkerMask
        }
    }

    private func placeImage(rect r: CGRect) {
        let s = mapping.scale
        imageLayer.bounds = CGRect(x: 0, y: 0, width: r.width * s, height: r.height * s)
        guard let map = carried else {
            imageLayer.transform = CATransform3DIdentity
            imageLayer.position = CGPoint(x: r.midX * s, y: r.midY * s)
            return
        }
        // the layer's own points, from its middle → old canvas px → new canvas px → points, from where its middle is put
        let c = map.map(CGPoint(x: r.midX, y: r.midY)) ?? CGPoint(x: r.midX, y: r.midY), k = Double(max(s, 1e-9))
        let m = (.scale(k, k) * .translate(-Double(c.x), -Double(c.y)) * map * .translate(Double(r.midX), Double(r.midY)) * .scale(1 / k, 1 / k) as Matrix3).normalized.m
        imageLayer.transform = CATransform3D(m11: m[0], m12: m[3], m13: 0, m14: m[6], m21: m[1], m22: m[4], m23: 0, m24: m[7],
                                             m31: 0, m32: 0, m33: 1, m34: 0, m41: m[2], m42: m[5], m43: 0, m44: 1)
        imageLayer.position = CGPoint(x: c.x * s, y: c.y * s)
    }

    /// The canvas was cropped, turned or resized: until the new picture is drawn, the one on screen
    /// goes where the change puts it, so nothing jumps. `map`: old canvas px → new canvas px.
    private var moves: [(map: Matrix3, revision: Int)] = []
    private var carried: Matrix3? { moves.isEmpty ? nil : moves.reduce(.identity) { $1.map * $0 } }

    /// Where the picture on screen shows the canvas point `p` it was drawn with (view-layer points; for checks).
    func shownAt(_ p: CGPoint) -> CGPoint? {
        guard let r = shown?.rect else { return nil }
        let t = imageLayer.transform, s = mapping.scale, x = (p.x - r.midX) * s, y = (p.y - r.midY) * s
        let w = t.m14 * x + t.m24 * y + t.m44
        guard w > 1e-9 else { return nil }
        return CGPoint(x: imageLayer.position.x + (t.m11 * x + t.m21 * y + t.m41) / w, y: imageLayer.position.y + (t.m12 * x + t.m22 * y + t.m42) / w)
    }

    func canvasMoved(by map: Matrix3) {
        guard let doc, let s = shown, s.docID == doc.id, s.revision != doc.revision else { return }
        moves.append((map, doc.revision))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeImage(rect: s.rect)
        CATransaction.commit()
    }

    // MARK: The stroke being painted

    func strokeChanged(_ tiles: Set<StrokeTileIndex>) {
        guard let doc, PaintPreview.shared.docID == doc.id else { return }
        strokeLayer.place(scale: mapping.scale)
        strokeLayer.touch(tiles)
    }

    func strokeCleared() { strokeLayer.reset() }

    /// The document changed without telling anyone else (`DocumentModel.paintLive`).
    func documentChanged() { requestRender() }

    // MARK: Rendering

    /// The canvas part on screen (canvas px, top-left origin).
    private var visibleCanvasRect: CGRect {
        let corners = [CGPoint.zero, CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: bounds.height),
                       CGPoint(x: bounds.width, y: bounds.height)].map(mapping.toCanvas)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        return r.intersection(CGRect(origin: .zero, size: mapping.canvasSize))
    }

    /// The render scale for the current zoom: screen pixels per canvas pixel, never above 1 (no
    /// full-resolution renders for a fitted view), in quarter-octave steps so a pinch doesn't
    /// re-render on every frame.
    private var wantedScale: CGFloat {
        let b = window?.backingScaleFactor ?? PSView.backing
        let s = mapping.scale * b
        guard s < 1 else { return 1 }
        return min(1, pow(2, (log2(max(s, 1e-4)) * 4).rounded(.up) / 4))
    }

    private var showsPattern: Bool {
        guard let doc else { return false }
        guard let passive, !passive.leads else { return doc.showsPattern }
        return passive.state.pattern && PatternPreview.canShow(doc.document)
    }

    private func requestRender() {
        guard let doc, mapping.canvasSize.width > 0 else { return }
        let canvas = CGRect(origin: .zero, size: mapping.canvasSize), pattern = showsPattern
        // a pattern's tiles are the whole canvas, however far in the view is
        let scale = pattern ? min(wantedScale, (64_000_000 / (canvas.width * canvas.height)).squareRoot()) : wantedScale
        let visible = visibleCanvasRect
        guard pattern || !visible.isEmpty else { return }
        // Whole canvas when it's small enough at this scale; otherwise what's visible plus a margin.
        let px = canvas.width * scale * canvas.height * scale
        let rect: CGRect
        if pattern || px <= 16_000_000 {
            rect = canvas
        } else {
            rect = visible.insetBy(dx: -visible.width * 0.35, dy: -visible.height * 0.35).intersection(canvas).integral
        }
        let proof = PSViewOptions.shared.proof(for: doc), channels = doc.shownColorChannels, spots = doc.shownSpots, live = doc.liveSpots, tick = live?.tick ?? 0, light = FloatLooks.shared[doc]
        if let s = shown, s.docID == doc.id, s.revision == doc.revision, s.scale == scale, s.proof == proof, s.channels == channels, s.spots == spots, s.spotTick == tick, s.light == light, s.pattern == pattern, s.rect.contains(visible) { return }
        if let f = inFlight, f.docID == doc.id, f.revision == doc.revision, f.scale == scale, f.proof == proof, f.channels == channels, f.spots == spots, f.spotTick == tick, f.light == light, f.pattern == pattern, f.rect.contains(visible) { return }
        let key = RenderKey(docID: doc.id, revision: doc.revision, scale: scale, rect: rect, proof: proof, channels: channels, spots: spots, spotTick: tick, light: light, pattern: pattern)
        let edit = live.flatMap { p in p.live.map { ($0, p.ids) } }
        let renderer = doc.renderer, document = doc.shownDocument, space = doc.document.canvas.colorSpace, pool = pool, measure = light.toning == nil ? nil : FloatLooks.measure, measured = HDRToningModel.size
        let job: () -> Void = { [weak self] in
            self?.inFlight = key
            Self.queue.async {
                let document = pattern ? PatternPreview.wrapped(document, renderer: renderer) : document
                let image = Self.render(pool, renderer: renderer, document: document, scale: scale, rect: rect, space: space, proof: proof, channels: channels, spots: spots, live: edit, light: light, measure: measure, measured: measured)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finished(key, image: image) }
                }
            }
        }
        if inFlight == nil { job() } else { pending = (key, job) }
    }

    nonisolated private static func render(_ pool: CanvasFramePool, renderer: DocumentRenderer, document: PhotonDocument, scale: CGFloat,
                                           rect: CGRect, space: DocColorSpace, proof: SoftProofSettings? = nil, channels: ColorChannels = .all,
                                           spots: [NamedSelection] = [], live: (ChannelLive, Set<UUID>)? = nil,
                                           light: FloatLook = FloatLook(), measure: HDRToning.Measure? = nil, measured: CGFloat = 1) -> CanvasFrame? {
        let h = CGFloat(document.canvas.height)
        var full = renderer.render(document, scale: scale)
        if channels != .all { full = DocumentChannels.shown(channels, of: full, in: document).cropped(to: full.extent) }
        full = document.canvas.look(full)                       // a Duotone's inks
        if document.canvas.isFloat || light.toning != nil { full = light.shown(full, document.canvas, measure: measure, size: measured) }
        if let proof { full = SoftProof.apply(full, proof).cropped(to: full.extent) }
        if !spots.isEmpty { full = SpotChannels.over(full, spots, in: space, package: renderer.package, live: live?.0, on: live?.1 ?? []) }
        // whole pixels inside the box: a partly covered edge pixel would show as a light seam
        let raw = CGRect(x: rect.minX * scale, y: (h - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
            .intersection(full.extent)
        let x0 = ceil(raw.minX - 0.01), y0 = ceil(raw.minY - 0.01), x1 = floor(raw.maxX + 0.01), y1 = floor(raw.maxY + 0.01)
        let ci = CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
        // back to canvas px, top-left origin, from the pixel-aligned box (a whole-canvas render
        // covers the whole canvas, so no sliver of checkerboard shows at a rounded edge)
        let whole = rect == CGRect(x: 0, y: 0, width: CGFloat(document.canvas.width), height: h)
        let r = whole ? rect : CGRect(x: ci.minX / scale, y: h - ci.maxY / scale, width: ci.width / scale, height: ci.height / scale)
        return pool.render(full, area: ci, rect: r, deep: document.canvas.bitDepth >= 16, colorSpace: space.screenSpace, context: context)
    }

    private func finished(_ key: RenderKey, image: CanvasFrame?) {
        inFlight = nil
        if let doc, key.docID == doc.id, let f = image {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = f.surface
            tiles.image = key.pattern ? f.surface : nil
            shown = RenderKey(docID: key.docID, revision: key.revision, scale: key.scale, rect: f.rect, proof: key.proof, channels: key.channels, spots: key.spots, spotTick: key.spotTick, light: key.light, pattern: key.pattern)
            lastFrame = f
            moves.removeAll { $0.revision <= key.revision }
            placeImage(rect: f.rect)
            CATransaction.commit()
            if passive == nil { NotificationCenter.default.post(name: .psCanvasShowedRevision, object: nil, userInfo: ["doc": key.docID, "revision": key.revision]) }
        }
        if let p = pending { pending = nil; p.job() } else { requestRender() }
    }

    /// The view as drawn (pasteboard, checkerboard, composite), for harness snapshots: Core
    /// Animation content doesn't show up in `cacheDisplay`.
    func snapshotImage() -> CGImage? {
        let b = window?.backingScaleFactor ?? 2
        let w = Int(bounds.width * b), h = Int(bounds.height * b)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // top-left origin, points
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: b, y: -b)
        ctx.setFillColor(PSLook.pasteboard.cgColor); ctx.fill(bounds)
        let m = mapping
        let size = CGSize(width: m.canvasSize.width * m.scale, height: m.canvasSize.height * m.scale)
        if showsPattern { tiles.draw(in: ctx, m, bounds, lastFrame?.image) }
        ctx.saveGState()
        ctx.translateBy(x: m.center.x, y: m.center.y)
        ctx.concatenate(m.turn)
        ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
        let box = CGRect(origin: .zero, size: size)
        ctx.clip(to: box)
        ctx.saveGState()
        // artboards: the checkerboard only inside them
        if let d = doc, d.document.hasArtboards {
            ctx.clip(to: d.document.artboards.filter(\.visible).compactMap(\.artboardRect)
                .map { CGRect(x: $0.minX * m.scale, y: $0.minY * m.scale, width: $0.width * m.scale, height: $0.height * m.scale) })
        }
        ctx.setFillColor(PSLook.checkLight.cgColor); ctx.fill(box)
        ctx.setFillColor(PSLook.checkDark.cgColor)
        let n = PSLook.checkSize
        var y: CGFloat = 0, row = 0
        while y < size.height {
            var x: CGFloat = row % 2 == 0 ? 0 : n
            while x < size.width { ctx.fill(CGRect(x: x, y: y, width: n, height: n)); x += 2 * n }
            y += n; row += 1
        }
        ctx.restoreGState()
        if let img = lastFrame?.image, let s = shown {
            let r = CGRect(x: s.rect.minX * m.scale, y: s.rect.minY * m.scale, width: s.rect.width * m.scale, height: s.rect.height * m.scale)
            ctx.saveGState()
            if let map = carried {
                // a perspective crop's picture is only near enough here (this is for snapshots; the screen has it exactly)
                let t = map.affine ?? map.tangent(at: CGPoint(x: s.rect.midX, y: s.rect.midY))
                ctx.concatenate(CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx * m.scale, ty: t.ty * m.scale))
            }
            ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
            ctx.restoreGState()
        }
        let p = PaintPreview.shared
        if p.docID == doc?.id, !p.allTiles.isEmpty {
            ctx.saveGState()
            ctx.scaleBy(x: m.scale / p.k, y: m.scale / p.k)
            ctx.setAlpha(p.opacity)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for t in p.allTiles {
                guard let img = p.tile(t) else { continue }
                let r = p.frame(of: t)
                ctx.saveGState()
                ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
                ctx.restoreGState()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }

    // MARK: Pointer

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    private func canvasEvent(_ e: NSEvent) -> CanvasEvent {
        let p = point(e)
        var c = CanvasEvent(point: mapping.toCanvas(p), viewPoint: p, modifiers: e.modifierFlags,
                            clickCount: e.clickCount, pressure: e.type == .leftMouseDragged || e.type == .leftMouseDown ? Double(max(e.pressure, 0.01)) : 1)
        if [.leftMouseDown, .leftMouseDragged].contains(e.type), e.subtype == .tabletPoint {
            // (up is up for macOS, and down is more for the brush engine)
            c.hold = PenPoint(tiltX: Double(e.tilt.x), tiltY: -Double(e.tilt.y), rotation: Double(e.rotation), wheel: (Double(e.tangentialPressure) + 1) / 2)
        }
        return c
    }

    private var handler: CanvasToolHandler? {
        guard let doc, let session else { return nil }
        return CanvasTools.handler(for: session.tool, doc: doc)
    }

    private var navTool: PSTool? {
        if PSViewOptions.shared.tempZoom != nil { return .zoom }        // ⌘Space / ⌥⌘Space held
        guard let session, let doc, !doc.transformState.isActive else { return nil }
        return [.hand, .zoom, .rotateView].contains(session.tool) ? session.tool : nil
    }

    /// Tools that paint along the pointer's path.
    private static let strokeTools: Set<PSTool> = brushTools.union([.historyBrush, .dodge, .burn, .sponge, .blur, .sharpen, .smudge, .mixerBrush])
    private static let brushTools: Set<PSTool> = [.brush, .pencil, .eraser, .backgroundEraser, .spotHealing, .healing, .remove, .cloneStamp]

    override func mouseDown(with e: NSEvent) {
        if let passive { session?.activate(passive); return }
        // ⌃-click is a right-click on the Mac (⌃⌥-drag with a brush resizes it instead)
        if let session, e.modifierFlags.contains(.control), !(Self.brushTools.contains(session.tool) && e.modifierFlags.contains(.option)) {
            rightMouseDown(with: e)
            return
        }
        window?.makeFirstResponder(self)
        PaintingStroke.shared.active = false
        guard let doc, let session else { return }
        session.springNoteUse()                      // a held tool key's tool is in use: it returns on release
        borrowedHandler = nil
        let p = point(e)
        let f = e.modifierFlags
        // rulers and guides (View ▸ Rulers / Guides): drag out a new guide, move one with the Move tool
        if !session.spaceHand, PSViewOptions.shared.tempZoom == nil, !doc.transformState.isActive,
           let g = PSGuideDrag.begin(at: p, doc: doc, tool: session.tool, mapping: mapping) {
            PSViewOptions.shared.guideDrag = g
            drag = .guide
            return
        }
        if session.spaceHand || navTool == .hand {
            if e.clickCount == 2, navTool == .hand { doc.fitOnScreen(); return }
            // the Hand tool lends ⌘ / ⌥ to the Zoom tool (click in / out, drag to scrub)
            if navTool == .hand, !session.spaceHand, f.contains(.command) != f.contains(.option) {
                drag = .zoom(start: doc.effectiveZoom, from: p, scrubbed: false)
                return
            }
            // Photoshop's Bird's Eye View: hold H and press — the whole image, a frame for the
            // view; let go of the button and the view zooms back in where the frame was
            if !session.spaceHand, session.tool == .hand, session.spring.hold?.borrowed == .hand,
               let z = beginBirdsEye(at: p, doc: doc) {
                drag = .birdsEye(zoom: z)
                return
            }
            drag = .pan(start: CGSize(width: mapping.center.x - bounds.width / 2, height: mapping.center.y - bounds.height / 2), from: p)
            NSCursor.closedHand.set()
            return
        }
        if Self.brushTools.contains(session.tool), f.contains([.control, .option]) {
            let r = PSBrushResize(docID: doc.id, anchor: p, startSize: session.brushSize, startHardness: session.brushHardness)
            session.brushResizeRing = r
            drag = .resize(r)
            return
        }
        switch navTool {
        case .zoom:
            drag = .zoom(start: doc.effectiveZoom, from: p, scrubbed: false)
        case .rotateView:
            if e.clickCount == 2 { doc.resetViewRotation(); return }
            let c = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            drag = .rotate(startView: doc.viewRotation, startPointer: atan2(p.y - c.y, p.x - c.x))
        default:
            if Self.commandBorrowsMove(doc: doc, session: session, flags: f) {
                if let why = doc.channelRefusal(.move) { session.alert = why; return }
                borrowedHandler = MoveToolHandler.shared         // ⌘: the Move tool for this drag
                drag = .tool
                doc.canvasDrag = true
                MoveToolHandler.shared.down(toolEvent(e), doc: doc, session: session)
                return
            }
            guard let h = handler else { return }
            if !doc.transformState.isActive, !BlurGalleryWorkspace.isActive(doc), let why = doc.channelRefusal(session.tool) { session.alert = why; return }
            drag = .tool
            doc.canvasDrag = true
            // a brush gets every position the mouse or pen reports, not one per frame
            if Self.strokeTools.contains(session.tool) { NSEvent.isMouseCoalescingEnabled = false }
            h.down(canvasEvent(e), doc: doc, session: session)
            // Preferences ▸ Cursors ▸ Show Only Crosshair While Painting: the crosshair for the stroke
            if PSPreferences.shared.onlyCrosshairWhilePainting {
                PaintingStroke.shared.active = true
                cursorForCurrentState().set()
            }
        }
    }

    // MARK: Bird's Eye View

    /// Zooms out to the whole image and shows the old view's frame at `p`; nil (a plain hand
    /// drag) when the whole image already shows. Returns the zoom to go back to.
    private func beginBirdsEye(at p: CGPoint, doc: DocumentModel) -> CGFloat? {
        let old = mapping.scale, fit = doc.fitScale(in: bounds.size)
        guard old > fit * 1.05 else { return nil }
        let z = doc.effectiveZoom
        doc.fitOnScreen()
        birdsEyeSize = CGSize(width: bounds.width * fit / old, height: bounds.height * fit / old)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        birdsEyeFrame.isHidden = false
        CATransaction.commit()
        moveBirdsEyeFrame(to: p)
        return z
    }
    private var birdsEyeSize: CGSize = .zero

    private func moveBirdsEyeFrame(to p: CGPoint) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        birdsEyeFrame.frame = bounds
        birdsEyeFrame.path = CGPath(rect: CGRect(x: p.x - birdsEyeSize.width / 2, y: p.y - birdsEyeSize.height / 2,
                                                 width: birdsEyeSize.width, height: birdsEyeSize.height), transform: nil)
        CATransaction.commit()
    }

    /// Back to the old zoom, centred on the image point under the frame.
    private func endBirdsEye(at p: CGPoint, zoom z: CGFloat, doc: DocumentModel) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        birdsEyeFrame.isHidden = true
        CATransaction.commit()
        doc.setZoom(z, anchor: p)                                    // the point under the pointer stays put…
        doc.panBy(bounds.width / 2 - p.x, bounds.height / 2 - p.y)   // …then comes to the middle
    }

    /// Bird's Eye View without a mouse (the harness): press at `p` (view points), release at `q`.
    func harnessBirdsEye(from p: CGPoint, to q: CGPoint) -> Bool {
        guard let doc, let z = beginBirdsEye(at: p, doc: doc) else { return false }
        moveBirdsEyeFrame(to: q)
        endBirdsEye(at: q, zoom: z, doc: doc)
        return true
    }

    /// Photoshop's ⌘ for the Move tool, from the painting and retouching tools and the selection
    /// tools (there it moves the selected pixels; not while a lasso or polygon is being drawn).
    static func commandBorrowsMove(doc: DocumentModel, session: DocumentSession, flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.command) && !flags.contains(.control) && !doc.transformState.isActive
            && PSCursorLogic.commandBorrowsMove.contains(session.tool.rawValue)
            && CanvasTools.handler(for: session.tool, doc: doc) !== MoveToolHandler.shared
            && !(session.tool.isSelectionTool && !doc.selectionTool.lasso.isEmpty)
            && MagneticLassoUI.shared.traces[doc.id] == nil                 // nor while a Magnetic Lasso outline is traced
    }

    /// The event for the drag's tool: a borrowed Move tool doesn't see the ⌘ that borrowed it
    /// (⌘ would flip its Auto-Select).
    private func toolEvent(_ e: NSEvent) -> CanvasEvent {
        var c = canvasEvent(e)
        if borrowedHandler != nil { c.modifiers.remove(.command) }
        return c
    }

    /// Right-click (or ⌃-click): Photoshop's context menu for the tool and state. It never
    /// reaches the tool, so nothing paints, moves or deselects.
    override func rightMouseDown(with e: NSEvent) {
        if let passive { session?.activate(passive); return }
        // text being typed keeps the keyboard (the Type menu acts on its selection)
        if let doc, !TypeEditor.shared.isEditing(doc) { window?.makeFirstResponder(self) }
        contextMenu(e)
    }

    override func rightMouseDragged(with e: NSEvent) {}
    override func rightMouseUp(with e: NSEvent) {}

    private func contextMenu(_ e: NSEvent) {
        guard let doc, let session, drag == nil else { return }
        if session.spaceHand || PSViewOptions.shared.tempZoom != nil { return }
        let p = point(e)
        CanvasContextMenu.show(in: self, event: e, doc: doc, session: session, point: mapping.toCanvas(p), viewPoint: p)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let doc, let session, let d = drag else { return }
        let p = point(e)
        InfoPointer.shared.move(doc, to: mapping.toCanvas(p))                    // Info panel
        let before = doc.viewState
        defer { carry(d, from: before, at: p, e.modifierFlags) }
        switch d {
        case .pan(let start, let from):
            doc.setPan(CGSize(width: start.width + p.x - from.x, height: start.height + p.y - from.y))
        case .zoom(let start, let from, let scrubbed):
            guard scrubbed || abs(p.x - from.x) > 3 else { return }
            drag = .zoom(start: start, from: from, scrubbed: true)
            doc.setZoom(start * exp((p.x - from.x) / 150), anchor: from)
        case .rotate(let startView, let startPointer):
            let c = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            // the picture goes round with the pointer, in the mirror too
            var a = startView + (atan2(p.y - c.y, p.x - c.x) - startPointer) * (doc.viewFlipped ? -1 : 1)
            if e.modifierFlags.contains(.shift) { a = (a / (.pi / 12)).rounded() * (.pi / 12) }   // 15° steps
            doc.setViewRotation(a)
        case .resize(let r):
            let scale = max(0.0001, mapping.scale)
            session.brushSize = min(5000, max(1, r.startSize + 2 * (p.x - r.anchor.x) / scale))
            session.brushHardness = min(100, max(0, r.startHardness - (p.y - r.anchor.y) * 0.5))
        case .guide:
            PSSnap.paused = e.modifierFlags.contains(.control)
            PSViewOptions.shared.guideDrag?.move(to: p)
        case .tool:
            PSSnap.paused = e.modifierFlags.contains(.control)                   // ⌃ held: no snapping
            (borrowedHandler ?? handler)?.drag(toolEvent(e), doc: doc, session: session)
        case .birdsEye:
            moveBirdsEyeFrame(to: p)
        }
    }

    /// The other windows go along with the Hand and Zoom tools (Scroll All Windows, Zoom All Windows, or ⇧).
    private func carry(_ d: Drag, from before: DocViewState, at p: CGPoint, _ f: NSEvent.ModifierFlags) {
        guard let session, session.windows.shown.count > 1 else { return }
        switch d {
        case .pan where session.scrollAll || f.contains(.shift): session.carryView(from: before, area: bounds.size)
        case .zoom(_, let from, _) where session.zoomAll || f.contains(.shift): session.carryView(from: before, area: bounds.size, anchor: from)
        default: break
        }
    }

    override func mouseUp(with e: NSEvent) {
        NSEvent.isMouseCoalescingEnabled = true
        doc?.canvasDrag = false
        guard let doc, let session, let d = drag else { return }
        drag = nil
        PaintingStroke.shared.active = false        // the tip is back (Show Only Crosshair While Painting)
        defer {
            borrowedHandler = nil
            PSSnap.paused = false
            PSSnap.hide(doc)
            session.springDragEnded()       // a tool key let go mid-drag: its tool returns now
            updateCursor()                  // the keys may have changed during the drag
        }
        switch d {
        case .pan:
            cursorForCurrentState().set()
        case .zoom(_, let from, let scrubbed):
            if !scrubbed {
                let before = doc.viewState
                doc.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: from)
                carry(d, from: before, at: from, e.modifierFlags)
            }
        case .rotate: break
        case .resize: session.brushResizeRing = nil
        case .guide:
            PSViewOptions.shared.guideDrag?.end(at: point(e), doc: doc, mapping: mapping, viewSize: bounds.size)
            PSViewOptions.shared.guideDrag = nil
        case .tool:
            (borrowedHandler ?? handler)?.up(toolEvent(e), doc: doc, session: session)
        case .birdsEye(let z):
            endBirdsEye(at: point(e), zoom: z, doc: doc)
        }
    }

    override func mouseMoved(with e: NSEvent) {
        if passive != nil { return }
        doc?.canvasDrag = false                 // the button is up, even if its release went to a dialog
        if let doc { InfoPointer.shared.move(doc, to: mapping.toCanvas(point(e))) }   // Info panel
        defer { updateCursor() }            // hover-dependent cursors: inside the selection, handles, guides
        guard let doc, let session, navTool == nil, !session.spaceHand else { return }
        handler?.hover(canvasEvent(e), doc: doc, session: session)
    }

    override func mouseExited(with e: NSEvent) {
        if passive != nil { return }
        InfoPointer.shared.move(nil, to: nil)
        guard let doc, let session else { return }
        handler?.hover(nil, doc: doc, session: session)
    }

    override func scrollWheel(with e: NSEvent) {
        guard let doc else { return }
        let p = point(e)
        let precise = e.hasPreciseScrollingDeltas
        let f = e.modifierFlags
        if let passive {
            let k: CGFloat = precise ? 1 : 12, d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            if f.contains(.option) { passive.setZoom(passive.effectiveZoom * exp(d * (precise ? 0.01 : 0.1)), anchor: p) } else if f.contains(.command) || (f.contains(.shift) && !precise) { passive.panBy(d * k, 0) } else { passive.panBy(e.scrollingDeltaX * k, e.scrollingDeltaY * k) }
            return
        }
        if f.contains(.option) {
            // Photoshop: ⌥-scroll zooms (⌥⇧: in finer steps)
            let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            doc.zoom(by: exp(d * (precise ? 0.01 : 0.1) * (f.contains(.shift) ? 0.25 : 1)), anchor: p)
        } else if f.contains(.command) || (f.contains(.shift) && !precise) {
            // ⌘-scroll (or ⇧ with a wheel) scrolls sideways
            let k: CGFloat = precise ? 1 : 12
            let d = e.scrollingDeltaX == 0 ? e.scrollingDeltaY : e.scrollingDeltaX
            doc.panBy(d * k, 0)
        } else {
            let k: CGFloat = precise ? 1 : 12
            doc.panBy(e.scrollingDeltaX * k, e.scrollingDeltaY * k)
        }
    }

    override func magnify(with e: NSEvent) {
        if let passive { passive.setZoom(passive.effectiveZoom * (1 + e.magnification), anchor: point(e)); return }
        doc?.zoom(by: 1 + e.magnification, anchor: point(e))
    }

    override func rotate(with e: NSEvent) {
        guard passive == nil, let doc else { return }
        // ignore the small twists that come with a pinch until the turn is deliberate
        if e.phase == .began { gestureRotation = 0; gestureRotating = false }
        gestureRotation += CGFloat(e.rotation)
        if !gestureRotating, abs(gestureRotation) > 6 { gestureRotating = true }
        if gestureRotating { doc.setViewRotation(doc.viewRotation - CGFloat(e.rotation) * .pi / 180 * (doc.viewFlipped ? -1 : 1)) }
    }

    // MARK: Cursor

    override func cursorUpdate(with event: NSEvent) { (passive == nil ? cursorForCurrentState() : .arrow).set() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: passive == nil ? cursorForCurrentState() : .arrow)
    }

    /// Harness (--ps-cursor-live): a pointer position (view points) and keys standing in for the
    /// real ones, so the live cursor can be checked without moving the person's mouse.
    static var harnessPointer: CGPoint?
    static var harnessFlags: NSEvent.ModifierFlags?

    /// The keys held now and what's under the pointer.
    func cursorContext(_ flags: NSEvent.ModifierFlags? = nil) -> CanvasCursorContext {
        var vp: CGPoint?
        if let hp = Self.harnessPointer {
            vp = hp
        } else if let w = window {
            let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(p) { vp = p }
        }
        return CanvasCursorContext(modifiers: flags ?? Self.harnessFlags ?? NSEvent.modifierFlags, point: vp.map(mapping.toCanvas), viewPoint: vp, mapping: mapping)
    }

    func cursorForCurrentState(_ flags: NSEvent.ModifierFlags? = nil) -> NSCursor {
        Self.cursor(doc: doc, session: session, context: cursorContext(flags))
    }

    /// Photoshop's cursor for the session's tool in a state: Space and ⌘Space first, then the
    /// view tools, guides under the Move tool, and the tool's own (with its ⇧/⌥ badges).
    static func cursor(doc: DocumentModel?, session: DocumentSession?, context c: CanvasCursorContext) -> NSCursor {
        guard let session, let doc else { return .arrow }
        if session.spaceHand { return .openHand }
        if let t = PSViewOptions.shared.tempZoom {
            return PSCursors.cursor(.zoom(t == .zoomOut ? (doc.effectiveZoom <= DocumentModel.zoomSteps[0] + 1e-6 ? .limit : .zoomOut)
                                                        : (doc.effectiveZoom >= DocumentModel.maxZoom - 1e-6 ? .limit : .zoomIn)))
        }
        let transforming = doc.transformState.isActive
        if !transforming, session.tool == .hand, c.modifiers.contains(.command) != c.modifiers.contains(.option) {
            var z = c                                                    // Hand + ⌘ / ⌥: Zoom in / out
            z.modifiers.remove(.command)
            return z.standard(.zoom) { i in
                i.zoomAtMax = doc.effectiveZoom >= DocumentModel.maxZoom - 1e-6
                i.zoomAtMin = doc.effectiveZoom <= DocumentModel.zoomSteps[0] + 1e-6
            }
        }
        if !transforming, [.hand, .zoom, .rotateView].contains(session.tool) {
            return c.standard(session.tool) { i in
                i.zoomAtMax = doc.effectiveZoom >= DocumentModel.maxZoom - 1e-6
                i.zoomAtMin = doc.effectiveZoom <= DocumentModel.zoomSteps[0] + 1e-6
            }
        }
        // ⌘ with a painting tool: the Move tool's cursor (⌘⌥: its duplicate arrow)
        if commandBorrowsMove(doc: doc, session: session, flags: c.modifiers) {
            var m = c
            m.modifiers.remove(.command)
            return m.standard(.move)
        }
        // an existing guide under the Move tool: drag it
        if !transforming, let v = c.viewPoint, let g = PSGuideDrag.begin(at: v, doc: doc, tool: session.tool, mapping: c.mapping), g.index != nil {
            return g.vertical ? .resizeLeftRight : .resizeUpDown
        }
        guard let own = CanvasTools.handler(for: session.tool, doc: doc)?.cursor(c, doc: doc, session: session) else { return .arrow }
        // painting tools: the brush tip is the pointer (Paint/BrushTipCursor.swift)
        return transforming ? own : BrushTipCursors.replace(own, tool: session.tool, doc: doc, session: session, context: c)
    }

    /// The pointer is over this view (not a panel or popover on top of it) in the key window.
    private var pointerOver: Bool {
        if Self.harnessPointer != nil { return window != nil }
        guard let w = window, w.isKeyWindow, w.isVisible else { return false }
        let lw = w.mouseLocationOutsideOfEventStream
        guard visibleRect.contains(convert(lw, from: nil)) else { return false }
        guard let cv = w.contentView, let frame = cv.superview else { return true }
        guard let hit = cv.hitTest(frame.convert(lw, from: nil)) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }

    private var cursorTracked = false

    /// Re-picks the cursor now (keys, pointer, tool or options changed). The tool's own state is
    /// observed, so a change of tool or of the options bar's mode refreshes it too. While a drag
    /// is on the cursor stays as it began (Photoshop locks the op at mouse-down).
    func updateCursor(_ flags: NSEvent.ModifierFlags? = nil) {
        guard passive == nil, window != nil else { return }
        let c: NSCursor
        if cursorTracked {
            c = cursorForCurrentState(flags)
        } else {
            cursorTracked = true
            c = withObservationTracking { cursorForCurrentState(flags) } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.cursorTracked = false
                    self.updateCursor()
                }
            }
        }
        if c !== lastCursor {                 // the cursor rect only needs redoing when the cursor changed
            lastCursor = c
            window?.invalidateCursorRects(for: self)
        }
        if drag == nil, pointerOver { c.set() }
    }
    private var lastCursor: NSCursor?

    /// ⇧ ⌥ ⌘ ⌃ or Caps Lock went down or up.
    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        if Self.harnessPointer != nil { Self.harnessFlags = flags }
        guard drag == nil else { return }
        // tools that track what's under the pointer (the Pen's hits) see the new keys
        if let doc, let session, navTool == nil, !session.spaceHand, pointerOver, let vp = cursorContext(flags).viewPoint {
            handler?.hover(CanvasEvent(point: mapping.toCanvas(vp), viewPoint: vp, modifiers: flags), doc: doc, session: session)
        }
        updateCursor(flags)
    }

    /// Every canvas re-picks its cursor (Space / ⌘Space released, a mode switched outside the canvas).
    static func refreshCursors() {
        for v in live.allObjects { v.updateCursor() }
    }

    // MARK: Sampling

    /// The composite's colour at a canvas point, as a colour layers keep (the compositor's numbers:
    /// read in the document's profile, at its depth, then back, so it is what the document holds
    /// there, outside sRGB too).
    static func sample(_ doc: DocumentModel, at p: CGPoint) -> RGB? {
        let c = doc.document.canvas
        let x = floor(p.x), y = floor(p.y)
        guard x >= 0, y >= 0, x < CGFloat(c.width), y < CGFloat(c.height) else { return nil }
        if let g = doc.channelGrey(at: p) { return g }
        if c.hasPlanes, doc.shownColorChannels == .all, let s = DocInfo.sample(doc.document, renderer: doc.renderer, at: p, size: 1) {
            // a CMYK document's colour is its inks (a Lab one's its L, a and b), as its depth holds them
            guard s.alpha > 0, let i = s.ink, let inks = c.colorSpace.ink else { return nil }
            let k = c.bitDepth == 16 ? 65535.0 : 255.0
            func v(_ x: Double) -> Double { (x * k).rounded() / k }
            return inks.color(Ink(v(i.c), v(i.m), v(i.y), i.isLab ? i.k : v(i.k)))
        }
        if c.isFloat, doc.shownColorChannels == .all {                               // light, brighter than white too
            guard let s = DocInfo.sample(doc.document, renderer: doc.renderer, at: p), s.alpha > 0, let l = s.light else { return nil }
            return DocumentPixels.compositorColor(light: l, from: c.colorSpace)
        }
        var img = doc.renderer.render(doc.document, scale: 1)
        if doc.shownColorChannels != .all { img = DocumentChannels.shown(doc.shownColorChannels, of: img, in: doc.document) }
        let r = CGRect(x: x, y: CGFloat(c.height) - 1 - y, width: 1, height: 1)
        var px = [UInt16](repeating: 0, count: 4)
        context.render(img.cropped(to: r), toBitmap: &px, rowBytes: 8, bounds: r, format: .RGBA16, colorSpace: c.colorSpace.cgSpace)
        let a = Double(px[3]) / 65535
        guard a > 0 else { return nil }                      // transparent: Photoshop keeps the colour
        let k = c.bitDepth == 16 ? 65535.0 : 255.0           // an 8-bit document's numbers are 8-bit
        func v(_ i: Int) -> Double { (min(1, Double(px[i]) / 65535 / a) * k).rounded() / k }
        return DocumentPixels.compositorColor(RGB(v(0), v(1), v(2)), from: c.colorSpace)
    }
}
