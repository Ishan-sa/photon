import Foundation

// Photon's customizable workspace, as plain data: which panels sit in which dock and in what
// order, which float in their own windows, which are closed, how wide the docks are and which
// window chrome shows. The app draws it; everything here is pure so it can be tested.

/// The two top-level modes, shown as Photos and Compose (the case names are internal and stay
/// for saved layouts). Both edit the same photo with the same settings; only the layout
/// and emphasis change.
public enum WorkspaceMode: String, Codable, CaseIterable, Sendable {
    case lightroom, photoshop

    public var label: String { self == .lightroom ? "Photos" : "Compose" }
}

public enum DockSide: String, Codable, CaseIterable, Sendable {
    case left, right

    public var other: DockSide { self == .left ? .right : .left }
    public var label: String { self == .left ? "Left" : "Right" }
}

/// Panel ids. Strings so a layout saved by a newer build still loads.
public enum PanelID {
    public static let histogram = "histogram"
    public static let toolStrip = "toolStrip"
    public static let layers = "layers"
    public static let layerProperties = "layerProperties"
    public static let properties = "properties"
    public static let adjustments = "adjustments"
    public static let presets = "presets"
    public static let basic = "basic"
    public static let toneCurve = "toneCurve"
    public static let hsl = "hsl"
    public static let pointColor = "pointColor"
    public static let colorGrading = "colorGrading"
    public static let detail = "detail"
    public static let lens = "lens"
    public static let transform = "transform"
    public static let effects = "effects"
    public static let lensBlur = "lensBlur"
    public static let calibration = "calibration"
    public static let crop = "crop"
    public static let snapshots = "snapshots"
    public static let history = "history"
    /// Lightroom's Navigator (Library and Develop, top of the left panel).
    public static let navigator = "navigator"
    /// Photoshop mode only: the Work Path, saved paths and vector masks.
    public static let paths = "paths"
    /// Photoshop mode only: type (Window ▸ Character / Paragraph).
    public static let character = "character"
    public static let paragraph = "paragraph"
    public static let characterStyles = "characterStyles"
    public static let paragraphStyles = "paragraphStyles"
    public static let glyphs = "glyphs"
    /// Photoshop mode only: the Patterns library (Window ▸ Patterns).
    public static let patterns = "patterns"
    /// Photoshop mode only: the Info panel (F8), Actions (⌥F9) and Styles.
    public static let info = "info"
    public static let actions = "actions"
    public static let styles = "styles"
    public static let layerComps = "layerComps"
    /// Photoshop mode only: the colour channels, masks and alpha channels (Window ▸ Channels).
    public static let channels = "channels"
    /// Photoshop mode only: the Note tool's notes.
    public static let notes = "notes"
    /// Photoshop mode only: the Color panel (F6), Swatches and Gradients.
    public static let colorPicker = "color"
    public static let swatches = "swatches"
    public static let gradients = "gradients"
    /// Photoshop mode only: Brushes and Brush Settings (F5).
    public static let brushes = "brushes"
    public static let brushSettings = "brushSettings"
    /// Photoshop mode only: where the Clone Stamp and Healing Brush copy from.
    public static let cloneSource = "cloneSource"
    public static let toolPresets = "toolPresets"

    /// Every panel, in the canonical order used when one is reopened into a dock.
    public static let all = [navigator, histogram, toolStrip, properties, layers, adjustments, layerProperties, presets,
                             basic, toneCurve, hsl, pointColor, colorGrading, detail, lens, transform, lensBlur, effects,
                             calibration, crop, snapshots, history]

    /// The Develop panels: they edit the photo itself, so they hide while a layer is selected.
    public static let develop = [basic, toneCurve, hsl, pointColor, colorGrading, detail, lens, transform, lensBlur, effects,
                                 calibration, crop]

    /// The panels about colour (the Color workspace leads with these).
    public static let color = [toneCurve, hsl, pointColor, colorGrading, calibration]

