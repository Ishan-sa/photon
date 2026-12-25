import AppKit
import Observation
import PhotonCore

/// Photoshop mode's app-wide state: the open documents (tabs), the active one, the current
/// tool and its shared settings, colours, and which sheet is up.
@MainActor @Observable
final class DocumentSession {
    static let shared = DocumentSession()

    var documents: [DocumentModel] = [] { didSet { syncViews() } }
    var activeID: UUID? { didSet { if let v = activeView { windows.show(v.id) } } }
    /// The documents' windows, and how they lie (Arrange/DocViews.swift).
    var views: [DocView] = []
    var windows = DocWindows() { didSet { if windows.floating != oldValue.floating { DocFloats.shared.sync() } } }
    var activeViewID: UUID?
    var tabDrag: DocTabDrag?
    /// Scroll All Windows and Zoom All Windows, in the options bar.
    var scrollAll = false
    var zoomAll = false
    var active: DocumentModel? { documents.first { $0.id == activeID } ?? documents.last }

    /// The Lightroom side (the library), for Edit in Photoshop and the filmstrip.
    weak var library: LibraryModel?

    // Tools
    var tool: PSTool = .move
    /// The last tool used in each flyout group, shown on the tool bar.
    var groupChoice: [Int: PSTool] = [:]
    /// Foreground / background colours (D resets, X swaps).
    /// In a Grayscale document they show, and paint, as greys; the colours come back with an RGB one.
    var foreground: RGB { get { shown(chosenForeground) } set { chosenForeground = newValue } }
    var background: RGB { get { shown(chosenBackground) } set { chosenBackground = newValue } }
    private var chosenForeground = RGB(0, 0, 0)
    private var chosenBackground = RGB(1, 1, 1)
    private func shown(_ c: RGB) -> RGB { active.map { DocumentPixels.shown(c, in: $0.document.canvas.colorSpace) } ?? c }
    /// Brush-family settings shared by Brush, Eraser, healing and clone (Photoshop keeps them per
    /// tool; one set is enough for now). Size in canvas px at 100%.
    var brushSize: Double = 60
    var brushHardness: Double = 50     // %
    var brushOpacity: Double = 100     // %
    var brushFlow: Double = 100        // %
    /// Move tool's Auto-Select.
    var autoSelect = false
    /// Spacebar held: drags pan whatever the tool.
    var spaceHand = false
    /// A tool key held down: the borrowed tool, and the one to go back to (Photoshop's
    /// spring-loaded tools).
    @ObservationIgnored var spring = SpringLoadedTool<PSTool>()

    /// A sheet over the Photoshop window.
    var sheet: PSSheet?
    var alert: String?
    /// A non-blocking message in the status bar ("fal.ai failed, used Apple Vision"); it goes
    /// away by itself.
    private(set) var notice: String?

