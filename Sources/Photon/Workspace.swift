import AppKit
import PhotonCore
import SwiftUI

/// Which workspace panel a view belongs to, and whether it is in a floating window.
struct PanelHost: Equatable {
    let id: String
    let floating: Bool
}

extension EnvironmentValues {
    /// Set by a dock or floating window on the panel it shows.
    @Entry var panelHost: PanelHost?
    /// How deep a `PanelSection` sits inside other sections (0 = the panel card itself).
    @Entry var panelDepth = 0
    /// The width a panel card must fit in (nil outside the workspace).
    @Entry var panelWidth: CGFloat?
    /// A docked panel card's fill (Photoshop mode's docks are darker).
    @Entry var panelCardFill = Color(white: 0.19)
}

/// Each docked panel card's frame in the workspace coordinate space, for drag and drop.
struct PanelFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Each showing dock's frame in the workspace coordinate space.
struct DockFrameKey: PreferenceKey {
    static let defaultValue: [DockSide: CGRect] = [:]
    static func reduce(value: inout [DockSide: CGRect], nextValue: () -> [DockSide: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A panel being dragged by its header.
struct PanelDrag: Equatable {
    enum Target: Equatable {
        /// Into a dock, before a panel (nil = at the end); `y` is where the drop line goes.
        case dock(DockSide, before: String?, y: CGFloat)
        /// Off the docks: it floats where it is dropped.
        case float
    }

    var id: String
    var location: CGPoint
    var target: Target
}

enum WorkspaceSheet: String, Identifiable {
    case new, delete
    var id: String { rawValue }
}

/// The app's workspace: the layout on screen, every saved workspace, and transient state
/// (Tab hiding, a panel drag in progress). One per app, shared by every window.
@MainActor @Observable
final class WorkspaceController {
    static let shared = WorkspaceController()
    static let space = "workspace"
    private static let defaultsKey = "workspace.store.v1"

    private(set) var store: WorkspaceStore
    /// Tab hides the docks, ⇧Tab everything but the photo. Not saved.
    enum Chrome { case normal, docksHidden, allHidden }
    var chrome: Chrome = .normal
    var drag: PanelDrag?
    var sheet: WorkspaceSheet?

    @ObservationIgnored var cardFrames: [String: CGRect] = [:]
    @ObservationIgnored var dockFrames: [DockSide: CGRect] = [:]
    /// AppKit views filling each window's workspace, to map mouse points into its space.
    @ObservationIgnored let anchors = NSHashTable<NSView>.weakObjects()
    /// Automated runs (the harness) start from the built-in defaults and never save.
    @ObservationIgnored let persist: Bool
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init() {
        persist = !CommandLine.arguments.contains("--harness")
        if persist, let data = UserDefaults.standard.data(forKey: Self.defaultsKey), let s = try? WorkspaceStore.decoded(data) {
            store = s
        } else {
            store = WorkspaceStore()
            if persist { migrateCollapsedPanels() }
        }
    }

    var layout: WorkspaceLayout { store.layout }
    var mode: WorkspaceMode { store.mode }
    var current: String { store.current }

    // MARK: What shows

    var showsToolBar: Bool { layout.toolBarVisible && chrome != .allHidden }
    var showsOptionsBar: Bool { layout.optionsBarVisible && chrome != .allHidden }
    var showsFilmstrip: Bool { layout.filmstripVisible && chrome != .allHidden }
    var showsTimeline: Bool { layout.timelineVisible && chrome == .normal }
    var showsMeasurementLog: Bool { layout.measurementLogVisible && chrome == .normal }
    var showsFloating: Bool { chrome == .normal }

    /// A dock shows when it's switched on and has panels (or while a panel is dragged, as a drop zone).
    func showsDock(_ side: DockSide) -> Bool {
        let d = layout.dock(side)
        return chrome == .normal && d.visible && (!d.panels.isEmpty || drag != nil)
    }

    // MARK: Changing

    /// Changes the active workspace's layout; it is saved into that workspace.
    func update(animated: Bool = true, _ body: (inout WorkspaceLayout) -> Void) {
        var l = store.layout
        body(&l)
        guard l != store.layout else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.12)) { store.layout = l }
        } else {
            store.layout = l
        }
        changed()
    }

    /// The panel a dock is asked to scroll to; `turn` makes a second request for one a new one.
    struct Reveal: Equatable { var id: String; var turn: Int }
    private(set) var revealed: Reveal?

    /// Shows a panel where it can be seen: opened, unfolded, and its dock scrolled to it.
    func reveal(_ id: String) {
        update(animated: false) { l in
            if !l.isShowing(id) { l.show(id) }
            if l.collapsed.contains(id) { l.toggleCollapsed(id) }
        }
        revealed = Reveal(id: id, turn: (revealed?.turn ?? 0) + 1)
    }