    /// Photoshop mode's panels. There Properties, Layers, Adjustments and History are the
    /// document's own; Camera Raw sliders only live in Filter ▸ Camera Raw Filter.
    public static let photoshop = [navigator, histogram, properties, layers, channels, adjustments, paths, character, paragraph, characterStyles, paragraphStyles, glyphs, colorPicker, swatches, gradients, brushes, brushSettings, cloneSource, toolPresets, patterns, styles, layerComps, notes, history, info, actions]

    /// Panels that exist only in Lightroom mode (the Develop sliders, presets, snapshots…).
    public static let lightroomOnly = all.filter { !photoshop.contains($0) }

    /// The panels a mode lists in its docks, Window menu and workspaces.
    public static func panels(for mode: WorkspaceMode) -> [String] { mode == .photoshop ? photoshop : all }
}

/// A window frame in screen points (bottom-left origin, like AppKit).
public struct PanelFrame: Codable, Equatable, Sendable {
    public var x, y, width, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public struct DockLayout: Codable, Equatable, Sendable {
    /// Panel ids, top to bottom.
    public var panels: [String]
    public var width: Double
    public var visible: Bool

    public init(panels: [String] = [], width: Double = WorkspaceLayout.defaultDockWidth, visible: Bool = true) {
        self.panels = panels; self.width = width; self.visible = visible
    }
}

/// A panel in its own window. `home` is the dock it returns to.
public struct FloatingPanel: Codable, Equatable, Sendable {
    public var id: String
    public var frame: PanelFrame?
    public var home: DockSide

    public init(id: String, frame: PanelFrame? = nil, home: DockSide = .right) {
        self.id = id; self.frame = frame; self.home = home
    }
}

/// Where a panel is right now.
public enum PanelPlacement: Equatable, Sendable {
    case docked(DockSide, index: Int)
    case floating
    case closed
}

public struct WorkspaceLayout: Codable, Equatable, Sendable {
    public static let minDockWidth = 240.0
    public static let maxDockWidth = 600.0
    public static let defaultDockWidth = 320.0
    public static let minFilmstripHeight = 70.0
    public static let maxFilmstripHeight = 240.0
    public static let defaultFilmstripHeight = 116.0
    /// The canvas never gets narrower than this because of the docks (while they can still shrink).
    public static let minCanvasWidth = 320.0

    public var mode: WorkspaceMode
    public var left: DockLayout
    public var right: DockLayout
    public var floating: [FloatingPanel]
    /// Closed panels (shown again from the Window menu).
    public var closed: [String]
    /// The dock a closed panel came from, so reopening puts it back there.
    public var home: [String: DockSide]
    /// Panels folded down to their header.
    public var collapsed: Set<String>
    public var toolBarVisible: Bool
    public var optionsBarVisible: Bool
    public var filmstripVisible: Bool
    public var filmstripHeight: Double
    /// Compose mode's Timeline, across the bottom of the document.
    public var timelineVisible = false
    /// And its Measurement Log, under that.
    public var measurementLogVisible = false

    public init(mode: WorkspaceMode = .lightroom, left: DockLayout = DockLayout(visible: false), right: DockLayout = DockLayout(),
                floating: [FloatingPanel] = [], closed: [String] = [], home: [String: DockSide] = [:], collapsed: Set<String> = [],
                toolBarVisible: Bool = true, optionsBarVisible: Bool = true, filmstripVisible: Bool = true,
                filmstripHeight: Double = WorkspaceLayout.defaultFilmstripHeight) {
        self.mode = mode; self.left = left; self.right = right; self.floating = floating; self.closed = closed
        self.home = home; self.collapsed = collapsed; self.toolBarVisible = toolBarVisible
        self.optionsBarVisible = optionsBarVisible; self.filmstripVisible = filmstripVisible
        self.filmstripHeight = filmstripHeight
    }

