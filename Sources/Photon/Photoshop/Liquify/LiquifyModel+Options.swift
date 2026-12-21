import AppKit
import CoreImage
import PhotonCore

// Liquify's Properties beyond the brush: Face-Aware Liquify and the Face tool's handles, Load Mesh
// Options, Mask Options with a source, Revert Reconstruction, Reset (⌥ Cancel), the brush resize
// drag. Owner: Liquify agent.

/// Show Mesh's Mesh Color and Show Mask's Mask Color (Photoshop's list).
enum LiquifyOverlayColor: String, CaseIterable {
    case red, yellow, green, cyan, blue, magenta, gray
    var label: String { rawValue == "gray" ? "Gray" : rawValue.capitalized }
    var rgb: (Double, Double, Double) {
        switch self {
        case .red: (1, 0, 0)
        case .yellow: (1, 1, 0)
        case .green: (0, 1, 0)
        case .cyan: (0, 1, 1)
        case .blue: (0, 0, 1)
        case .magenta: (1, 0, 1)
        case .gray: (0.75, 0.75, 0.75)
        }
    }
    var cgColor: CGColor { CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 0.85) }
    var nsColor: NSColor { NSColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) }
}

/// Show Backdrop ▸ Mode.
enum LiquifyBackdropMode: String, CaseIterable {
    case inFront, behind, blend
    var label: String {
        switch self {
        case .inFront: "In Front"
        case .behind: "Behind"
        case .blend: "Blend"
        }
    }
}

/// A Face tool handle: dragging along `axis` (document px, unit) raises the slider by 100 per `unit` px.
struct LiquifyFaceHandle: Equatable {
    var face: Int
    var slider: LiquifyFaceSlider
    var eye: LiquifyEye?
    /// Where it's drawn, document px.
    var point: CGPoint
    var axis: CGVector
    var unit: Double
    /// "Eye Size", "Smile"… (the tooltip Photoshop shows on hover).
    var label: String { slider.label }
}

enum LiquifyFaceFeature: Equatable {
    case eye(LiquifyEye), nose, mouth, faceShape
}

/// The Face tool's hover: the feature under the pointer, its handles, the one under the pointer,
/// and the feature's outline (document px).
struct LiquifyFaceHover: Equatable {
    var face: Int
    var feature: LiquifyFaceFeature
    var handles: [LiquifyFaceHandle]
    var active: Int?
    var outline: [CGPoint]
}

extension LiquifyModel {
    // MARK: Faces

    /// Looks for faces in the layer (Vision); a reopened filter keeps the faces it was made with.
    func findFaces() async {
        guard let orig = original else { facesSearched = true; return }
        if !mesh.faces.isEmpty { facesSearched = true; return }
        let m = mesh, k = k, rect = meshRect
        let found = await Task.detached(priority: .userInitiated) {
            LiquifyFaceDetect.faces(inCanvasRender: orig, scale: k, mesh: m, rect: rect)
        }.value
        if mesh.faces.isEmpty, !found.isEmpty {
            let faces = found.map { LiquifyFace(landmarks: $0) }
            mesh.faces = faces                                            // not an edit: no undo step
            initialMesh.faces = faces
        }
        selectedFace = 0
        facesSearched = true
    }

    var faceCount: Int { mesh.faces.count }

    /// Select Face's menu: Face #1, Face #2…
    var faceNames: [String] { mesh.faces.indices.map { "Face #\($0 + 1)" } }

    func faceValue(_ s: LiquifyFaceSlider, eye: LiquifyEye = .left) -> Double {
        guard mesh.faces.indices.contains(selectedFace) else { return 0 }
        return mesh.faces[selectedFace].settings.value(s, eye: eye)
    }

    func faceLinked(_ s: LiquifyFaceSlider) -> Bool {
        mesh.faces.indices.contains(selectedFace) && mesh.faces[selectedFace].settings.isLinked(s)
    }

