import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Photoshop's Swatches panel (Window ▸ Swatches): recent colours, then the swatches in folders. Click
// sets the foreground colour, ⌘- or ⌥-click the background; double-click renames; drag to reorder, or
// onto a shape, type or fill layer. .aco and .ase files come in and go out through the panel menu.

@MainActor @Observable
final class SwatchesPanelModel {
    static let shared = SwatchesPanelModel()
    private(set) var sheet = SwatchLibrary.shared.sheet
    /// The swatch or group New Swatch goes by, and that Delete, Rename and Export act on.
    var selected: UUID?
    var search = ""
    /// Folders that are closed.
    var folded: Set<UUID> = []
    var look = PresetLook.saved("ps.swatches.look") { didSet { look.save("ps.swatches.look") } }
    var showsRecents = true

    func reload() {
        let s = SwatchLibrary.shared.sheet
        // the default set isn't on disk yet: keep this run's copy of it
        if s != sheet { sheet = s }
    }

    func change(_ body: (inout SwatchSheet) -> Void) {
        do { try SwatchLibrary.shared.change(body) } catch { DocumentSession.shared.alert = error.localizedDescription }
        reload()
    }

    /// The group new swatches go in: the selected one, or the selected swatch's.
    var targetGroup: UUID? { selected.flatMap { sheet.group($0)?.id ?? sheet.group(of: $0)?.id } }
    var nextName: String {
        let taken = Set(sheet.all.map(\.name))
        return (1...).lazy.map { "Swatch \($0)" }.first { !taken.contains($0) }!
    }

    /// New Swatch: the foreground colour unless it's given one.
    func add(_ c: RGB? = nil, name: String? = nil) {
        let n = name?.trimmingCharacters(in: .whitespaces) ?? "", s = Swatch(n.isEmpty ? nextName : n, c ?? DocumentSession.shared.foreground), g = targetGroup
        change { $0.add(s, to: g) }
        selected = s.id
    }

    func addGroup(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces), g = SwatchGroup(n.isEmpty ? "Group \(sheet.groups.count + 1)" : n)
        change { $0.groups.append(g) }
        selected = g.id
    }

    func delete(_ id: UUID) {
        change { $0.remove(id) }
        if selected == id { selected = nil }
    }

    /// Delete, asking first for a group with swatches in it: there's no undo for the panel.
    func askDelete(_ id: UUID) {
        if let g = sheet.group(id), !g.swatches.isEmpty, !PresetAlert.deletesGroup(g.name) { return }
        delete(id)
    }

    func name(_ id: UUID) -> String? { sheet.group(id)?.name ?? sheet.swatch(id)?.name }

    /// A click on a swatch (or a recent colour).
    func use(_ c: RGB, background: Bool) {
        if background { DocumentSession.shared.background = c } else { DocumentSession.shared.foreground = c }
        PaintSettings.shared.remember(c)
    }

    /// A drag let go over a swatch, a folder, or below them all.
    func drop(on target: UUID?) -> Bool {
        defer { PresetDrag.item = nil }
        switch PresetDrag.item {
        case .swatch(let id), .swatchGroup(let id): change { $0.move(id, before: target) }
        case .color(let c):
            let s = Swatch(nextName, c)
            change { $0.add(s); if target != nil { $0.move(s.id, before: target) } }
        default: return false
        }
        return true
    }

    // MARK: Files

    func importFiles(_ urls: [URL]) {
        for u in urls {
            do { try SwatchLibrary.shared.importFile(u) } catch { DocumentSession.shared.alert = "Couldn't import “\(u.lastPathComponent)”: \(error.localizedDescription)" }
        }
        reload()
    }

    /// What an export writes: the selected group or swatch, else everything.
    var exported: SwatchSheet {
        guard let id = selected else { return sheet }
        if let g = sheet.group(id) { return SwatchSheet(groups: [g]) }
        return sheet.swatch(id).map { SwatchSheet(loose: [$0]) } ?? sheet
    }

    func export(to url: URL, as f: SwatchFile.Format) {
        do { try SwatchFile.write(exported, to: url, as: f) } catch { DocumentSession.shared.alert = "Couldn't export the swatches: \(error.localizedDescription)" }
    }

    func askImport() {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = SwatchFile.Format.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
        p.allowsMultipleSelection = true
        p.prompt = "Import"
        if p.runModal() == .OK { importFiles(p.urls) }
    }

    func askExport(_ f: SwatchFile.Format) {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: f.rawValue)].compactMap { $0 }
        p.nameFieldStringValue = (selected.flatMap(name) ?? "Swatches") + "." + f.rawValue
        if p.runModal() == .OK, let u = p.url { export(to: u, as: f) }
    }
}