    // Tolerant decoding: a field missing from an older save takes its default.
    private enum CodingKeys: String, CodingKey {
        case mode, left, right, floating, closed, home, collapsed, toolBarVisible, optionsBarVisible, filmstripVisible, filmstripHeight, timelineVisible, measurementLogVisible
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WorkspaceLayout()
        mode = (try? c.decodeIfPresent(WorkspaceMode.self, forKey: .mode)) ?? d.mode
        left = try c.decodeIfPresent(DockLayout.self, forKey: .left) ?? d.left
        right = try c.decodeIfPresent(DockLayout.self, forKey: .right) ?? d.right
        floating = try c.decodeIfPresent([FloatingPanel].self, forKey: .floating) ?? []
        closed = try c.decodeIfPresent([String].self, forKey: .closed) ?? []
        home = try c.decodeIfPresent([String: DockSide].self, forKey: .home) ?? [:]
        collapsed = try c.decodeIfPresent(Set<String>.self, forKey: .collapsed) ?? []
        toolBarVisible = try c.decodeIfPresent(Bool.self, forKey: .toolBarVisible) ?? d.toolBarVisible
        optionsBarVisible = try c.decodeIfPresent(Bool.self, forKey: .optionsBarVisible) ?? d.optionsBarVisible
        filmstripVisible = try c.decodeIfPresent(Bool.self, forKey: .filmstripVisible) ?? d.filmstripVisible
        filmstripHeight = try c.decodeIfPresent(Double.self, forKey: .filmstripHeight) ?? d.filmstripHeight
        timelineVisible = try c.decodeIfPresent(Bool.self, forKey: .timelineVisible) ?? false
        measurementLogVisible = try c.decodeIfPresent(Bool.self, forKey: .measurementLogVisible) ?? false
        if mode == .lightroom { place(PanelID.lensBlur, after: PanelID.transform) }
    }

    /// A layout saved before a panel existed gets it where the built-in ones have it, right after `other`,
    /// if that's in a dock (else it's among the closed ones, as `normalized` leaves it).
    private mutating func place(_ new: String, after other: String) {
        guard !closed.contains(new), !left.panels.contains(new), !right.panels.contains(new), !floating.contains(where: { $0.id == new }) else { return }
        if let i = right.panels.firstIndex(of: other) { right.panels.insert(new, at: i + 1) }
        else if let i = left.panels.firstIndex(of: other) { left.panels.insert(new, at: i + 1) }
        else { return }
        if collapsed.contains(other) { collapsed.insert(new) }
    }

    // MARK: Reading

    public func dock(_ side: DockSide) -> DockLayout { side == .left ? left : right }

    public func placement(of id: String) -> PanelPlacement {
        if let i = left.panels.firstIndex(of: id) { return .docked(.left, index: i) }
        if let i = right.panels.firstIndex(of: id) { return .docked(.right, index: i) }
        if floating.contains(where: { $0.id == id }) { return .floating }
        return .closed
    }

    /// Open: in a dock or floating (a docked panel in a hidden dock still counts as open).
    public func isOpen(_ id: String) -> Bool { placement(of: id) != .closed }

    /// Open and on screen: floating, or in a dock that is showing.
    public func isShowing(_ id: String) -> Bool {
        switch placement(of: id) {
        case .docked(let side, _): dock(side).visible
        case .floating: true
        case .closed: false
        }
    }

    /// The dock a panel lives in or returns to.
    public func homeDock(of id: String) -> DockSide {
        switch placement(of: id) {
        case .docked(let side, _): side
        case .floating: floating.first { $0.id == id }?.home ?? .right
        case .closed: home[id] ?? .right
        }
    }

    // MARK: Changing

    private mutating func modifyDock(_ side: DockSide, _ body: (inout DockLayout) -> Void) {
        if side == .left { body(&left) } else { body(&right) }
    }

    /// Takes a panel out of wherever it is, remembering its dock.
    private mutating func detach(_ id: String) {
        let side = homeDock(of: id)
        left.panels.removeAll { $0 == id }
        right.panels.removeAll { $0 == id }
        floating.removeAll { $0.id == id }
        closed.removeAll { $0 == id }
        home[id] = side
    }

