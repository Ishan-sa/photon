import AppKit
import CoreImage
import Observation
import PhotonCore

/// The pointer, while a brush tool is picked.
@MainActor @Observable final class BrushSpot {
    /// Canvas px, top-left origin; nil when the pointer isn't over the canvas.
    var point: CGPoint?
}

/// One open Photoshop-mode document: its data, file, selection, view and history.
/// Every edit goes through `change(label:_:)` (or begin/endGesture for drags) so it becomes
/// one History step, like Photoshop.
@MainActor @Observable
final class DocumentModel: Identifiable {
    let id = UUID()
    /// The working package (saved location, or an untitled one in Application Support).
    private(set) var package: DocumentPackage
    /// Composites this document; replaced when Save As moves the package.
    private(set) var renderer: DocumentRenderer
    /// Where it's saved; nil until the first Save.
    private(set) var fileURL: URL?

    var document: PhotonDocument {
        get { access(keyPath: \.document); return storedDocument }
        set {
            let changed = newValue != storedDocument
            if changed, newValue.canvas != storedDocument.canvas {
                withMutation(keyPath: \.canvas) { withMutation(keyPath: \.document) { storedDocument = newValue } }
            } else {
                withMutation(keyPath: \.document) { storedDocument = newValue }
            }
            guard changed else { return }
            package.deepMasks = newValue.canvas.deepMasks
            if !channels.fits(newValue) { var c = channels; c.follow(newValue); if c != channels { channels = c } }
            if !isDirty { isDirty = true }
            withMutation(keyPath: \.revision) { storedRevision &+= 1 }
        }
    }
    @ObservationIgnored private var storedDocument: PhotonDocument
    /// The document's size, mode and depth. Views that need only these (menus, whole panels) read them here:
    /// `document` changes with every stroke, and they would all be made again.
    var canvas: DocCanvas { access(keyPath: \.canvas); return storedDocument.canvas }
    /// Bumped on every change, so views/caches can key on it cheaply.
    var revision: Int { access(keyPath: \.revision); return storedRevision }
    @ObservationIgnored private var storedRevision = 0
    /// Changes only the canvas has been told about (`paintLive`).
    @ObservationIgnored private var quietChanges = false
    private(set) var isDirty = false

    // Layers panel selection. `activeLayerID` is the one Properties shows and tools act on.
    var selectedLayerIDs: [UUID] = []
    var activeLayerID: UUID? {
        get { selectedLayerIDs.last }
        set { selectedLayerIDs = newValue.map { [$0] } ?? [] }
    }
    /// True when the active layer's mask thumbnail is targeted (painting edits the mask).
    var targetsMask = false { didSet { if targetsMask, !channels.isComposite { channels.select(.composite) } } }
    /// Which channels are selected and which show (Channels/).
    var channels = ChannelsState()
    /// The current selection, canvas-normalised (0…1), nil = nothing selected. Not part of the
    /// document file; changing it is still a History step, as in Photoshop. Use `setSelection`.
    var selection: Mask? { didSet { selectionRevision &+= 1 } }
    /// The last selection before Deselect, for Reselect (⇧⌘D).
    var previousSelection: Mask?
    /// Bumped when the selection changes (marching ants and caches key on it).
    private(set) var selectionRevision = 0
    /// Quick Mask (Q): the selection is shown and edited as a red overlay.
    var quickMask = false
    /// The path the Paths panel / Pen tool is working on: nil = the Work Path, else a saved path's id.
    var activePathID: UUID?

    // Per-tool state, each type owned by the feature that implements the tool.
    var transformState = TransformToolState()
    var cropState = PSCropState()
    var perspectiveCrop = PSPerspectiveCrop()
    /// The Ruler tool's line (Info/RulerTool.swift).
    var ruler: RulerMeasure?
    /// Smart Guides showing now (Shortcuts/SmartGuidesOverlay.swift).
    var smartGuides: SmartGuides?
    var maskToolState = MaskToolState()
    /// Where the brush is. On its own, so moving the pointer only redraws the brush's outline.
    @ObservationIgnored let brushSpot = BrushSpot()
    var retouchState = RetouchToolState()

    // View: the one of the document's window that was last worked in (Arrange/DocViews.swift).
    var shownViewID: UUID?
    /// nil = fit on screen; 1 = 100%.
    var zoom: CGFloat?
    /// Offset of the canvas centre from the view centre, view points.
    var pan = CGSize.zero
    /// Display-only rotation, radians.
    var viewRotation: CGFloat = 0
    /// View ▸ Flip Horizontal: the canvas in a mirror, the document as it is.
    var viewFlipped = false
    /// View ▸ Pattern Preview: the canvas repeats all round itself.
    var patternPreview = false
    /// What the canvas view last laid out: canvas px → view points scale, and the view size.
    var viewScale: CGFloat = 1
    var viewSize: CGSize = .zero