    /// Sets a slider of face `face` (the selected one by default); `undo`: a new History-like step
    /// (the start of a drag, a typed value).
    func setFaceValue(_ s: LiquifyFaceSlider, _ v: Double, eye: LiquifyEye? = nil, face: Int? = nil, undo: Bool = false) {
        let i = face ?? selectedFace
        guard mesh.faces.indices.contains(i) else { return }
        var settings = mesh.faces[i].settings
        settings.set(s, v, eye: eye)
        guard settings != mesh.faces[i].settings else { return }
        if undo { pushUndo() }
        mesh.faces[i].settings = settings
        render()
    }

    func setFaceLinked(_ s: LiquifyFaceSlider, _ on: Bool) {
        guard mesh.faces.indices.contains(selectedFace) else { return }
        pushUndo()
        mesh.faces[selectedFace].settings.setLinked(s, on)
        render()
    }

    /// Select Face ▸ Reset: the selected face's sliders to 0.
    func resetFace() {
        guard mesh.faces.indices.contains(selectedFace), !mesh.faces[selectedFace].settings.isNeutral else { return }
        pushUndo()
        mesh.faces[selectedFace].settings.reset()
        render()
    }

    /// Select Face ▸ All: every face's sliders to 0.
    func resetAllFaces() {
        guard mesh.hasFaceEdits else { return }
        pushUndo()
        for i in mesh.faces.indices { mesh.faces[i].settings.reset() }
        render()
    }

    // MARK: Face tool handles

    /// Mesh px → document px.
    func toDoc(_ p: CGPoint) -> CGPoint {
        CGPoint(x: meshRect.minX + p.x * meshRect.width / mesh.width, y: meshRect.minY + p.y * meshRect.height / mesh.height)
    }