    /// Puts a panel in a dock, before `before` (or at the end), and shows that dock.
    public mutating func move(_ id: String, to side: DockSide, before: String? = nil) {
        guard before != id else { return }
        detach(id)
        home[id] = nil
        modifyDock(side) { d in
            let i = before.flatMap { d.panels.firstIndex(of: $0) } ?? d.panels.endIndex
            d.panels.insert(id, at: i)
            d.visible = true
        }
    }

    /// Pops a panel out into its own window.
    public mutating func float(_ id: String, frame: PanelFrame? = nil) {
        let side = homeDock(of: id)
        let keep = floating.first { $0.id == id }?.frame
        detach(id)
        home[id] = nil
        floating.append(FloatingPanel(id: id, frame: frame ?? keep, home: side))
    }

    public mutating func setFloatingFrame(_ id: String, _ frame: PanelFrame) {
        guard let i = floating.firstIndex(where: { $0.id == id }) else { return }
        floating[i].frame = frame
    }

    public mutating func close(_ id: String) {
        guard isOpen(id) else { return }
        detach(id)
        closed.append(id)
    }

    /// Reopens a closed panel in its home dock, at its usual place among the panels there.
    public mutating func show(_ id: String) {
        if case .docked(let side, _) = placement(of: id) { modifyDock(side) { $0.visible = true }; return }
        guard placement(of: id) == .closed else { return }
        let side = homeDock(of: id)
        move(id, to: side, before: canonicalSuccessor(of: id, in: dock(side).panels))
    }

    /// A floating panel back to the dock it came from.
    public mutating func dockPanel(_ id: String) {
        guard placement(of: id) == .floating else { return }
        let side = homeDock(of: id)
        move(id, to: side, before: canonicalSuccessor(of: id, in: dock(side).panels))
    }

    /// The Window menu's checkmark: showing → close; otherwise show it.
    public mutating func toggle(_ id: String) {
        if isShowing(id) { close(id) } else { show(id) }
    }

    /// The first panel in `panels` that comes after `id` in the canonical order.
    private func canonicalSuccessor(of id: String, in panels: [String]) -> String? {
        let order = PanelID.all.contains(id) ? PanelID.all : PanelID.photoshop      // Channels goes under Layers
        guard let rank = order.firstIndex(of: id) else { return nil }
        return panels.first { (order.firstIndex(of: $0) ?? .max) > rank }
    }

    public mutating func setWidth(_ side: DockSide, _ width: Double) {
        let w = Self.clampDockWidth(width)
        modifyDock(side) { $0.width = w }
    }

    public mutating func setDockVisible(_ side: DockSide, _ visible: Bool) {
        modifyDock(side) { $0.visible = visible }
    }

    public mutating func setFilmstripHeight(_ h: Double) {
        filmstripHeight = Self.clampFilmstripHeight(h)
    }

