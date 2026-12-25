import AppKit
import PhotonCore
import SwiftUI

// Lightroom Classic's right-click menus in Photos mode. Each menu is built as data (`LRMenuItem`),
// so SwiftUI draws it as the context menu and the harness can print it and run an item from it.
// Single keys are shown in the titles, as in the menu bar (LibraryCommands.swift), so they never
// fire as key equivalents.

/// One context-menu entry.
struct LRMenuItem {
    enum Kind {
        case action(@MainActor () -> Void)
        case submenu([LRMenuItem])
        case divider
    }

    var title: String
    var kind: Kind
    var enabled = true
    /// A check mark (nil: not a checkable item).
    var checked: Bool?
    var destructive = false

    static func action(_ title: String, enabled: Bool = true, checked: Bool? = nil, destructive: Bool = false,
                       _ run: @escaping @MainActor () -> Void) -> LRMenuItem {
        LRMenuItem(title: title, kind: .action(run), enabled: enabled, checked: checked, destructive: destructive)
    }

    static func menu(_ title: String, enabled: Bool = true, _ items: [LRMenuItem]) -> LRMenuItem {
        LRMenuItem(title: title, kind: .submenu(items), enabled: enabled)
    }

    static let divider = LRMenuItem(title: "", kind: .divider)

    /// The title without the key in brackets ("Show in Finder  (⌘R)" → "Show in Finder").
    var name: String { title.components(separatedBy: "  (").first ?? title }
}

/// Draws menu items as SwiftUI menu content (a context menu, or a Menu's contents).
struct LRMenuContent: View {
    let items: [LRMenuItem]

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item.kind {
            case .divider: Divider()
            case .submenu(let sub):
                Menu(item.title) { LRMenuContent(items: sub) }.disabled(!item.enabled)
            case .action(let run):
                if let checked = item.checked {
                    Toggle(item.title, isOn: Binding(get: { checked }, set: { _ in run() })).disabled(!item.enabled)
                } else {
                    Button(item.title, role: item.destructive ? .destructive : nil) { run() }.disabled(!item.enabled)
                }
            }
        }
    }
}

extension View {
    /// Lightroom's right-click menu, built when the menu opens.
    ///
    /// AppKit's (`ContextMenuCatcher`), not SwiftUI's `contextMenu`: SwiftUI builds a context
    /// menu's contents on every update of the view, so a menu that reads the model (the
    /// selection, the photo's history) updated its view on every photo switch.
    func lrContextMenu(_ items: @escaping @MainActor () -> [LRMenuItem]) -> some View {
        overlay { ContextMenuCatcher { _ in items() } }
    }
}

/// Where a photo's menu was opened: its place changes the first items a little, as in Lightroom.
enum LRMenuPlace: String { case grid, filmstrip, loupe }

@MainActor
enum LRContextMenu {
    // MARK: Photos (grid cell, filmstrip thumbnail, Loupe)