    // History
    struct Step: Identifiable, Equatable {
        let id = UUID()
        let label: String
        let document: PhotonDocument
        /// The selection in this state (selections aren't in the file, but undo restores them).
        var selection: Mask? = nil
        /// A step that changed the canvas (a crop, a turn): where it put the picture, canvas px before →
        /// after, so Undo and Redo carry what's on screen along instead of showing it in the wrong place.
        var moved: Matrix3? = nil
    }
    /// States before each step, oldest first; `steps[i].label` names the change that followed it.
    private(set) var undoStack: [Step] = []
    private(set) var redoStack: [Step] = []
    /// The state History shows as the document's opening state.
    private(set) var openingState: PhotonDocument
    /// Preferences ▸ History States (50 by default).
    static var historyLimit: Int { PSPreferences.shared.historyStates }
    @ObservationIgnored private var gestureStart: PhotonDocument?
    @ObservationIgnored private var gestureLabel: String?
    @ObservationIgnored private var gestureSelection: Mask?
    /// The active layer when the gesture began (for the Actions recorder).
    @ObservationIgnored private var gestureActive: UUID?

    init(document: PhotonDocument, package: DocumentPackage, fileURL: URL?) {
        self.storedDocument = document
        self.channels = ChannelsState(document)
        self.package = package
        self.fileURL = fileURL
        self.renderer = DocumentRenderer(package: package)
        self.openingState = document
        self.activeLayerID = document.layers.last?.id
        self.snapshots = [Snapshot(name: "", document: document, selection: nil, isOpening: true)]
    }

    /// The name shown until the first save (New Document's name, "Untitled-1"…).
    var untitledName = "Untitled"