    public mutating func toggleCollapsed(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    /// Lightroom's Expand All / Collapse All (⌘-click a panel header): every panel in the dock.
    public mutating func setAllCollapsed(_ fold: Bool, in side: DockSide) {
        let ids = Set(dock(side).panels)
        if fold { collapsed.formUnion(ids) } else { collapsed.subtract(ids) }
    }

    /// Lightroom's Solo Mode: `id` opens and every other panel in its dock folds.
    public mutating func soloExpand(_ id: String) {
        guard case .docked(let side, _) = placement(of: id) else { return }
        collapsed.formUnion(dock(side).panels.filter { $0 != id })
        collapsed.remove(id)
    }

    public static func clampDockWidth(_ w: Double) -> Double {
        w.isFinite ? min(max(w, minDockWidth), maxDockWidth) : defaultDockWidth
    }

    public static func clampFilmstripHeight(_ h: Double) -> Double {
        h.isFinite ? min(max(h, minFilmstripHeight), maxFilmstripHeight) : defaultFilmstripHeight
    }

    /// Every known panel exactly once; unknown ids dropped, new ones closed; widths in range.
    /// `known` defaults to the layout's mode's panels, so a Photoshop workspace saved before the
    /// modes had their own panels loses its Lightroom-only ones.
    public func normalized(known: [String]? = nil) -> WorkspaceLayout {
        let known = known ?? PanelID.panels(for: mode)
        var l = self
        var seen = Set<String>()
        func keep(_ id: String) -> Bool { known.contains(id) && seen.insert(id).inserted }
        l.left.panels = left.panels.filter(keep)
        l.right.panels = right.panels.filter(keep)
        l.floating = floating.filter { keep($0.id) }
        l.closed = closed.filter(keep)
        l.closed += known.filter { !seen.contains($0) }
        l.home = home.filter { known.contains($0.key) }
        l.collapsed = collapsed.filter { known.contains($0) }
        l.left.width = Self.clampDockWidth(left.width)
        l.right.width = Self.clampDockWidth(right.width)
        l.filmstripHeight = Self.clampFilmstripHeight(filmstripHeight)
        return l
    }

    // MARK: Fitting the window

    /// The widths the docks get in a window `available` points wide (after the tool bar). The
    /// canvas keeps at least `minCanvas`; when it can't, both docks shrink in proportion, but
    /// never below the minimum dock width. Hidden docks get 0.
    public func dockWidths(available: Double, minCanvas: Double = WorkspaceLayout.minCanvasWidth,
                           leftShown: Bool? = nil, rightShown: Bool? = nil) -> (left: Double, right: Double) {
        var l = (leftShown ?? left.visible) ? Self.clampDockWidth(left.width) : 0
        var r = (rightShown ?? right.visible) ? Self.clampDockWidth(right.width) : 0
        let room = max(0, available - minCanvas)
        if l + r > room, l + r > 0 {
            let k = room / (l + r)
            l = l > 0 ? max(Self.minDockWidth, (l * k).rounded(.down)) : 0
            r = r > 0 ? max(Self.minDockWidth, (r * k).rounded(.down)) : 0
        }
        return (l, r)
    }

    /// Where a dragged panel lands in a dock: the index among `cardMidYs` (the visible cards'
    /// vertical centres, top to bottom) it goes before.
    public static func dropIndex(pointerY: Double, cardMidYs: [Double]) -> Int {
        cardMidYs.firstIndex { pointerY < $0 } ?? cardMidYs.count
    }
}

// MARK: - Built-in workspaces

public struct BuiltInWorkspace: Sendable {
    public let mode: WorkspaceMode
    public let name: String
    public let layout: WorkspaceLayout
}

public extension WorkspaceLayout {
    /// The built-in workspaces, grouped by mode; the first of each mode is its default.
    static let builtIns: [BuiltInWorkspace] = {
        let P = PanelID.self
        let developStack = [P.basic, P.toneCurve, P.hsl, P.pointColor, P.colorGrading, P.detail, P.lens, P.transform,
                            P.lensBlur, P.effects, P.calibration, P.crop]
        func make(_ mode: WorkspaceMode, left: [String] = [], leftVisible: Bool? = nil, right: [String], rightWidth: Double = defaultDockWidth,
                  collapsed: [String] = [], toolBar: Bool, filmstrip: Bool) -> WorkspaceLayout {
            WorkspaceLayout(mode: mode, left: DockLayout(panels: left, width: 260, visible: leftVisible ?? !left.isEmpty),
                            right: DockLayout(panels: right, width: rightWidth, visible: true),
                            collapsed: Set(collapsed), toolBarVisible: toolBar, filmstripVisible: filmstrip)
                .normalized()
        }
        return [
            // Lightroom: the whole photo, driven from the filmstrip
            BuiltInWorkspace(mode: .lightroom, name: "Develop", layout: make(
                .lightroom, left: [P.navigator, P.presets, P.snapshots, P.history],
                right: [P.histogram, P.toolStrip, P.layerProperties] + developStack, toolBar: false, filmstrip: true)),
            BuiltInWorkspace(mode: .lightroom, name: "Develop Classic", layout: make(
                .lightroom, right: [P.histogram, P.toolStrip, P.layerProperties, P.presets] + developStack + [P.snapshots, P.history],
                toolBar: false, filmstrip: true)),
            BuiltInWorkspace(mode: .lightroom, name: "Color", layout: make(
                .lightroom, left: [P.navigator, P.presets, P.snapshots, P.history],
                right: [P.histogram, P.toolStrip, P.layerProperties] + P.color
                    + [P.basic, P.detail, P.lens, P.transform, P.lensBlur, P.effects, P.crop],
                collapsed: [P.basic, P.detail, P.lens, P.transform, P.lensBlur, P.effects, P.crop, P.presets, P.snapshots],
                toolBar: false, filmstrip: true)),
            BuiltInWorkspace(mode: .lightroom, name: "Minimal", layout: make(
                .lightroom, right: [P.histogram, P.layerProperties, P.basic], rightWidth: 280, toolBar: false, filmstrip: false)),
            // Photoshop: documents, layers and tools; no Camera Raw sliders anywhere
            BuiltInWorkspace(mode: .photoshop, name: "Essentials", layout: make(
                .photoshop, right: [P.properties, P.layers, P.adjustments, P.paths, P.character, P.paragraph, P.patterns, P.styles, P.history],
                collapsed: [P.paths, P.character, P.paragraph, P.patterns, P.styles], toolBar: true, filmstrip: false)),
            BuiltInWorkspace(mode: .photoshop, name: "Photography", layout: make(
                .photoshop, right: [P.histogram, P.properties, P.layers, P.adjustments, P.paths, P.character, P.paragraph, P.patterns, P.history],
                collapsed: [P.adjustments, P.paths, P.character, P.paragraph, P.patterns], toolBar: true, filmstrip: false)),
            BuiltInWorkspace(mode: .photoshop, name: "Retouch", layout: make(
                .photoshop, right: [P.layers, P.properties, P.history], rightWidth: 270,
                collapsed: [P.history], toolBar: true, filmstrip: false)),
        ]
    }()