    /// The photo menu: Lightroom's Library grid menu, the same in the filmstrip and on the Loupe.
    /// Commands act on the selection when the photo is part of it, otherwise on the photo alone.
    static func photo(_ m: LibraryModel, _ item: PhotoItem, place: LRMenuPlace) -> [LRMenuItem] {
        let id = item.id
        let meta = m.metadata(id)
        let inSelection = m.selection.contains(id)
        let count = inSelection ? max(m.selection.count, 1) : 1
        let p = { m.focusForMenu(id) }
        let library = m.module == .library
        var items: [LRMenuItem] = []
        if library, !(place == .loupe && m.viewLayout == .single) {
            items.append(.action("Open in Loupe  (E)") { p(); m.goToLoupe() })
        }
        if library { items.append(.action("Open in Develop  (D)") { p(); m.goToDevelop() }) }
        items.append(.action("Show in Finder  (⌘R)") { p(); m.showInFinder() })
        if item.isVideo {
            let open = VideoSession.shared.id == item.id && VideoSession.shared.info.isPlayable
            items += [
                .divider,
                .action("Capture Frame", enabled: open) { VideoSession.shared.capture() },
                .action("Set Poster Frame", enabled: open) { VideoSession.shared.setPoster() },
            ]
        }
        items += [
            .divider,
            .menu("Edit In", [
                .action("Edit in Compose  (⌘E)", enabled: !item.isVideo) { p(); m.whenSourceReady { DocumentSession.shared.editInPhotoshop(from: m) } },
            ] + EditInMenu.items(m, enabled: !item.isVideo, prepare: p)),
            .action("Enhance…  (⌃⌥I)", enabled: !item.isVideo) { p(); m.openEnhance() },
            .divider,
        ]
        items += ratingFlagLabel(m, prepare: p)
        let stacked = m.canStack ? m.stackPositions[item.id] : nil
        items += [
            .action("Add Keywords…  (⌘K)") { p(); m.keywordSheet = .add },
            .action("Edit Keywords…  (⇧⌘K)") { p(); m.keywordSheet = .edit },
            m.collections.target.map { t in
                .action((t.photos.contains(CollectionLibrary.key(item.id)) ? "Remove from Target Collection “" : "Add to Target Collection “") + t.name + "”  (B)") {
                    p(); _ = m.collections.toggleInTarget(model: m)
                }
            } ?? .action(meta.quick ? "Remove from Quick Collection  (B)" : "Add to Quick Collection  (B)") {
                p(); m.applyLibrary(.toggleQuickCollection)
            },
            CollectionsMenus.goTo(m, item),
            .divider,
            .menu("Stacking", [
                .action("Group into Stack  (⌘G)", enabled: m.canStack && count > 1) { p(); m.stack(.group) },
                .action("Unstack  (⇧⌘G)", enabled: stacked != nil) { p(); m.stack(.unstack) },
                .action("Remove from Stack", enabled: stacked != nil) { p(); m.stack(.remove) },
                .action("Split Stack", enabled: (stacked?.index ?? 1) > 1 || (count > 1 && m.canStack(.split))) { p(); m.stack(.split) },
                .divider,
                .action("Collapse / Expand Stack  (S)", enabled: stacked != nil) { p(); m.stack(.toggle) },
                .action("Collapse All Stacks", enabled: m.canStack(.collapseAll)) { p(); m.stack(.collapseAll) },
                .action("Expand All Stacks", enabled: m.canStack(.expandAll)) { p(); m.stack(.expandAll) },
                .divider,
                .action("Move to Top of Stack  (⇧S)", enabled: (stacked?.index ?? 1) > 1) { p(); m.stack(.moveToTop) },
                .action("Move Up in Stack  (⇧[)", enabled: (stacked?.index ?? 1) > 1) { p(); m.stack(.moveUp) },
                .action("Move Down in Stack  (⇧])", enabled: stacked.map { $0.index < $0.count } ?? false) { p(); m.stack(.moveDown) },
                .divider,
                .action("Auto-Stack by Capture Time…", enabled: m.canStack && m.items.count > 1) { p(); m.openAutoStack() },
            ]),
            .menu("Metadata Presets", MetadataPresetList.shared.presets.map { q in .action(q.name) { p(); m.applyMetadataPreset(q) } }
                + (MetadataPresetList.shared.presets.isEmpty ? [] : [.divider]) + [.action("Edit Metadata Presets…") { MetadataPresetList.shared.editing = true }]),
            gps(m, item, prepare: p, count: count),
            .action("Create Virtual Copy  (⌘')") { p(); m.whenSourceReady { m.createVirtualCopy() } },
            .divider,
            .menu("Develop Settings", developSettings(m, prepare: p, count: count)),
            .divider,
            .action("Rotate Left (CCW)  (⌘[)", enabled: !item.isVideo) { p(); m.whenSourceReady { m.rotate(clockwise: false) } },
            .action("Rotate Right (CW)  (⌘])", enabled: !item.isVideo) { p(); m.whenSourceReady { m.rotate(clockwise: true) } },
            .divider,
            .menu("Export", [
                .action("Export…  (⇧⌘E)") { p(); m.exportSheet = true },
                .action("Export with Previous  (⌥⇧⌘E)") { p(); m.exportWithPrevious() },
            ]),
            .divider,
        ]
        // Delete takes photos out of the collection shown, as in Lightroom; the Trash is asked for by name
        let published = m.publish.shown(m)
        if published != nil {
            items += [
                .action("Mark as Up-To-Date") { p(); m.publish.mark(current: true, m) },
                .action("Mark to Republish") { p(); m.publish.mark(current: false, m) },
                .divider,
            ]
        }
        let inCollection = m.collections.activeCollection?.kind == .collection || published?.kind == .collection
        if inCollection { items.append(.action(published == nil ? "Remove from Collection  (Delete)" : "Remove from Published Folder  (Delete)") { p(); _ = m.collections.removeSelectedFromActive(model: m) }) }
        items += [
            .action((count > 1 ? "Remove Photos…" : "Remove Photo…") + (inCollection ? "" : "  (Delete)")) { p(); m.confirmRemovePhotos() },
        ]
        return items
    }