    private func changeStore(_ body: (inout WorkspaceStore) -> Void) {
        var s = store
        body(&s)
        guard s != store else { return }
        store = s
        changed()
    }

    private func changed() {
        scheduleSave()
        FloatingPanels.shared.sync()
    }

    func switchMode(_ m: WorkspaceMode) { changeStore { $0.switchMode(m) } }
    func switchTo(_ name: String, mode: WorkspaceMode? = nil) { changeStore { _ = $0.switchTo(name, mode: mode) } }
    func resetCurrent() { changeStore { $0.reset() } }
    func saveNew(_ name: String) { changeStore { _ = $0.saveNew(name) } }
    func delete(_ name: String) { changeStore { _ = $0.delete(name) } }
    func customNames(_ m: WorkspaceMode) -> [String] { store.custom.filter { $0.mode == m }.map(\.name) }

    func toggleChrome(_ c: Chrome) {
        chrome = chrome == c ? .normal : c
        FloatingPanels.shared.sync()
    }

    /// Shows a panel (and its dock) or hides it.
    func toggle(_ id: String) {
        guard PanelID.panels(for: mode).contains(id) else { return }
        if chrome != .normal { chrome = .normal }
        update { $0.toggle(id) }
        if layout.isShowing(id) { revealed = Reveal(id: id, turn: (revealed?.turn ?? 0) + 1) }      // its dock scrolls to it
    }

    func toggleDock(_ side: DockSide) {
        if chrome != .normal { chrome = .normal; if layout.dock(side).visible { FloatingPanels.shared.sync(); return } }
        update(animated: false) { $0.setDockVisible(side, !$0.dock(side).visible) }
    }

    func float(_ id: String, at frame: PanelFrame? = nil) {
        update { $0.float(id, frame: frame ?? self.defaultFloatFrame(for: id)) }
    }

    /// A new floating window sits over the top right of the photo, as wide as its dock.
    private func defaultFloatFrame(for id: String) -> PanelFrame? {
        guard let w = Self.mainWindow else { return nil }
        let width = layout.dock(layout.homeDock(of: id)).width
        let r = w.frame
        let step = Double(layout.floating.count) * 26          // cascade so new windows don't hide each other
        return PanelFrame(x: r.maxX - width - 360 + step, y: r.maxY - 520 - step, width: width, height: 440)
    }

    // MARK: Dragging panels

    private func local(_ m: TrackedMouse) -> CGPoint {
        guard let a = anchors.allObjects.first(where: { $0.window === m.window }) else { return m.location }
        return m.location(in: a)
    }

    func dragMoved(_ id: String, _ m: TrackedMouse) {
        let p = local(m)
        drag = PanelDrag(id: id, location: p, target: target(at: p, dragging: id))
    }

    func dragEnded(_ m: TrackedMouse) {
        guard let d = drag else { return }
        let p = local(m)
        let t = target(at: p, dragging: d.id)
        drag = nil
        switch t {
        case .dock(let side, let before, _):
            update { $0.move(d.id, to: side, before: before) }
        case .float:
            // the new window's title bar sits under the pointer
            let width = layout.dock(layout.homeDock(of: d.id)).width
            float(d.id, at: PanelFrame(x: m.screen.x - 40, y: m.screen.y - 420 + 12, width: width, height: 420))
        }
    }

    /// Where a panel dropped at `p` goes: the dock under the pointer, before the first card whose
    /// middle is below it; anywhere else it floats.
    func target(at p: CGPoint, dragging id: String) -> PanelDrag.Target {
        for side in DockSide.allCases {
            guard let f = dockFrames[side], f.contains(p) else { continue }
            let ids = layout.dock(side).panels.filter { cardFrames[$0] != nil }
            let frames = ids.compactMap { cardFrames[$0] }
            let i = WorkspaceLayout.dropIndex(pointerY: p.y, cardMidYs: frames.map { Double($0.midY) })
            let y = i < frames.count ? frames[i].minY - 5 : (frames.last.map { $0.maxY + 5 } ?? f.minY + 60)
            return .dock(side, before: i < ids.count ? ids[i] : nil, y: y)
        }
        return .float
    }

    // MARK: Saving