    static func builtIn(_ mode: WorkspaceMode, _ name: String) -> WorkspaceLayout? {
        builtIns.first { $0.mode == mode && $0.name == name }?.layout
    }
}

// MARK: - The saved workspaces

/// A workspace the user saved (New Workspace…). `layout` is what Reset goes back to.
public struct CustomWorkspace: Codable, Equatable, Sendable {
    public var mode: WorkspaceMode
    public var name: String
    public var layout: WorkspaceLayout

    public init(mode: WorkspaceMode, name: String, layout: WorkspaceLayout) {
        self.mode = mode; self.name = name; self.layout = layout
    }
}

/// Every workspace and its current state, like Photoshop: changes to the layout persist into the
/// active workspace; switching mode returns to that mode's last workspace as you left it.
public struct WorkspaceStore: Codable, Equatable, Sendable {
    public var mode: WorkspaceMode
    /// The last active workspace of each mode (keyed by mode raw value).
    public var active: [String: String]
    public var custom: [CustomWorkspace]
    /// Each workspace's current layout, keyed by `key(mode, name)`. Missing = its defaults.
    public var states: [String: WorkspaceLayout]

    public init(mode: WorkspaceMode = .lightroom) {
        self.mode = mode
        active = [:]
        custom = []
        states = [:]
    }

    public static func key(_ mode: WorkspaceMode, _ name: String) -> String { mode.rawValue + ":" + name }

    public static func defaultName(_ mode: WorkspaceMode) -> String {
        WorkspaceLayout.builtIns.first { $0.mode == mode }!.name
    }

    /// The active workspace's name in the current mode.
    public var current: String { activeName(in: mode) }