    /// GPS ▸: the Map module's, on any photo.
    private static func gps(_ m: LibraryModel, _ item: PhotoItem, prepare p: @escaping @MainActor () -> Void, count: Int) -> LRMenuItem {
        let s = MapSession.shared, has = m.location(item) != nil
        return .menu("GPS", [
            .action("Show on Map", enabled: has) { p(); m.showOnMap(item) },
            .action("Copy GPS Coordinates", enabled: has) { p(); s.copy(m) },
            .action("Paste GPS Coordinates", enabled: s.copied != nil) { p(); s.paste(m) },
            .action("Delete GPS Coordinates", enabled: has || count > 1) { p(); s.remove(m) },
        ])
    }

    /// Set Flag ▸, Set Rating ▸, Set Color Label ▸ (also the Photo menu's).
    static func ratingFlagLabel(_ m: LibraryModel, prepare: @escaping @MainActor () -> Void = {}) -> [LRMenuItem] {
        func apply(_ e: LibraryEdit) -> @MainActor () -> Void { { prepare(); m.applyLibrary(e) } }
        let labels: [LRMenuItem] = [(ColorLabel.red, "6"), (.yellow, "7"), (.green, "8"), (.blue, "9")].map { l, key in
            .action("\(l.label)  (\(key))", apply(.toggleLabel(l)))
        }
        return [
            .menu("Set Flag", [
                .action("Flagged  (P)", apply(.flag(.pick))),
                .action("Unflagged  (U)", apply(.flag(.none))),
                .action("Rejected  (X)", apply(.flag(.reject))),
                .divider,
                .action("Toggle Flagged Status  (`)", apply(.togglePick)),
                .action("Increase Flag Status  (⌘↑)", apply(.raiseFlag)),
                .action("Decrease Flag Status  (⌘↓)", apply(.lowerFlag)),
            ]),
            .menu("Set Rating", [.action("None  (0)", apply(.rating(0)))]
                + (1...5).map { n in .action("\(String(repeating: "★", count: n))  (\(n))", apply(.rating(n))) }
                + [.divider, .action("Increase Rating  (])", apply(.raiseRating)), .action("Decrease Rating  ([)", apply(.lowerRating))]),
            .menu("Set Color Label", labels + [.action(ColorLabel.purple.label, apply(.toggleLabel(.purple))), .divider,
                                               .action("None", apply(.label(.none)))]),
        ]
    }