    func showNotice(_ text: String?) {
        guard let text else { return }
        notice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if self?.notice == text { self?.notice = nil }
        }
    }

    func clearNotice() { notice = nil }

    var hasDocuments: Bool { !documents.isEmpty }

    func add(_ doc: DocumentModel) {
        documents.append(doc)
        activeID = doc.id
        ImageAssetsWatcher.shared.opened(doc)                       // Exports/
    }

    func activate(_ doc: DocumentModel) { activeID = doc.id }

    /// Takes a document out of the tabs (no prompts; `close` in the files extension asks first).
    func remove(_ doc: DocumentModel) {
        guard let i = documents.firstIndex(where: { $0.id == doc.id }) else { return }
        let pane = activeView.flatMap { windows.pane(of: $0.id)?.id }
        documents.remove(at: i)
        CloneSources.shared.forget(doc)
        guard activeID == doc.id else { return }
        // the tab that took its place, else the document next to it
        if let v = view(windows.front(of: pane)) { activate(v) } else { activeID = documents.isEmpty ? nil : documents[min(i, documents.count - 1)].id }
    }

    /// Next/previous tab (⌃Tab / ⌃⇧Tab).
    func cycleTabs(forward: Bool) {
        let all = windows.windows
        guard all.count > 1, let a = activeView, let i = all.firstIndex(of: a.id) else { return }
        if let v = view(all[(i + (forward ? 1 : all.count - 1)) % all.count]) { activate(v) }
    }

    func swapColors() { swap(&chosenForeground, &chosenBackground) }
    func resetColors() { foreground = RGB(0, 0, 0); background = RGB(1, 1, 1) }

    // MARK: Spring-loaded tools

    /// A tool key went down (no modifiers, not a repeat): switch, and remember the tool to come
    /// back to should the key be held. `at` is the event's own time: when the app is busy, the key-up
    /// of a quick tap is handled late, and by the clock on the wall it would look like a hold.
    func springKeyDown(key: Character, keyCode: UInt16, at time: TimeInterval) {
        let before = tool
        selectTool(key: key, cycle: false)
        spring.keyDown(keyCode: keyCode, from: before, to: tool, at: time)
        if spring.isHolding { Self.watchForLostKeyboard() }
    }

    /// A key came up; true if it was the held tool key (the tool returns if it was a hold).
    func springKeyUp(keyCode: UInt16, at time: TimeInterval, dragging: Bool) -> Bool {
        guard spring.hold?.keyCode == keyCode else { return false }
        if let back = spring.keyUp(keyCode: keyCode, at: time, current: tool, dragging: dragging) {
            tool = back
        }
        return true
    }

    /// The pointer went down on the canvas: a held key's tool has been used.
    func springNoteUse() { spring.noteUse() }

    /// A canvas drag ended: the tool returns if its key came up during the drag.
    func springDragEnded() {
        if let back = spring.dragEnded(current: tool) { tool = back }
    }

    private static var watchingKeyboard = false
    /// Another app coming forward takes the key-up with it: return the tool then.
    private static func watchForLostKeyboard() {
        guard !watchingKeyboard else { return }
        watchingKeyboard = true
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let s = DocumentSession.shared
                if let back = s.spring.abandon(current: s.tool) { s.tool = back }
            }
        }
    }

    /// Selects a tool by its key; pressing the same key again (or with ⇧) goes through the tools that have it,
    /// in the tool bar's order.
    func selectTool(key: Character, cycle: Bool) {
        let bar = ToolBarSettings.shared
        // Photoshop: ⇧M cycles the two marquees, not Single Row / Column, which have no key
        let group = bar.order.filter { $0.key == key && $0.isAvailable && bar.answersToKey($0) }
        guard let first = group.first else { return }
        if group.contains(tool), cycle || tool.key == key, group.count > 1, let i = group.firstIndex(of: tool) {
            if cycle { tool = group[(i + 1) % group.count] }
        } else {
            // the group's last-used tool, if it answers to this key (Hand and Rotate View share a group but not a key)
            tool = group.lazy.compactMap { self.groupChoice[bar.group(of: $0)] }.first(where: group.contains) ?? first
        }
        remember(tool)
    }
}

/// Sheets in Photoshop mode. Each case's view lives with the feature that owns it.
enum PSSheet: Identifiable, Equatable {
    case newDocument
    case imageSize
    case canvasSize
    /// Image ▸ Image Rotation ▸ Arbitrary…
    case rotateArbitrary
    case exportAs
    /// Layer ▸ Export As…: the layers as files of their own.
    case exportLayers([UUID])
    case layerStyle(UUID)
    case colorRange
    case focusArea
    case modifySelection(String)
    /// Photoshop's Color Picker for the foreground (true) or background colour.
    case colorPicker(foreground: Bool)

    var id: String {
        switch self {
        case .colorPicker(let f): f ? "picker-fg" : "picker-bg"
        case .colorRange: "colorRange"
        case .focusArea: "focusArea"
        case .modifySelection(let k): "modify-\(k)"
        case .newDocument: "new"
        case .imageSize: "imageSize"
        case .canvasSize: "canvasSize"
        case .rotateArbitrary: "rotateArbitrary"
        case .exportAs: "export"
        case .exportLayers: "export-layers"
        case .layerStyle(let id): "style-\(id)"
        }
    }
}