struct SwatchesPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = SwatchesPanelModel.shared
    @State private var prompt: Prompt?

    enum Prompt: Hashable, Identifiable { case swatch, group, rename(UUID); var id: Self { self } }

    var body: some View {
        PanelSection(title: "Swatches", accessory: AnyView(menu)) {
            let sheet = model.sheet.filtered(model.search), searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
            VStack(alignment: .leading, spacing: 6) {
                if model.showsRecents { recents }
                PresetSearchField(prompt: "Search Swatches", text: $model.search)
                if searching, sheet.all.isEmpty { Text("No swatches match.").font(.system(size: 11)).foregroundStyle(.secondary) }
                ForEach(sheet.groups) { g in
                    let open = searching || !model.folded.contains(g.id)
                    folder(g, open: open)
                    if open, !g.swatches.isEmpty { tiles(g.swatches).padding(.leading, 12) }
                }
                tiles(sheet.loose)
                buttons
            }
            .popover(item: $prompt) { p in
                PresetNamePrompt(title: title(p), name: startName(p)) { n in
                    prompt = nil
                    guard let n else { return }
                    switch p {
                    case .swatch: model.add(name: n)
                    case .group: model.addGroup(n)
                    case .rename(let id): model.change { $0.rename(id, to: n) }
                    }
                }
            }
        }
        .onAppear { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reload() }     // photon-cli may have changed them
    }

    private func title(_ p: Prompt) -> String {
        switch p { case .swatch: "New Swatch"; case .group: "New Group"; case .rename(let id): model.sheet.group(id) == nil ? "Rename Swatch" : "Rename Group" }
    }
    private func startName(_ p: Prompt) -> String {
        switch p { case .swatch: model.nextName; case .group: "Group \(model.sheet.groups.count + 1)"; case .rename(let id): model.name(id) ?? "" }
    }

    // MARK: Parts

    private var menu: some View {
        PresetPanelMenu {
            Button("New Swatch Preset…") { prompt = .swatch }
            Button("New Swatch Group…") { prompt = .group }
            Button("Rename Swatch…") { if let id = model.selected { prompt = .rename(id) } }.disabled(model.selected.flatMap(model.name) == nil)
            Button("Delete Swatch") { if let id = model.selected { model.askDelete(id) } }.disabled(model.selected.flatMap(model.name) == nil)
            Divider()
            PresetLookItems(look: $model.look)
            Divider()
            Toggle("Show Recents", isOn: $model.showsRecents)
            Divider()
            Button("Append Default Swatches") { model.change { $0.append(.standard, name: "Swatches") } }
            Button("Import Swatches…") { model.askImport() }
            Button("Export Selected Swatches…") { model.askExport(.aco) }.disabled(model.sheet.all.isEmpty)
            Button("Export Swatches for Exchange…") { model.askExport(.ase) }.disabled(model.sheet.all.isEmpty)
        }
    }

    private var recents: some View {
        HStack(spacing: 2) {
            ForEach(Array(PaintSettings.shared.recentColors.prefix(12).enumerated()), id: \.offset) { _, c in
                chip(c, 16).help("Recent: #" + PSColorMath.hex(c)).onTapGesture { model.use(c, background: wantsBackground) }
                    .onDrag { PresetDrag.start(.color(c)) }
            }
            if PaintSettings.shared.recentColors.isEmpty { Text("Recent colors show here").font(.system(size: 10)).foregroundStyle(.tertiary) }
        }
        .frame(height: 16)
    }

    private var wantsBackground: Bool {
        let m = NSApp.currentEvent?.modifierFlags ?? []
        return m.contains(.command) || m.contains(.option)
    }

    private func folder(_ g: SwatchGroup, open: Bool) -> some View {
        PresetFolderRow(name: g.name, open: open, selected: model.selected == g.id, click: {
            model.selected = g.id
            if !model.folded.insert(g.id).inserted { model.folded.remove(g.id) }
        }, rename: { prompt = .rename(g.id) })
        .contextMenu {
            Button("Rename Group…") { prompt = .rename(g.id) }
            Button("Delete Group") { model.askDelete(g.id) }
        }
        .onDrag { PresetDrag.start(.swatchGroup(g.id)) }
        .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: g.id) }
    }

    private func chip(_ c: RGB, _ side: CGFloat) -> some View {
        Rectangle().fill(Color(layer: c)).frame(width: side, height: side)
            .overlay(Rectangle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .contentShape(Rectangle())
    }

    @ViewBuilder private func tiles(_ list: [Swatch]) -> some View {
        let l = model.look, side: CGFloat = l.isLarge ? 32 : 16
        if l.isList {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(list) { s in
                    tile(s, HStack(spacing: 7) { chip(s.color, l.isLarge ? 28 : 15); Text(s.name).font(.system(size: 11)).lineLimit(1); Spacer(minLength: 0) }
                        .padding(2).background(model.selected == s.id ? DocLayerRow.selection : .clear).contentShape(Rectangle()))
                }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: side, maximum: side), spacing: 2)], alignment: .leading, spacing: 2) {
                ForEach(list) { s in
                    tile(s, chip(s.color, side).overlay(Rectangle().strokeBorder(Color.white, lineWidth: model.selected == s.id ? 1.5 : 0)))
                }
            }
        }
    }

    private func tile<V: View>(_ s: Swatch, _ v: V) -> some View {
        v.help(s.name + "  (click: foreground, ⌘-click: background)")
            .accessibilityLabel(s.name)
            .suiteSpot(s.name)
            .onTapGesture {
                model.selected = s.id
                if NSApp.currentEvent?.clickCount == 2 { prompt = .rename(s.id) } else { model.use(s.color, background: wantsBackground) }
            }
            .contextMenu {
                Button("New Swatch…") { model.selected = s.id; prompt = .swatch }
                Button("Rename Swatch…") { prompt = .rename(s.id) }
                Button("Delete Swatch") { model.delete(s.id) }
            }
            .onDrag { PresetDrag.start(.swatch(s.id)) }
            .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: s.id) }
    }

    private var buttons: some View {
        HStack(spacing: 9) {
            Spacer()
            PresetPanelButton(icon: "folder", help: "Create new group") { prompt = .group }
            PresetPanelButton(icon: "plus.square", help: "Create new swatch from the foreground color (⌥-click: without asking for a name)") {
                if NSApp.currentEvent?.modifierFlags.contains(.option) == true { model.add() } else { prompt = .swatch }
            }
            PresetPanelButton(icon: "trash", help: "Delete swatch", off: model.selected.flatMap(model.name) == nil) { if let id = model.selected { model.askDelete(id) } }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: nil) }        // below everything: out of the folders
    }
}