    /// Develop Settings ▸: presets, Auto, Copy / Paste / Previous / Sync, Reset.
    static func developSettings(_ m: LibraryModel, prepare p: @escaping @MainActor () -> Void, count: Int) -> [LRMenuItem] {
        func presetItems(_ list: [Preset]) -> [LRMenuItem] {
            list.map { preset in .action(preset.name) { p(); m.changeTargets(label: preset.name) { preset.apply(to: $0) } } }
        }
        let user = PresetLibrary.shared.presets
        var items: [LRMenuItem] = [.menu("Photon Presets", presetItems(Preset.builtIns))]
        if !user.isEmpty { items.append(.menu("User Presets", presetItems(user))) }
        items += [
            .divider,
            .action("Auto Settings  (⌘U)") { p(); m.whenSourceReady { m.autoTone() } },
            .action("Auto White Balance  (⇧⌘U)") { p(); m.autoWhiteBalance() },
            .action(m.edit.light.isMonochrome ? "Convert to Color  (V)" : "Convert to Black & White  (V)") {
                p(); m.whenSourceReady { m.toggleBlackAndWhite() }
            },
            .divider,
            .action("Copy Settings…  (⇧⌘C)") { p(); m.settingsSheet = .copy },
            .action("Paste Settings  (⌘V)", enabled: m.canPaste) { p(); m.pasteSettings() },
            .action("Paste Settings from Previous  (⌥⌘V)", enabled: m.previousID != nil) { p(); m.pasteFromPrevious() },
            .action("Sync Settings…  (⇧⌘S)", enabled: count > 1) { p(); m.settingsSheet = .sync },
            .divider,
            .action("Copy After's Settings to Before  (⌥⇧⌘←)") { p(); m.copyAfterToBefore() },
            .action("Copy Before's Settings to After  (⌥⇧⌘→)") { p(); m.copyBeforeToAfter() },
            .action("Swap Before and After Settings  (⌥⇧⌘↑)") { p(); m.swapBeforeAndAfter() },
            .divider,
            .action("Reset  (⇧⌘R)") { p(); m.changeTargets(label: "Reset") { _ in EditSettings() } },
        ]
        return items
    }

    // MARK: The Loupe's background

    /// Right-click round the photo: Lightroom's Background Options.
    static func background() -> [LRMenuItem] {
        LoupeBackground.allCases.map { b in
            .action(b.label, checked: LoupeBackground.current == b) { LoupeBackground.current = b }
        }
    }

    // MARK: Develop panels

