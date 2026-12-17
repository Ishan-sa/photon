import AppKit
import CoreImage
import Observation
import PhotonCore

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
        didSet { if document != oldValue { isDirty = true; revision &+= 1 } }
    }
    /// Bumped on every change, so views/caches can key on it cheaply.
    private(set) var revision = 0
    private(set) var isDirty = false

    // Layers panel selection. `activeLayerID` is the one Properties shows and tools act on.
    var selectedLayerIDs: [UUID] = []
    var activeLayerID: UUID? {
        get { selectedLayerIDs.last }
        set { selectedLayerIDs = newValue.map { [$0] } ?? [] }
    }
    /// True when the active layer's mask thumbnail is targeted (painting edits the mask).
    var targetsMask = false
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
    var maskToolState = MaskToolState()
    var retouchState = RetouchToolState()

    // View (per document, like Photoshop's tabs).
    /// nil = fit on screen; 1 = 100%.
    var zoom: CGFloat?
    /// Offset of the canvas centre from the view centre, view points.
    var pan = CGSize.zero
    /// Display-only rotation, radians.
    var viewRotation: CGFloat = 0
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

    init(document: PhotonDocument, package: DocumentPackage, fileURL: URL?) {
        self.document = document
        self.package = package
        self.fileURL = fileURL
        self.renderer = DocumentRenderer(package: package)
        self.openingState = document
        self.activeLayerID = document.layers.last?.id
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
        // Photoshop applies an open Free Transform before any other edit, so each stays its own step
        if transformState.isActive { commitTransform() }
        var d = document
        body(&d)
        guard d != document else { return }
        if gestureStart == nil { push(label: label, before: document, selection: selection) } else if gestureLabel == nil { gestureLabel = label }
        document = d
    }

    /// Changes during a drag or slider; `endGesture` records them as one step.
    func beginGesture(label: String? = nil) {
        if gestureStart == nil { gestureStart = document; gestureLabel = label; gestureSelection = selection }
    }

    /// Live edit inside a gesture (no history entry of its own).
    func live(_ body: (inout PhotonDocument) -> Void) {
        if gestureStart == nil { beginGesture() }
        var d = document
        body(&d)
        if d != document { document = d }
    }

    func endGesture(label: String? = nil) {
        guard let start = gestureStart else { return }
        gestureStart = nil
        let l = label ?? gestureLabel ?? "Edit"
        gestureLabel = nil
        if start != document { push(label: l, before: start, selection: gestureSelection) }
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

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(Step(label: s.label, document: document, selection: selection))
        document = s.document
        if s.selection != selection { selection = s.selection }
        dropMissingSelection()
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(Step(label: s.label, document: document, selection: selection))
        document = s.document
        if s.selection != selection { selection = s.selection }
        dropMissingSelection()
    }

    /// History panel rows: the opening state, then each step (newest last).
    var historyLabels: [String] { ["Open"] + undoStack.map(\.label) + redoStack.reversed().map(\.label) }
    /// Index into `historyLabels` of the current state.
    var historyPosition: Int { undoStack.count }

    /// Jumps to a History row (0 = the opening state).
    func goToHistory(_ index: Int) {
        while historyPosition > index, canUndo { undo() }
        while historyPosition < index, canRedo { redo() }
    }

    private func dropMissingSelection() {
        selectedLayerIDs = selectedLayerIDs.filter { document.layer($0) != nil }
        if selectedLayerIDs.isEmpty, let top = document.layers.last { selectedLayerIDs = [top.id] }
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

    /// Replaces the document from disk (reload after an outside change); not an undo step.
    func reload(_ doc: PhotonDocument) {
        document = doc
        isDirty = false
        undoStack.removeAll(); redoStack.removeAll()
        openingState = doc
        dropMissingSelection()
    }

    /// Marks unsaved changes (e.g. recovered state).
    func markDirty() { isDirty = true }
}