    public func activeName(in mode: WorkspaceMode) -> String {
        if let n = active[mode.rawValue], exists(mode, n) { return n }
        return Self.defaultName(mode)
    }

    public func names(_ mode: WorkspaceMode) -> [String] {
        WorkspaceLayout.builtIns.filter { $0.mode == mode }.map(\.name) + custom.filter { $0.mode == mode }.map(\.name)
    }

    public func exists(_ mode: WorkspaceMode, _ name: String) -> Bool { names(mode).contains(name) }

    public func isBuiltIn(_ mode: WorkspaceMode, _ name: String) -> Bool { WorkspaceLayout.builtIn(mode, name) != nil }

    /// What Reset goes back to.
    public func defaults(_ mode: WorkspaceMode, _ name: String) -> WorkspaceLayout {
        if let b = WorkspaceLayout.builtIn(mode, name) { return b }
        if let c = custom.first(where: { $0.mode == mode && $0.name == name }) { return c.layout }
        return WorkspaceLayout.builtIn(mode, Self.defaultName(mode))!
    }

    public func layout(_ mode: WorkspaceMode, _ name: String) -> WorkspaceLayout {
        var l = states[Self.key(mode, name)] ?? defaults(mode, name)
        l.mode = mode
        return l.normalized()
    }

    /// The layout on screen. Setting it saves into the active workspace.
    public var layout: WorkspaceLayout {
        get { layout(mode, current) }
        set {
            var l = newValue
            l.mode = mode
            states[Self.key(mode, current)] = l
        }
    }

    public mutating func switchMode(_ m: WorkspaceMode) { mode = m }

    /// Activates a workspace of the current mode (or of the mode it belongs to, if named uniquely there).
    @discardableResult
    public mutating func switchTo(_ name: String, mode m: WorkspaceMode? = nil) -> Bool {
        let target = m ?? (exists(mode, name) ? mode : WorkspaceMode.allCases.first { exists($0, name) })
        guard let target, exists(target, name) else { return false }
        mode = target
        active[target.rawValue] = name
        return true
    }

    /// Back to the workspace's defaults (the built-in definition, or how it was saved).
    public mutating func reset(_ name: String? = nil) {
        states[Self.key(mode, name ?? current)] = nil
    }

    /// New Workspace…: saves the current layout as a workspace of the current mode and switches to it.
    /// Saving over an existing custom workspace replaces it; built-in names are refused.
    @discardableResult
    public mutating func saveNew(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isBuiltIn(mode, name) else { return false }
        var l = layout
        l.mode = mode
        custom.removeAll { $0.mode == mode && $0.name == name }
        custom.append(CustomWorkspace(mode: mode, name: name, layout: l))
        states[Self.key(mode, name)] = nil
        active[mode.rawValue] = name
        return true
    }

    /// Deletes a custom workspace of the current mode; built-ins can't be deleted.
    @discardableResult
    public mutating func delete(_ name: String) -> Bool {
        guard custom.contains(where: { $0.mode == mode && $0.name == name }) else { return false }
        custom.removeAll { $0.mode == mode && $0.name == name }
        states[Self.key(mode, name)] = nil
        if active[mode.rawValue] == name { active[mode.rawValue] = nil }
        return true
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public static func decoded(_ data: Data) throws -> WorkspaceStore {
        try JSONDecoder().decode(WorkspaceStore.self, from: data).migrated()
    }

    /// Saved workspaces keep only their mode's panels (Photoshop workspaces from before the modes
    /// had their own panels lose Basic, Tone Curve, Presets…).
    public func migrated() -> WorkspaceStore {
        var s = self
        s.custom = custom.map { c in
            var c = c
            c.layout.mode = c.mode
            c.layout = c.layout.normalized()
            return c
        }
        for (key, l) in states {
            guard let m = key.split(separator: ":", maxSplits: 1).first.flatMap({ WorkspaceMode(rawValue: String($0)) }) else { continue }
            var l = l
            l.mode = m
            s.states[key] = l.normalized()
        }
        return s
    }
}