    var title: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? untitledName
    }

    var activeLayer: DocLayer? { activeLayerID.flatMap { document.layer($0) } }
    var selectedLayers: [DocLayer] { selectedLayerIDs.compactMap { document.layer($0) } }

    // MARK: Changes

    /// One undoable step.
    func change(label: String, _ body: (inout PhotonDocument) -> Void) {
        GreysWork.shared.land()                         // a stroke still going in comes first
        // Photoshop applies an open Free Transform before any other edit, so each stays its own step
        if transformState.isActive { commitTransform() }
        // and what a burst was gathering is a step of its own, not part of this one
        NudgeBurst.finish(self)
        CoalescedEdits.finish(self)
        let act = activeLayerID
        var d = document
        body(&d)
        if gestureStart == nil { SliceOps.follow(&d, renderer: renderer) }              // LayerSlices.swift
        if d.canvas.isFlat, gestureStart == nil { d = settled(d) }                    // SpecialModeDialogs.swift
        guard d != document else { return }
        let before = document
        d.followComps(from: before)                     // LayerComps.swift
        if gestureStart == nil { push(label: label, before: document, selection: selection) } else if gestureLabel == nil { gestureLabel = label }
        document = d
        if d.canvas.isFlat { keepLayerSelected() }
        if gestureStart == nil { Self.stepObserver?(self, label, before, d, act) }
    }

    /// Changes during a drag or slider; `endGesture` records them as one step.
    func beginGesture(label: String? = nil) {
        GreysWork.shared.land()
        if gestureStart == nil { gestureStart = document; gestureLabel = label; gestureSelection = selection; gestureActive = activeLayerID }
    }

    /// A drag, a slider or a burst is under way: its changes aren't a History step yet.
    var isInGesture: Bool { gestureStart != nil }

    /// Live edit inside a gesture (no history entry of its own). During a drag on the canvas or of
    /// a slider (`PanelsWait`) only the canvas and what's drawn over it (`followLive`) keep up with
    /// every move: rebuilding the panels each time makes the drag jerk, so they catch up when the
    /// pointer pauses or lets go.
    func live(_ body: (inout PhotonDocument) -> Void) {
        if gestureStart == nil { beginGesture() }
        guard canvasDrag || PanelsWait.isOn else {
            var d = document
            body(&d)
            if d != document { document = d }
            return
        }
        guard liveQuietly(body) else { return }
        withMutation(keyPath: \.liveTick) { storedLiveTick &+= 1 }
        lastQuiet = .now
        guard !tellPending else { return }
        tellPending = true
        Task { @MainActor [weak self] in
            while let self, self.quietChanges, self.lastQuiet.duration(to: .now) < .milliseconds(90) { try? await Task.sleep(for: .milliseconds(45)) }
            self?.tellPending = false
            self?.tellQuietChanges()
        }
    }

    /// A live change while a brush paints: only the canvas follows it. The panels and menus,
    /// which show nothing of a stroke before it's done, hear about it when the gesture ends.
    func paintLive(_ body: (inout PhotonDocument) -> Void) {
        guard gestureStart != nil else { live(body); return }
        // a mask shown in red or on its own is a view of the document too
        if liveQuietly(body), maskToolState.showOverlay || maskToolState.viewMaskOnly { withMutation(keyPath: \.liveTick) { storedLiveTick &+= 1 } }
    }

    /// The canvas draws again though the document is the same (`shownDocument` isn't).
    func redraw() {
        storedRevision &+= 1
        for v in DocCanvasNSView.everyone where v.doc === self { v.documentChanged() }
        if maskToolState.showOverlay || maskToolState.viewMaskOnly { withMutation(keyPath: \.liveTick) { storedLiveTick &+= 1 } }
    }

    private func liveQuietly(_ body: (inout PhotonDocument) -> Void) -> Bool {
        var d = storedDocument
        body(&d)
        guard d != storedDocument else { return false }
        storedDocument = d
        storedRevision &+= 1
        quietChanges = true
        for v in DocCanvasNSView.everyone where v.doc === self { v.documentChanged() }
        return true
    }

    /// The mouse button is down on the canvas.
    @ObservationIgnored var canvasDrag = false
    @ObservationIgnored private var lastQuiet = ContinuousClock.now
    @ObservationIgnored private var tellPending = false
    @ObservationIgnored private var storedLiveTick = 0
    private var liveTick: Int { access(keyPath: \.liveTick); return storedLiveTick }

    /// For a view over the canvas that draws from the document: its body follows a drag's every move.
    func followLive() { _ = liveTick }

    private func tellQuietChanges() {
        guard quietChanges else { return }
        quietChanges = false
        if !isDirty { isDirty = true }
        withMutation(keyPath: \.document) {}
        withMutation(keyPath: \.revision) {}
    }

    func endGesture(label: String? = nil) {
        tellQuietChanges()
        guard let start = gestureStart else { return }
        gestureStart = nil
        let l = label ?? gestureLabel ?? "Edit"
        gestureLabel = nil
        if document.canvas.isFlat { let d = settled(document); if d != document { document = d }; keepLayerSelected() }
        if start != document {
            if document.allLayers.contains(where: { $0.backgroundFills != nil && !$0.isBackground }) {        // the Background made a layer
                var d = document
                do { try DocumentLayerOps.settleBackgroundFills(in: &d, renderer: renderer); document = d } catch { DocumentSession.shared.alert = error.localizedDescription }
            }
            if document.slices.contains(where: { $0.layer != nil }) { var d = document; SliceOps.follow(&d, renderer: renderer); if d != document { document = d } }
            if document.hasStates { var d = document; d.followComps(from: start); if d != document { document = d } }
            push(label: l, before: start, selection: gestureSelection)
            Self.stepObserver?(self, l, start, document, gestureActive)
        }
    }

    /// A selection change as its own History step (the document is unchanged). `before` is the
    /// selection to go back to on undo.
    func recordSelectionStep(label: String, before: Mask?) {
        guard before != selection else { return }
        push(label: label, before: document, selection: before)
    }

    private func push(label: String, before: PhotonDocument, selection sel: Mask?) {
        undoStack.append(Step(label: label, document: before, selection: sel))
        while undoStack.count > Self.historyLimit {
            openingState = undoStack.removeFirst().document
        }
        redoStack.removeAll()
    }

    var canUndo: Bool { PerspectiveWarpWorkspace.session(self).map { !$0.undone.isEmpty } ?? (!undoStack.isEmpty || transformState.isActive || cropState.canStepBack || perspectiveCrop.canStepBack) }
    var canRedo: Bool { PerspectiveWarpWorkspace.session(self).map { !$0.redone.isEmpty } ?? !redoStack.isEmpty }
    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    /// Before History moves: changes still being gathered (a burst of nudges, a colour being picked)
    /// become their step now, so Undo takes back what was just done. False when History can't
    /// move: Free Transform's box was up (Undo takes the transform back instead) or a drag is under way.
    private func settle(undoing: Bool = false) -> Bool {
        GreysWork.shared.land()
        NudgeBurst.finish(self)
        CoalescedEdits.finish(self)
        if transformState.isActive {
            if undoing { cancelTransform() }
            return false
        }
        return gestureStart == nil
    }

    /// A step that changes the canvas: `map` is where it puts the picture (canvas px before → after).
    /// What's on screen is carried along until the new picture is drawn (`DocCanvasNSView.canvasMoved`).
    func changeCanvas(label: String, to new: PhotonDocument, moved map: Matrix3) {
        let last = undoStack.last?.id
        change(label: label) { $0 = new }
        guard let step = undoStack.last, step.id != last else { return }      // nothing changed: no step
        undoStack[undoStack.count - 1].moved = map
        carryPicture(by: map)
    }

    private func carryPicture(by map: Matrix3) {
        func at(_ p: CGPoint) -> CGPoint { let q = map.apply(Double(p.x), Double(p.y)); return CGPoint(x: q.x, y: q.y) }
        ruler = ruler?.mapped(at)
        ColorSamplers.shared.map(self, at)
        CloneSources.shared.map(self, at)
        for v in DocCanvasNSView.everyone where v.doc === self { v.canvasMoved(by: map) }
    }

    func undo() {
        if PerspectiveWarpWorkspace.step(self, back: true) { return }                        // while warping: the last change there
        if cropState.stepBack() || perspectiveCrop.stepBack() { return }                      // while cropping: the box's last change
        guard settle(undoing: true), let s = undoStack.popLast() else { return }
        redoStack.append(Step(label: s.label, document: document, selection: selection, moved: s.moved))
        document = s.document
        if let m = s.moved { carryPicture(by: m.inverse()) }
        if s.selection != selection { selection = s.selection }
        dropMissingSelection()
    }

    func redo() {
        if PerspectiveWarpWorkspace.step(self, back: false) { return }
        guard settle(), let s = redoStack.popLast() else { return }
        undoStack.append(Step(label: s.label, document: document, selection: selection, moved: s.moved))
        document = s.document
        if let m = s.moved { carryPicture(by: m) }
        if s.selection != selection { selection = s.selection }
        dropMissingSelection()
    }

    /// History panel rows: the opening state, then each step (newest last).
    var historyLabels: [String] { ["Open"] + undoStack.map(\.label) + redoStack.reversed().map(\.label) }
    /// Index into `historyLabels` of the current state.
    var historyPosition: Int { undoStack.count }

    /// Jumps to a History row (0 = the opening state).
    func goToHistory(_ index: Int) {
        if transformState.isActive { commitTransform() }
        guard settle() else { return }
        cropState = PSCropState()
        perspectiveCrop = PSPerspectiveCrop()
        while historyPosition > index, canUndo { undo() }
        while historyPosition < index, canRedo { redo() }
    }

    private func dropMissingSelection() {
        selectedLayerIDs = selectedLayerIDs.filter { document.layer($0) != nil }
        if selectedLayerIDs.isEmpty, let top = document.layers.last { selectedLayerIDs = [top.id] }
    }

    /// Every other state History can go back to: their images stay in the package while it's open.
    var historyStates: [PhotonDocument] {
        undoStack.map(\.document) + redoStack.map(\.document) + snapshots.map(\.document) + [openingState]
            + (historyBrushSource.map { [$0.document] } ?? []) + (gestureStart.map { [$0] } ?? []) + [workingFiles]
    }

    /// Files the open document needs that no state of it names, as a document that does: the masks
    /// of selections (now, in History, for Reselect) and the pixels of a floating selection.
    private var workingFiles: PhotonDocument {
        var d = PhotonDocument(canvas: document.canvas)
        let selections = [selection, previousSelection, gestureSelection] + (undoStack + redoStack).map(\.selection) + snapshots.map(\.selection)
        d.savedSelections = selections.compactMap { $0 }.map { NamedSelection(name: "", mask: $0) }
        if let f = SelectedPixels.shared.float, f.docID == id {
            if let s = f.startSelection { d.savedSelections.append(NamedSelection(name: "", mask: s)) }
            d.layers = [f.lift.restAsset, f.lift.pieceAsset].map { DocumentLayerOps.bitmapLayer(asset: $0, name: "", canvas: document.canvas) }
        }
        return d
    }

    // MARK: File state (the files agent drives these)

    /// After a save: new location (Save As) and clean state.
    func didSave(to package: DocumentPackage, url: URL) {
        if package.directory != self.package.directory { renderer = DocumentRenderer(package: package) }
        self.package = package
        self.fileURL = url
        isDirty = false
        DocumentPackage.clearRecovery(documentID: id)
    }

    /// Its package moved with the document that holds it (a smart object's contents, open in their own
    /// tab when that document is saved elsewhere).
    func moved(to package: DocumentPackage) {
        self.package = package
        renderer = DocumentRenderer(package: package)
        fileURL = package.directory
    }

    /// Brings the document up to date with a file it shows, without a History step: Undo and Redo
    /// stay as they are.
    func refresh(_ body: (inout PhotonDocument) -> Void) {
        var d = document
        body(&d)
        if d != document { document = d }
    }

    /// Replaces the document from disk (reload after an outside change); not an undo step.
    func reload(_ doc: PhotonDocument) {
        document = doc
        isDirty = false
        undoStack.removeAll(); redoStack.removeAll()
        openingState = doc
        snapshots = [Snapshot(name: "", document: doc, selection: nil, isOpening: true)] + snapshots.filter { !$0.isOpening }
        dropMissingSelection()
    }

    /// File ▸ Revert: the saved state as one more step, with nothing left to save.
    func revert(to saved: PhotonDocument) {
        change(label: "Revert") { $0 = saved }
        dropMissingSelection()
        isDirty = false
        DocumentPackage.clearRecovery(documentID: id)
    }

    /// Edit ▸ Purge ▸ Histories: the steps go for good, and what they kept; the snapshots stay.
    func purgeHistory() {
        undoStack.removeAll(); redoStack.removeAll()
        openingState = document
    }

    /// Marks unsaved changes (e.g. recovered state).
    func markDirty() { isDirty = true }

    // MARK: Snapshots and the History Brush source (history agent: Photoshop/History/)

    /// A named document state kept for the session (History ▸ New Snapshot). The first is the
    /// opening snapshot, made when the document opened.
    struct Snapshot: Identifiable, Equatable {
        let id = UUID()
        var name: String
        let document: PhotonDocument
        let selection: Mask?
        var isOpening = false
    }
    private(set) var snapshots: [Snapshot] = []

    /// What the History Brush paints from: a snapshot, or a History state's document (kept by
    /// value, so later steps can't move it). nil = the opening snapshot, as in Photoshop.
    struct BrushSource: Equatable {
        var label: String
        var document: PhotonDocument
        var snapshotID: UUID?
    }
    var historyBrushSource: BrushSource?

    /// Called after every recorded History step: (document, label, before, after, active layer
    /// before). The Actions panel records from it.
    @ObservationIgnored static var stepObserver: ((DocumentModel, String, PhotonDocument, PhotonDocument, UUID?) -> Void)?

    /// The document at History row `row` (0 = the oldest state kept), as `goToHistory` would show it.
    func historyDocument(at row: Int) -> PhotonDocument? {
        if row < undoStack.count { return row >= 0 ? undoStack[row].document : nil }
        if row == undoStack.count { return document }
        let k = row - undoStack.count
        return k <= redoStack.count ? redoStack[redoStack.count - k].document : nil
    }

    /// History ▸ New Snapshot: the current state (or `state`), named; returns it.
    @discardableResult
    func takeSnapshot(name: String? = nil, of state: PhotonDocument? = nil) -> Snapshot {
        let n = name?.trimmingCharacters(in: .whitespaces).isEmpty == false ? name! : nextSnapshotName()
        let s = Snapshot(name: n, document: state ?? document, selection: state == nil ? selection : nil)
        snapshots.append(s)
        return s
    }

    func nextSnapshotName() -> String {
        var i = 1
        while snapshots.contains(where: { $0.name == "Snapshot \(i)" }) { i += 1 }
        return "Snapshot \(i)"
    }

    func renameSnapshot(_ id: UUID, to name: String) {
        guard let i = snapshots.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        snapshots[i].name = name
    }

    func deleteSnapshot(_ id: UUID) {
        snapshots.removeAll { $0.id == id }
        if historyBrushSource?.snapshotID == id { historyBrushSource = nil }
    }

    /// Clicking a snapshot: the document goes back to it, as one History step (so it can be undone).
    func revert(toSnapshot id: UUID) {
        guard let s = snapshots.first(where: { $0.id == id }) else { return }
        let sel = selection
        change(label: s.isOpening ? "Open" : s.name) { $0 = s.document }
        if s.selection != sel { selection = s.selection }
        dropMissingSelection()
    }

    /// The History panel's trash on a state: it and every state after it go (row 0 stays).
    func deleteHistory(from row: Int) {
        guard row > 0 else { return }
        goToHistory(row - 1)
        redoStack.removeAll()
    }
}