    /// A face's geometry where it shows now (its landmarks moved by the whole mesh), document px.
    func shownGeometry(_ i: Int) -> LiquifyFaceGeometry? {
        guard mesh.faces.indices.contains(i) else { return nil }
        let key = "\(meshRevision)-\(i)"
        if let c = geometryCache[key] { return c }
        let l = mesh.faces[i].landmarks
        func f(_ g: [CGPoint]) -> [CGPoint] { g.map { toDoc(mesh.destination(of: $0)) } }
        let a = toDoc(mesh.destination(of: l.box.origin)), b = toDoc(mesh.destination(of: CGPoint(x: l.box.maxX, y: l.box.maxY)))
        let shown = LiquifyFaceLandmarks(box: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)),
                                         contour: f(l.contour), leftEye: f(l.leftEye), rightEye: f(l.rightEye), leftBrow: f(l.leftBrow),
                                         rightBrow: f(l.rightBrow), nose: f(l.nose), outerLips: f(l.outerLips), innerLips: f(l.innerLips))
        let g = LiquifyFaceGeometry(shown)
        if geometryCache.count > 16 { geometryCache.removeAll() }
        geometryCache[key] = g
        return g
    }

    /// The feature under `p` (document px) and its handles.
    func faceFeature(at p: CGPoint) -> LiquifyFaceHover? {
        for i in mesh.faces.indices {
            guard let g = shownGeometry(i) else { continue }
            func inside(_ c: CGPoint, _ ru: Double, _ rv: Double) -> Bool {
                let (a, b) = g.local(p, c)
                return (a / ru) * (a / ru) + (b / rv) * (b / rv) < 1
            }
            for e in LiquifyEye.allCases {
                let eye = g.eye(e)
                if inside(eye.centre, eye.halfWidth * 1.9, max(eye.halfHeight * 3.2, eye.halfWidth * 1.1)) {
                    return hover(i, .eye(e), g)
                }
            }
            if inside(g.mouthCentre, g.mouthHalfWidth * 1.45, max(g.mouthHalfHeight * 2.3, g.mouthHalfWidth * 0.6)) { return hover(i, .mouth, g) }
            if inside(g.noseCentre, g.noseHalfWidth * 1.6, g.noseHalfHeight * 1.5) { return hover(i, .nose, g) }
            let top = g.foreheadCentre, bottom = g.chin
            let centre = CGPoint(x: (top.x + bottom.x) / 2, y: (top.y + bottom.y) / 2)
            let rv = hypot(bottom.x - top.x, bottom.y - top.y) / 2 * 1.2
            let ru = hypot(g.cheek.1.x - g.cheek.0.x, g.cheek.1.y - g.cheek.0.y) / 2 * 1.25
            if inside(centre, ru, rv) { return hover(i, .faceShape, g) }
        }
        return nil
    }

    private func hover(_ i: Int, _ feature: LiquifyFaceFeature, _ g: LiquifyFaceGeometry) -> LiquifyFaceHover {
        let u = g.u, v = g.v, D = g.eyeDistance
        func at(_ c: CGPoint, _ du: Double, _ dv: Double) -> CGPoint {
            CGPoint(x: c.x + u.dx * du + v.dx * dv, y: c.y + u.dy * du + v.dy * dv)
        }
        func dir(_ du: Double, _ dv: Double) -> CGVector {
            let x = u.dx * du + v.dx * dv, y = u.dy * du + v.dy * dv, n = max(hypot(x, y), 1e-9)
            return CGVector(dx: x / n, dy: y / n)
        }
        func ellipse(_ c: CGPoint, _ ru: Double, _ rv: Double) -> [CGPoint] {
            (0...32).map { k in let a = Double(k) / 32 * 2 * .pi; return at(c, ru * cos(a), rv * sin(a)) }
        }
        var hs: [LiquifyFaceHandle] = []
        var outline: [CGPoint] = []
        func h(_ s: LiquifyFaceSlider, _ eye: LiquifyEye?, _ p: CGPoint, _ axis: CGVector, _ unit: Double) {
            hs.append(LiquifyFaceHandle(face: i, slider: s, eye: eye, point: p, axis: axis, unit: max(unit, 4)))
        }
        switch feature {
        case .eye(let which):
            let e = g.eye(which), o = e.outward, a = e.halfWidth, b = max(e.halfHeight, a * 0.35)
            outline = ellipse(e.centre, a * 1.35, b * 1.6)
            h(.eyeSize, which, at(e.centre, o * a * 0.95, -b * 1.15), dir(o * 0.7, -0.7), a * 0.7)
            h(.eyeWidth, which, at(e.centre, o * a * 1.45, 0), dir(o, 0), a * 0.6)
            h(.eyeHeight, which, at(e.centre, 0, -b * 1.75), dir(0, -1), a * 0.6)
            h(.eyeTilt, which, at(e.centre, o * a * 1.45, -b * 1.3), dir(0, -1), a * 0.8)
            h(.eyeDistance, nil, at(e.centre, -o * a * 1.45, 0), dir(o, 0), a * 0.6)
        case .nose:
            outline = ellipse(g.noseCentre, g.noseHalfWidth * 1.25, g.noseHalfHeight * 1.2)
            h(.noseHeight, nil, at(g.noseCentre, 0, -g.noseHalfHeight * 1.2), dir(0, -1), g.noseHalfHeight * 0.6)
            h(.noseWidth, nil, at(g.noseCentre, -g.noseHalfWidth * 1.25, 0), dir(-1, 0), g.noseHalfWidth * 0.6)
            h(.noseWidth, nil, at(g.noseCentre, g.noseHalfWidth * 1.25, 0), dir(1, 0), g.noseHalfWidth * 0.6)
        case .mouth:
            let am = g.mouthHalfWidth
            outline = ellipse(g.mouthCentre, am * 1.15, max(g.mouthHalfHeight * 1.5, am * 0.35))
            h(.smile, nil, g.mouthLeft, dir(0, -1), am * 0.35)
            h(.smile, nil, g.mouthRight, dir(0, -1), am * 0.35)
            h(.mouthWidth, nil, at(g.mouthLeft, -am * 0.3, 0), dir(-1, 0), am * 0.5)
            h(.mouthWidth, nil, at(g.mouthRight, am * 0.3, 0), dir(1, 0), am * 0.5)
            h(.upperLip, nil, at(g.upperLipTop, 0, -g.upperLipThickness * 0.4), dir(0, -1), g.upperLipThickness * 0.8)
            h(.lowerLip, nil, at(g.lowerLipBottom, 0, g.lowerLipThickness * 0.4), dir(0, -1), g.lowerLipThickness * 0.8)
            h(.mouthHeight, nil, at(g.mouthCentre, am * 0.55, 0), dir(0, 1), am * 0.4)
        case .faceShape:
            outline = [g.foreheadCentre, g.cheek.1, g.jaw.1, g.chin, g.jaw.0, g.cheek.0, g.foreheadCentre]
            h(.forehead, nil, g.foreheadCentre, dir(0, -1), D * 0.3)
            h(.chinHeight, nil, g.chin, dir(0, 1), D * 0.3)
            h(.jawline, nil, g.jaw.0, dir(-1, 0), D * 0.25)
            h(.jawline, nil, g.jaw.1, dir(1, 0), D * 0.25)
            h(.faceWidth, nil, g.cheek.0, dir(-1, 0), D * 0.25)
            h(.faceWidth, nil, g.cheek.1, dir(1, 0), D * 0.25)
        }
        return LiquifyFaceHover(face: i, feature: feature, handles: hs, active: nil, outline: outline)
    }

    /// Handles are this many view points across (hit radius).
    static let handleRadius: CGFloat = 7

    /// The Face tool's pointer moved to `p` (document px).
    func faceHovered(at p: CGPoint?) {
        guard faceDrag == nil else { return }
        guard tool == .face, let p, var h = faceFeature(at: p) else {
            if faceHover != nil { faceHover = nil }
            return
        }
        let r = Self.handleRadius / scale
        h.active = h.handles.indices.min { hypot(h.handles[$0].point.x - p.x, h.handles[$0].point.y - p.y)
            < hypot(h.handles[$1].point.x - p.x, h.handles[$1].point.y - p.y) }
            .flatMap { hypot(h.handles[$0].point.x - p.x, h.handles[$0].point.y - p.y) <= r * 1.6 ? $0 : nil }
        if h != faceHover { faceHover = h }
    }

    /// Press on a handle: the drag changes its slider. False when there's no handle there.
    @discardableResult
    func faceDragBegan(at p: CGPoint) -> Bool {
        faceHovered(at: p)
        guard let h = faceHover, let a = h.active else { return false }
        let handle = h.handles[a]
        selectedFace = handle.face
        pushUndo()
        faceDrag = (handle, p, mesh.faces[handle.face].settings.value(handle.slider, eye: handle.eye ?? .left))
        return true
    }

    func faceDragged(to p: CGPoint) {
        guard let d = faceDrag else { return }
        let along = Double((p.x - d.start.x) * d.handle.axis.dx + (p.y - d.start.y) * d.handle.axis.dy)
        setFaceValue(d.handle.slider, d.value + along / d.handle.unit * 100, eye: d.handle.eye, face: d.handle.face)
    }

    func faceDragEnded() {
        faceDrag = nil
        faceHovered(at: hover)
    }

    // MARK: Load Mesh Options

    /// Load Last Mesh: the mesh of the last Liquify applied with OK (kept between launches,
    /// except in the harness).
    static var lastMesh: LiquifyMesh? = {
        guard !CommandLine.arguments.contains("--harness") else { return nil }
        return try? LiquifyMeshFile.read(lastMeshURL)
    }()

    static var lastMeshURL: URL {
        DocumentPackage.supportDirectory.appendingPathComponent("Liquify", isDirectory: true).appendingPathComponent("Last Mesh.photonmesh")
    }

    static func rememberLast(_ m: LiquifyMesh) {
        guard !m.isIdentity else { return }
        lastMesh = m.baked()
        guard !CommandLine.arguments.contains("--harness") else { return }
        try? FileManager.default.createDirectory(at: lastMeshURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? LiquifyMeshFile.write(m, to: lastMeshURL)
    }

    func saveMesh(to url: URL) throws { try LiquifyMeshFile.write(mesh, to: url) }

    func loadMesh(from url: URL) throws { apply(loaded: try LiquifyMeshFile.read(url)) }

    func loadLastMesh() {
        guard let m = Self.lastMesh else { NSSound.beep(); return }
        apply(loaded: m)
    }

    private func apply(loaded m: LiquifyMesh) {
        pushUndo()
        mesh = mesh.loading(m)
        render()
    }

    // MARK: Mask Options

    /// Whether a source is there to use: a selection, the layer's transparency, its layer mask.
    func maskSourceAvailable(_ s: LiquifyMaskSource) -> Bool {
        switch s {
        case .selection: doc.selection != nil
        case .transparency: original != nil
        case .layerMask: doc.document.layer(layerID)?.mask != nil
        }
    }

    /// One of Mask Options' buttons with a source from its menu.
    func applyMask(_ op: LiquifyMaskOp, from source: LiquifyMaskSource) {
        let W = canvasSize.width, H = canvasSize.height
        let image: CIImage?
        switch source {
        case .selection:
            image = doc.selection.map {
                DocumentSelection.image($0, width: max(1, Int((W * k).rounded())), height: max(1, Int((H * k).rounded())),
                                        rasters: DocumentSelection.rasters(doc.renderer.package))
            }
        case .transparency:
            image = original.map { CIImage(cgImage: $0) }
        case .layerMask:
            image = doc.renderer.maskImage(layerID, in: doc.document, scale: k)
        }
        guard let image else { NSSound.beep(); return }
        let values = LiquifyRender.nodeValues(image, alpha: source == .transparency, scale: k, canvasHeight: H, mesh: mesh, rect: meshRect)
        pushUndo()
        mesh.combineFreeze(values, op)
    }

    // MARK: Revert Reconstruction

    /// Brush Reconstruct Options ▸ Reconstruct…: the Revert Reconstruction dialog, Amount 100.
    func beginRevertReconstruction() {
        guard revertBase == nil, !mesh.isIdentity else { return }
        revertBase = mesh
        reconstructAmount = 100
        previewRevert()
    }

    /// The Amount moved: the mesh from where the dialog started, reconstructed by it.
    func previewRevert() {
        guard let base = revertBase else { return }
        var m = base
        m.reconstruct(amount: reconstructAmount)
        mesh = m
        render()
    }

    func commitRevert() {
        guard let base = revertBase else { return }
        revertBase = nil
        if mesh != base { pushUndo(base) }
    }

    func cancelRevert() {
        guard let base = revertBase else { return }
        revertBase = nil
        mesh = base
        render()
    }

    // MARK: Reset (⌥ Cancel)

    /// Cancel with ⌥ held: everything back as it was when Liquify opened, without closing.
    func reset() {
        guard mesh != initialMesh else { return }
        pushUndo()
        mesh = initialMesh
        render()
    }

    // MARK: Brush size drag (⌃⌥ drag, as Photoshop on the Mac)

    /// Right/left changes Size, down/up raises/lowers Pressure (view points from where the drag began).
    func resizeBrush(from start: (size: Double, pressure: Double), dx: CGFloat, dy: CGFloat) {
        let size = start.size + Double(dx) * 2 / Double(scale)
        brush.size = min(max(size.rounded(), LiquifyBrush.sizeRange.lowerBound), LiquifyBrush.sizeRange.upperBound)
        brush.pressure = min(max((start.pressure + Double(dy) * 0.5).rounded(), LiquifyBrush.pressureRange.lowerBound),
                             LiquifyBrush.pressureRange.upperBound)
    }
}