    /// A preset row. Photon's own presets can only be applied; the user's can be changed too.
    static func preset(_ m: LibraryModel, _ preset: Preset, rename: @escaping @MainActor () -> Void,
                       delete: @escaping @MainActor () -> Void) -> [LRMenuItem] {
        var items: [LRMenuItem] = [
            .action("Apply") { m.applyPreset(preset) },
            .action("Apply to Selected Photos", enabled: m.selection.count > 1) {
                m.changeTargets(label: preset.name) { preset.apply(to: $0) }
            },
        ]
        guard !preset.isBuiltIn else { return items }
        let library = PresetLibrary.shared
        items += [
            .divider,
            .action("Update with Current Settings") {
                let updated = Preset(name: preset.name, from: m.edit, groups: preset.groups, id: preset.id, folder: preset.folder)
                if let err = library.perform({ try $0.update(updated) }) { m.alert = "Couldn't update the preset. \(err)" }
            },
            .action("Rename…", rename),
            .menu("Move to Group", library.userGroups.map { g in
                .action(g, checked: (preset.folder ?? PresetFolders.userPresets) == g) {
                    if let err = library.perform({ try $0.move(preset.id, toFolder: g) }) { m.alert = "Couldn't move the preset. \(err)" }
                }
            }),
            .action("Show in Finder") {
                guard let url = library.store.url(of: preset.id) else { return }
                if LRSystem.harness { print("show preset in finder:", url.lastPathComponent); return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            },
            .action("Export…") { exportPreset(preset, library: library, model: m) },
            .divider,
            .action("Delete…", destructive: true, delete),
        ]
        return items
    }

    /// Saves a copy of a user preset's file where the user chooses.
    private static func exportPreset(_ preset: Preset, library: PresetLibrary, model: LibraryModel) {
        guard let url = library.store.url(of: preset.id) else { return }
        if LRSystem.harness { print("export preset:", url.lastPathComponent); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            guard !SafeFiles.same(url, dest) else { return }        // the preset's own file
            try SafeFiles.replacing(dest) { try FileManager.default.copyItem(at: url, to: $0) }
        } catch {
            model.alert = "Couldn't export the preset. \(error.localizedDescription)"
        }
    }

    /// A snapshot row.
    static func snapshot(_ m: LibraryModel, _ id: UUID, delete: @escaping @MainActor () -> Void) -> [LRMenuItem] {
        [
            .action("Apply") { m.applySnapshot(id) },
            .action("Rename") { m.renamingSnapshot = id },
            .action("Update with Current Settings") { m.updateSnapshot(id) },
            .divider,
            .action("Delete…", destructive: true, delete),
        ]
    }

    /// A History step (`index` 0 = the photo as opened).
    static func history(_ m: LibraryModel, step index: Int, count: Int) -> [LRMenuItem] {
        [
            .action("Copy History Step Settings to Before") { m.copyHistoryStepToBefore(index) },
            .divider,
            .action("Clear History Above This Step", enabled: index < count - 1) { m.clearHistory(above: index) },
            .action("Clear All") { m.clearHistory() },
        ]
    }

    /// A group header in the Presets panel: Lightroom's Rename / Delete Group, and Manage Presets.
    static func presetGroup(_ m: LibraryModel, _ name: String, builtIn: Bool, rename: @escaping @MainActor () -> Void,
                            delete: @escaping @MainActor () -> Void, manage: @escaping @MainActor () -> Void) -> [LRMenuItem] {
        var items: [LRMenuItem] = []
        if !builtIn {
            items += [.action("Rename…", enabled: name != PresetFolders.userPresets, rename),
                      .action("Delete Group…", destructive: true, delete),
                      .divider]
        }
        items += [
            .action("Hide Group") {
                if let err = PresetLibrary.shared.perform({ try $0.setFolder(name, hidden: true) }) { m.alert = err }
            },
            .action("Manage Presets…", manage),
        ]
        return items
    }

    /// A mask (adjustment layer) row in the Layers panel.
    static func layer(_ m: LibraryModel, _ layer: Layer, rename: @escaping @MainActor () -> Void) -> [LRMenuItem] {
        let id = layer.id
        return [
            .action("Rename…") { m.selectedLayerID = id; rename() },
            .action("Duplicate") { m.selectedLayerID = id; m.duplicateSelectedLayer() },
            .action("Duplicate and Invert", enabled: layer.mask != nil) {
                m.selectedLayerID = id
                m.duplicateSelectedLayer()
                if let copy = m.selectedLayer { m.setMask(copy.id) { $0.invert.toggle() } }
            },
            .action("Invert Mask", enabled: layer.mask != nil) { m.setMask(id) { $0.invert.toggle() } },
        ] + (layer.mask == nil ? [] : [intersect(m, id)]) + [
            .action(layer.visible ? "Hide" : "Show") { m.updateLayer(id) { $0.visible.toggle() } },
            .divider,
            .action("Delete", destructive: true) { m.selectedLayerID = id; m.deleteSelectedLayer() },
        ]
    }

    /// Intersect Mask With ▸ Lightroom's list.
    private static func intersect(_ m: LibraryModel, _ id: UUID) -> LRMenuItem {
        let groups = MaskIntersections.groups(m, id).map { $0.map { pick in LRMenuItem.action(pick.title) { pick.run() } } }
        return .menu("Intersect Mask With", Array(groups.joined(separator: [.divider])))
    }

    /// Right-click a mask pin (Lightroom): the mask's own commands, and Show Pins.
    static func maskPin(_ m: LibraryModel, _ layer: Layer) -> [LRMenuItem] {
        let id = layer.id
        return [
            .action("Duplicate") { m.selectedLayerID = id; m.duplicateSelectedLayer() },
            .action("Duplicate and Invert") {
                m.selectedLayerID = id
                m.duplicateSelectedLayer()
                if let copy = m.selectedLayer { m.setMask(copy.id) { $0.invert.toggle() } }
            },
            .action("Invert") { m.selectedLayerID = id; m.setMask(id) { $0.invert.toggle() } },
            intersect(m, id),
            .action(layer.visible ? "Hide" : "Show") { m.updateLayer(id) { $0.visible.toggle() } },
            .divider,
            .menu("Show Pins", PinVisibility.allCases.map { v in .action(v.label, checked: m.pinVisibility == v) { m.pinVisibility = v } }),
            .divider,
            .action("Delete", destructive: true) { m.selectedLayerID = id; m.deleteSelectedLayer() },
        ]
    }

    /// The Histogram: info under it and the clipping warning.
    static func histogram(_ m: LibraryModel) -> [LRMenuItem] {
        let info = UserDefaults.standard.object(forKey: HistogramOptions.showInfoKey) as? Bool ?? true
        return [
            .action("Show Info", checked: info) { UserDefaults.standard.set(!info, forKey: HistogramOptions.showInfoKey) },
            .action("Show Clipping  (J)", checked: m.showClipping) { m.showClipping.toggle() },
        ]
    }
}

enum HistogramOptions {
    static let showInfoKey = "lr.histogram.showInfo"
}

/// Lightroom's Loupe background colours (right-click outside the photo).
enum LoupeBackground: Int, CaseIterable {
    case black, darkGray, mediumGray, lightGray, white

