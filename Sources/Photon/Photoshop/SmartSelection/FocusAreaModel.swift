import AppKit
import Observation
import PhotonCore

/// How Focus Area's preview shows the selection (Photoshop's View menu; F goes to the next one).
enum FocusAreaView: String, CaseIterable, Identifiable {
    case marchingAnts, overlay, onBlack, onWhite, blackWhite, onLayers, revealLayer
    var id: String { rawValue }

    var label: String {
        switch self {
        case .marchingAnts: "Marching Ants"
        case .overlay: "Overlay"
        case .onBlack: "On Black"
        case .onWhite: "On White"
        case .blackWhite: "Black & White"
        case .onLayers: "On Layers"
        case .revealLayer: "Reveal Layer"
        }
    }

    /// Select and Mask's drawing of the same view; nil: the picture itself.
    var drawn: (mode: SMViewMode, amount: Double)? {
        switch self {
        case .marchingAnts, .revealLayer: nil
        case .overlay: (.overlay, 0.5)
        case .onBlack: (.onBlack, 1)
        case .onWhite: (.onWhite, 1)
        case .blackWhite: (.blackWhite, 1)
        case .onLayers: (.onLayers, 1)
        }
    }

    var next: FocusAreaView {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// One opening of Select ▸ Focus Area…: the picture's measured blur, the dialog's settings, the
/// Add and Subtract strokes, and the live preview.
@MainActor @Observable
final class FocusAreaModel {
    static let previewEdge: CGFloat = 1000
    /// Remembered between openings (the sliders start on Auto each time, as in Photoshop).
    static var lastView = FocusAreaView.onWhite
    static var lastOutput = RefineOutput.selection

    let doc: DocumentModel
    var settings = FocusAreaSettings() { didSet { if settings != oldValue { changed() } } }
    var view = FocusAreaModel.lastView { didSet { Self.lastView = view; draw() } }
    var output = FocusAreaModel.lastOutput { didSet { Self.lastOutput = output } }
    /// The Focus Area Subtract tool instead of the Add tool.
    var subtract = false
    /// Brush diameter, canvas px.
    var brushSize = 60.0
    private(set) var strokes: [FocusAreaStroke] = []
    /// The stroke being drawn.
    private(set) var live: FocusAreaStroke?

    /// What Auto came to (the sliders show it).
    private(set) var resolved = FocusAreaSettings()
    private(set) var ready = false
    private(set) var image: CGImage?
    private(set) var ants: CGPath?
    @ObservationIgnored private(set) var matte: SelectionMatte?
    @ObservationIgnored private var focus: FocusArea?
    @ObservationIgnored private var picture: RGBABitmap?
    @ObservationIgnored private var pictureCI: CIImage?
    @ObservationIgnored private var wanted = 0
    @ObservationIgnored private var working = false

    init(doc: DocumentModel) {
        self.doc = doc
        brushSize = max(8, (max(doc.document.size.width, doc.document.size.height) / 20).rounded())
    }

    func load() async {
        guard focus == nil else { return }
        let src = await doc.selectionSource(sampleAll: true, maxEdge: FocusArea.workEdge)
        let small = await doc.selectionSource(sampleAll: true, maxEdge: Self.previewEdge)
        focus = await Task.detached(priority: .userInitiated) { FocusArea(src) }.value
        picture = small
        pictureCI = RefineEdgeDocument.cgImage(small).map { CIImage(cgImage: $0) }
        changed()
    }

    /// Works the selection out again off the main thread; changes made meanwhile share the next run.
    private func changed() {
        wanted += 1
        guard !working, let focus, let picture else { return }
        working = true
        Task {
            var done = -1
            while done != wanted {
                done = wanted
                let s = settings, st = strokes + (live.map { [$0] } ?? []), W = doc.document.canvas.width
                let (r, m) = await Task.detached(priority: .userInitiated) {
                    let r = focus.resolved(s)
                    var fixed = r
                    fixed.autoRange = false; fixed.autoNoise = false
                    return (r, focus.select(fixed, picture: picture, canvasWidth: W, strokes: st))
                }.value
                resolved = r; matte = m; ready = true
                draw()
            }
            working = false
        }
    }

    /// Waits until the preview shows the latest settings.
    func settle() async {
        for _ in 0..<600 where working || !ready { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func draw() {
        guard let pictureCI, let matte else { return }
        ants = nil
        if let (mode, amount) = view.drawn {
            image = SelectAndMaskModel.compose(source: pictureCI, underlay: nil, matte: matte, view: mode, amount: amount, color: RGB(1, 0, 0))
        } else {
            image = SelectAndMaskModel.context.createCGImage(pictureCI, from: pictureCI.extent)
            guard view == .marchingAnts else { return }
            let p = CGMutablePath()
            for line in DocumentSelection.contours(matte.bitmap, threshold: 128, tolerance: 0.5) where line.count > 1 {
                p.addLines(between: line.map { CGPoint(x: $0.x, y: $0.y) })
                p.closeSubpath()
            }
            ants = p
        }
    }

    // MARK: The Add and Subtract tools (canvas px)

    /// ⌥ swaps the tool for the stroke.
    func stroke(to p: CGPoint, option: Bool = false) {
        if live == nil { live = FocusAreaStroke(points: [], radius: brushSize / 2, subtract: subtract != option) }
        live?.points.append(p)
        changed()
    }

    func endStroke() {
        guard let l = live else { return }
        live = nil
        strokes.append(l)
        changed()
    }

    func undoStroke() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        changed()
    }

    /// [ and ]: Photoshop's steps, bigger for bigger brushes.
    func stepBrush(_ up: Bool) {
        let s = brushSize, step = s < 10 || (s == 10 && !up) ? 1.0 : s < 50 || (s == 50 && !up) ? 5 : s < 100 || (s == 100 && !up) ? 10 : s < 300 || (s == 300 && !up) ? 25 : 50
        brushSize = min(5000, max(1, s + (up ? step : -step)))
    }

    /// ⌥ Reset.
    func reset() {
        strokes = []
        live = nil
        subtract = false
        settings = FocusAreaSettings()
        changed()
    }

    // MARK: OK

    /// Makes the selection at full size and writes the output, as one History step. `then` runs
    /// when it's done (Select and Mask… opens the workspace on it).
    func commit(to output: RefineOutput) async -> Bool {
        guard let focus else { return false }
        let st = SmartSelectionState.shared
        guard st.busy == nil else { return false }
        st.busy = "Focus Area"
        defer { st.busy = nil }
        let d = doc.document, r = doc.renderer, s = settings, strokes = self.strokes
        var o = RefineEdgeSettings()
        o.output = output
        let refine = o
        let (m, px) = await Task.detached(priority: .userInitiated) { () -> (SelectionMatte, RefineEdgeDocument.OutputPixels?) in
            let edge = DocumentSelection.rasterMaxEdge
            let src = RefineEdgeDocument.source(layer: nil, in: d, renderer: r, maxEdge: edge)
            let m = focus.select(s, picture: src, canvasWidth: d.canvas.width, strokes: strokes)
            let px = RefineEdgeDocument.needsPixels(refine) ? RefineEdgeDocument.outputPixels(source: src, matte: m, settings: refine, scale: 1, layer: nil, in: d, renderer: r, maxEdge: edge) : nil
            return (m, px)
        }.value
        guard m.values.contains(where: { $0 > 0.5 }) else {
            DocumentSession.shared.alert = "Focus Area: nothing is in focus at this range. Raise In-Focus Range, or paint the part you want."
            return false
        }
        if let e = doc.applyRefined(m, pixels: px, settings: refine, layer: doc.activeLayerID, label: "Focus Area") {
            DocumentSession.shared.alert = e.localizedDescription
            return false
        }
        return true
    }
}