    private func scheduleSave() {
        guard persist else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        guard persist, let data = try? store.encoded() else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    /// Panels folded before workspaces existed stay folded (their old per-title keys).
    private func migrateCollapsedPanels() {
        let titles: [String: [String]] = [
            PanelID.presets: ["Presets"], PanelID.basic: ["Basic"], PanelID.toneCurve: ["Tone Curve"],
            PanelID.hsl: ["HSL / Color", "B&W"], PanelID.pointColor: ["Point Color"], PanelID.colorGrading: ["Color Grading"],
            PanelID.detail: ["Detail"], PanelID.lens: ["Lens Corrections"], PanelID.transform: ["Transform"],
            PanelID.effects: ["Effects"], PanelID.calibration: ["Calibration"], PanelID.crop: ["Crop"],
            PanelID.snapshots: ["Snapshots"], PanelID.history: ["History"],
        ]
        let d = UserDefaults.standard
        let folded = Set(titles.filter { $0.value.contains { d.bool(forKey: "panel.collapsed.\($0)") } }.map(\.key))
        guard !folded.isEmpty else { return }
        for b in WorkspaceLayout.builtIns {
            var l = b.layout
            l.collapsed.formUnion(folded)
            store.states[WorkspaceStore.key(b.mode, b.name)] = l
        }
    }

    /// The main editing window (not a floating panel or a sheet).
    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true }
    }
}

// MARK: - The panel menu

/// The ⋯ menu on a panel's header (and its right-click menu): move, float, dock, close.
struct PanelMenu: View {
    let id: String
    let floating: Bool

    var body: some View {
        Menu {
            PanelMenuItems(id: id, floating: floating)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Move, float or close this panel")
    }
}

struct PanelMenuItems: View {
    let id: String
    let floating: Bool

    var body: some View { LRMenuContent(items: PanelHeaderMenu.all(id: id, floating: floating)) }
}

/// Lightroom's right-click on a panel header, and its ⌥-click (Solo Mode) and ⌘-click (expand or
/// collapse every panel of that side). Solo Mode is kept per side.
@MainActor
enum PanelHeaderMenu {
    static func soloKey(_ side: DockSide) -> String { "lr.soloMode.\(side.rawValue)" }
    static func isSolo(_ side: DockSide) -> Bool { UserDefaults.standard.bool(forKey: soloKey(side)) }

    /// The whole header menu: in Photos mode Lightroom's items first, then moving, floating,
    /// folding and closing the panel.
    static func all(id: String, floating: Bool) -> [LRMenuItem] {
        let ws = WorkspaceController.shared
        let placement = ws.layout.placement(of: id)
        var out: [LRMenuItem] = []
        if ws.mode == .lightroom, case .docked(let side, _) = placement { out = items(side: side, id: id) + [.divider] }
        for side in DockSide.allCases where placement != .docked(side, index: ws.layout.dock(side).panels.firstIndex(of: id) ?? -1) {
            out.append(.action("Move to \(side.label) Panel") { ws.update { $0.move(id, to: side) } })
        }
        if floating {
            out.append(.action("Dock") { ws.update { $0.dockPanel(id) } })
        } else {
            out.append(.action("Float in Window") { ws.float(id) })
            out.append(.action(ws.layout.collapsed.contains(id) ? "Expand" : "Collapse") {
                ws.update(animated: false) { $0.toggleCollapsed(id) }
            })
        }
        return out + [.divider, .action("Close") { ws.update { $0.close(id) } }]
    }

    static func items(side: DockSide, id: String) -> [LRMenuItem] {
        let ws = WorkspaceController.shared
        let panels = PanelRegistry.ids.filter { $0 != PanelID.toolStrip || ws.mode == .lightroom }
        let mine = panels.filter { ws.layout.homeDock(of: $0) == side }
        return mine.map { p in
            .action(PanelRegistry.title(p), checked: ws.layout.isShowing(p)) { ws.update { $0.toggle(p) } }
        } + [
            .divider,
            .action("Solo Mode", checked: isSolo(side)) { setSolo(!isSolo(side), side: side, id: id) },
            .action("Expand All") { ws.update(animated: false) { $0.setAllCollapsed(false, in: side) } },
            .action("Collapse All") { ws.update(animated: false) { $0.setAllCollapsed(true, in: side) } },
        ]
    }

    static func setSolo(_ on: Bool, side: DockSide, id: String) {
        UserDefaults.standard.set(on, forKey: soloKey(side))
        if on { WorkspaceController.shared.update(animated: false) { $0.soloExpand(id) } }
    }

    /// A click on a docked panel's header, Lightroom's way: ⌘ folds or opens every panel of the
    /// side, ⌥ toggles Solo Mode, and in Solo Mode opening one folds the others. True if handled.
    static func click(_ id: String) -> Bool {
        let ws = WorkspaceController.shared
        guard ws.mode == .lightroom, case .docked(let side, _) = ws.layout.placement(of: id) else { return false }
        let f = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let folded = ws.layout.collapsed.contains(id)
        if f.contains(.command) {
            ws.update(animated: false) { $0.setAllCollapsed(!folded, in: side) }
            return true
        }
        if f.contains(.option) {
            setSolo(!isSolo(side), side: side, id: id)
            return true
        }
        if isSolo(side), folded {
            ws.update(animated: false) { $0.soloExpand(id) }
            return true
        }
        return false
    }
}