    static let key = "lr.loupeBackground"

    var label: String { ["Black", "Dark Gray", "Medium Gray", "Light Gray", "White"][rawValue] }
    var color: Color {
        switch self {
        case .black: .black
        case .darkGray: Color(red: 0.09, green: 0.09, blue: 0.1)
        case .mediumGray: Color(white: 0.24)
        case .lightGray: Color(white: 0.55)
        case .white: .white
        }
    }

    /// sRGB components for the Metal preview.
    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .black: (0, 0, 0)
        case .darkGray: (0.09, 0.09, 0.1)
        case .mediumGray: (0.24, 0.24, 0.24)
        case .lightGray: (0.55, 0.55, 0.55)
        case .white: (1, 1, 1)
        }
    }

    static var current: LoupeBackground {
        get { LoupeBackground(rawValue: UserDefaults.standard.object(forKey: key) as? Int ?? 1) ?? .darkGray }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

extension LibraryModel {
    /// A click on a grid cell's flag or stars: that photo alone, as in Lightroom.
    func applyLibrary(_ edit: LibraryEdit, to item: PhotoItem) {
        guard isolatedPhoto == nil else { return }
        let after = edit.apply(to: metadata(item.id))
        if let failure = changeMarks([(item, after)], name: edit.name) { alert = failure }
        catalog.showToast(edit.message(result: after, count: 1))
        keepCurrentVisible()
    }

    /// A context menu acts on the photo it was opened on: the selection stays when that photo is
    /// part of it (the photo becomes the current one), otherwise the photo alone is selected.
    func focusForMenu(_ id: URL) {
        if selection.contains(id) {
            guard currentID != id else { return }
            let kept = selection
            select(id)
            selection = kept
        } else {
            select(id)
        }
    }

    /// Runs `body` once the current photo's pixels are loaded (a menu command on a photo that
    /// wasn't current waits for it), or gives up after a few seconds.
    func whenSourceReady(_ body: @escaping @MainActor () -> Void) {
        let id = currentID
        if source != nil, source?.url == current?.master { body(); return }
        Task { @MainActor in
            for _ in 0..<100 {
                if currentID != id { return }
                if source != nil, source?.url == current?.master { body(); return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// The harness's view of the menus: printing them and running an item by its path.
@MainActor
enum LRMenuDump {
    static func lines(_ items: [LRMenuItem], depth: Int = 0) -> [String] {
        let pad = String(repeating: "  ", count: depth)
        return items.flatMap { item -> [String] in
            let off = item.enabled ? "" : " (disabled)"
            let check = item.checked.map { $0 ? "[x] " : "[ ] " } ?? ""
            switch item.kind {
            case .divider: return [pad + "---"]
            case .action: return [pad + check + item.title + off]
            case .submenu(let sub): return [pad + item.title + " ▸" + off] + lines(sub, depth: depth + 1)
            }
        }
    }

    /// The item at a path of names ("Set Rating", "★★★"), matched without the key in brackets.
    static func find(_ items: [LRMenuItem], path: [String]) -> LRMenuItem? {
        guard let head = path.first, let item = items.first(where: { $0.name == head || $0.title == head }) else { return nil }
        if path.count == 1 { return item }
        if case .submenu(let sub) = item.kind { return find(sub, path: Array(path.dropFirst())) }
        return nil
    }

    /// Runs the action at `path`; false if there is none or it's disabled.
    @discardableResult
    static func run(_ items: [LRMenuItem], path: [String]) -> Bool {
        guard let item = find(items, path: path), item.enabled, case .action(let run) = item.kind else { return false }
        run()
        return true
    }
}

enum LRMouse {
    /// A right-click, or a ⌃-click (the Mac's other way to ask for the context menu).
    static func isContextClick(_ e: NSEvent?) -> Bool {
        guard let e else { return false }
        switch e.type {
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp: return true
        case .leftMouseDown: return e.modifierFlags.contains(.control) && !e.modifierFlags.contains(.option)
        default: return false
        }
    }
}

/// The same menus for AppKit views (the Loupe's Metal view builds its menu at the click).
@MainActor
enum LRMenuNS {
    static func menu(_ items: [LRMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item.kind {
            case .divider: menu.addItem(.separator())
            case .submenu(let sub):
                let mi = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                mi.submenu = self.menu(sub)
                mi.isEnabled = item.enabled
                menu.addItem(mi)
            case .action(let run):
                let target = Action(run)
                let mi = NSMenuItem(title: item.title, action: #selector(Action.fire), keyEquivalent: "")
                mi.target = target
                mi.representedObject = target            // the target is weak: this keeps it
                mi.isEnabled = item.enabled
                if let c = item.checked { mi.state = c ? .on : .off }
                menu.addItem(mi)
            }
        }
        return menu
    }

    final class Action: NSObject {
        let run: @MainActor () -> Void
        init(_ run: @escaping @MainActor () -> Void) { self.run = run }
        @objc func fire() { MainActor.assumeIsolated { run() } }
    }
}

/// An invisible AppKit view over a SwiftUI view that answers right-clicks and ⌃-clicks only, with
/// a menu built for where the click landed (a curve point, a histogram region). Every other click
/// goes through to the view underneath.
struct ContextMenuCatcher: NSViewRepresentable {
    /// The menu for a click at this point (top-left origin, in the view's points); nil: none here.
    let items: @MainActor (CGPoint) -> [LRMenuItem]?

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ v: CatcherView, context: Context) { v.items = items }

    final class CatcherView: NSView {
        var items: (@MainActor (CGPoint) -> [LRMenuItem]?)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard LRMouse.isContextClick(NSApp.currentEvent) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let p = convert(event.locationInWindow, from: nil)
            guard let list = items?(CGPoint(x: p.x, y: p.y)), !list.isEmpty else { return nil }
            return LRMenuNS.menu(list)
        }

        override func mouseDown(with event: NSEvent) {
            if let m = menu(for: event) { m.open(with: event, for: self) }
        }
    }
}
