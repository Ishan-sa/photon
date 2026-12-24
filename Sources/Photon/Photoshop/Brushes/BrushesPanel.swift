import AppKit
import CoreImage
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Window ▸ Brushes: the brushes in groups, with the size, the recent ones and a search above them. Click
// picks one, double-click renames; drag to reorder. .abr files come in and go out through the panel menu.
// The right-click picker and the options bar's show the same list.

@MainActor @Observable final class BrushesPanelModel {
    static let shared = BrushesPanelModel()
    /// The brush or group New Brush goes by, and that Delete, Rename and Export act on.
    var selected: UUID?
    var search = ""
    /// Groups that are closed.
    var folded: Set<UUID> = []
    /// What the rows show (the panel menu).
    var showsName = true
    var showsStroke = true
    var showsTip = true
    var showsRecents = true

    private var sheet: BrushSheet { BrushShelf.shared.sheet }

    /// The group new brushes go in: the selected one, or the selected brush's.
    var targetGroup: UUID? { selected.flatMap { sheet.group($0)?.id ?? sheet.group(of: $0)?.id } }
    var nextName: String {
        let taken = Set(sheet.all.map(\.name))
        return (1...).lazy.map { "Brush \($0)" }.first { !taken.contains($0) }!
    }
    func name(_ id: UUID) -> String? { sheet.group(id)?.name ?? sheet.brush(id)?.name }

    /// New Brush Preset: the brush in hand.
    func add(name: String, size: Bool = true, tool: Bool = false, color: Bool = false) {
        let s = DocumentSession.shared, n = name.trimmingCharacters(in: .whitespaces)
        let p = BrushPreset(n.isEmpty ? nextName : n, Brushes.shared.settings, keepsSize: size,
                            tool: tool ? BrushToolOptions(opacity: s.brushOpacity / 100, flow: s.brushFlow / 100, mode: PaintSettings.shared.brushMode.blend) : nil,
                            color: color ? s.foreground : nil)
        add(p)
    }

    /// Adds a brush to the selected group and picks it.
    func add(_ p: BrushPreset) {
        let g = targetGroup
        guard BrushShelf.shared.change({ $0.add(p, to: g) }) else { return }
        selected = p.id
        Brushes.shared.choose(p, remember: false)
    }

    func addGroup(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces), g = BrushGroup(n.isEmpty ? "Group \(sheet.groups.count + 1)" : n)
        if BrushShelf.shared.change({ $0.groups.append(g) }) { selected = g.id }
    }

    func rename(_ id: UUID, to n: String) { BrushShelf.shared.change { $0.rename(id, to: n) } }

    func delete(_ id: UUID) {
        BrushShelf.shared.change { $0.remove(id) }
        if selected == id { selected = nil }
    }

    /// Delete, asking first for a group with brushes in it: there's no undo for the panel.
    func askDelete(_ id: UUID) {
        if let g = sheet.group(id), !g.brushes.isEmpty, !PresetAlert.deletesGroup(g.name) { return }
        delete(id)
    }

    func pick(_ p: BrushPreset) {
        selected = p.id
        Brushes.shared.choose(p)
    }

    /// A drag let go over a brush, a group, or below them all.
    func drop(on target: UUID?) -> Bool {
        defer { PresetDrag.item = nil }
        guard case .brush(let id) = PresetDrag.item else { return false }
        return BrushShelf.shared.change { $0.move(id, before: target) }
    }

    // MARK: Files

    /// What an export writes: the selected group or brush, else everything.
    var exported: BrushSheet {
        guard let id = selected else { return sheet }
        if let g = sheet.group(id) { return BrushSheet(groups: [g]) }
        return sheet.brush(id).map { BrushSheet(loose: [$0]) } ?? sheet
    }

    func importFiles(_ urls: [URL], replacing: Bool = false) {
        var replacing = replacing
        for u in urls { if PresetFiles.load(brushes: u, replacing: replacing) { replacing = false } }
    }

    func export(to url: URL) {
        do { try BrushFile.write(exported, to: url) } catch { DocumentSession.shared.alert = "Couldn't export the brushes: \(error.localizedDescription)" }
    }

    func askImport(replacing: Bool = false) {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "abr")].compactMap { $0 }
        p.allowsMultipleSelection = true
        p.prompt = replacing ? "Replace" : "Import"
        if p.runModal() == .OK { importFiles(p.urls, replacing: replacing) }
    }

    func askExport() {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: "abr")].compactMap { $0 }
        p.nameFieldStringValue = (selected.flatMap(name) ?? "Brushes") + ".abr"
        if p.runModal() == .OK, let u = p.url { export(to: u) }
    }

    /// Restore Default Brushes: Photon's own set in place of everything, or after it.
    func restoreDefaults() {
        if !CommandLine.arguments.contains("--harness") {
            let a = NSAlert()
            a.messageText = "Replace the current brushes with the default brushes?"
            a.informativeText = "Export the ones you want to keep first, or append the default brushes instead."
            a.addButton(withTitle: "Replace"); a.addButton(withTitle: "Append"); a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn: BrushShelf.shared.change { $0.append(.standard, name: "Brushes") }; return
            default: return
            }
        }
        BrushShelf.shared.change { $0 = .standard }
        selected = nil
    }
}

/// Brush and gradient files handed to Photon: opened, dropped anywhere, or imported from a panel.
@MainActor enum PresetFiles {
    /// Loads the preset files among `urls`; the rest come back.
    static func take(_ urls: [URL]) -> [URL] {
        urls.filter { u in
            switch u.pathExtension.lowercased() {
            case "abr": load(brushes: u); return false
            case "grd": load(gradients: u); return false
            default: return true
            }
        }
    }

    @discardableResult
    static func load(brushes u: URL, replacing: Bool = false) -> Bool {
        do {
            let c = try BrushLibrary.shared.importFile(u, replacing: replacing)
            BrushShelf.shared.reload()
            BrushesPanelModel.shared.search = ""
            BrushesPanelModel.shared.selected = BrushShelf.shared.sheet.groups.last?.id
            if let n = c.summary { DocumentSession.shared.alert = "“\(u.lastPathComponent)” was loaded. " + n }
            return true
        } catch {
            DocumentSession.shared.alert = "Couldn't load “\(u.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    static func load(gradients u: URL) -> Bool {
        do {
            _ = try GradientPresetLibrary.shared.importFile(u)
            GradientsPanelModel.shared.reload()
            return true
        } catch {
            DocumentSession.shared.alert = "Couldn't load “\(u.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }
    }
}

// MARK: - The list

/// The brushes in their groups. `edit`: what the panel's rows can do besides being picked.
struct BrushList: View {
    @Bindable var model = BrushesPanelModel.shared
    let width: CGFloat
    var edit: ((UUID) -> Void)?
    /// After one was picked.
    var picked: () -> Void = {}
    @Bindable private var shelf = BrushShelf.shared
    @Bindable private var brushes = Brushes.shared

    var body: some View {
        let sheet = shelf.sheet.filtered(model.search), searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
        LazyVStack(alignment: .leading, spacing: 1) {
            if searching, sheet.all.isEmpty { Text("No brushes match.").foregroundStyle(.secondary) }
            ForEach(sheet.groups) { g in
                let open = searching || !model.folded.contains(g.id)
                folder(g, open: open)
                if open { ForEach(g.brushes) { row($0).padding(.leading, 12) } }
            }
            ForEach(sheet.loose) { row($0) }
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private func folder(_ g: BrushGroup, open: Bool) -> some View {
        let r = PresetFolderRow(name: g.name, open: open, selected: edit != nil && model.selected == g.id, click: {
            model.selected = g.id
            if !model.folded.insert(g.id).inserted { model.folded.remove(g.id) }
        }, rename: { edit?(g.id) })
        if let edit {
            r.contextMenu {
                Button("Rename Group…") { edit(g.id) }
                Button("Delete Group") { model.askDelete(g.id) }
                Button("Export Group…") { model.selected = g.id; model.askExport() }
            }
            .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: g.id) }
        } else { r }
    }

    private func row(_ p: BrushPreset) -> some View {
        let on = brushes.picked?.id == p.id, inner = max(width - 16, 100), h: CGFloat = model.showsStroke || model.showsTip ? 28 : 20
        let tip: CGFloat = model.showsTip ? 28 : 0, name: CGFloat = model.showsName ? min(inner * 0.46, 150) : 0
        let v = HStack(spacing: 6) {
            if model.showsTip { BrushPicture(brush: BrushSettings(tip: p.brush.tip), width: 24, height: 24, tip: true) }
            if model.showsStroke {
                BrushPicture(brush: stroke(p.brush), width: max(inner - tip - name - 24, 40), height: 24)
            }
            if model.showsName { Text(p.name).lineLimit(1).truncationMode(.middle).frame(width: model.showsStroke ? name : nil, alignment: .leading) }
            Spacer(minLength: 0)
        }
        .frame(height: h).padding(.horizontal, 3)
        .background(on ? Color.accentColor.opacity(0.35) : edit != nil && model.selected == p.id ? DocLayerRow.selection : .clear, in: RoundedRectangle(cornerRadius: 3))
        .contentShape(Rectangle())
        .help("\(p.name)  (\(Int(p.brush.tip.diameter.rounded())) px)")
        .accessibilityLabel(p.name).accessibilityAddTraits(.isButton)
        .suiteSpot(p.name)
        return Group {
            if let edit {
                v.onTapGesture {
                    if NSApp.currentEvent?.clickCount == 2 { edit(p.id); return }
                    model.pick(p); picked()
                }
                .contextMenu {
                    Button("Rename Brush…") { edit(p.id) }
                    Button("Delete Brush") { model.delete(p.id) }
                    Button("Export Brush…") { model.selected = p.id; model.askExport() }
                }
                .onDrag { PresetDrag.start(.brush(p.id)) }
                .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: p.id) }
            } else { Button { model.pick(p); picked() } label: { v }.buttonStyle(.plain) }
        }
    }

    /// (in grey, without what only a colour shows)
    private func stroke(_ b: BrushSettings) -> BrushSettings { var b = b; b.color = nil; b.smoothing = true; return b }
}

/// The brushes used last, as tips.
struct RecentBrushes: View {
    @Bindable private var shelf = BrushShelf.shared
    var picked: () -> Void = {}
    var body: some View {
        HStack(spacing: 3) {
            ForEach(shelf.recent.prefix(8)) { p in
                Button { BrushesPanelModel.shared.pick(p); picked() } label: {
                    BrushPicture(brush: BrushSettings(tip: p.brush.tip), width: 24, height: 24, tip: true)
                        .padding(2).background(Color(white: 0.16)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Recent: \(p.name)").suiteSpot("Recent " + p.name)
            }
            if shelf.recent.isEmpty { Text("Recent brushes show here").font(.system(size: 10)).foregroundStyle(.tertiary) }
        }
        .frame(height: 28)
    }
}

// MARK: - The panel

struct BrushesPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = BrushesPanelModel.shared
    @State private var prompt: Prompt?
    @Environment(\.panelWidth) private var panelWidth

    enum Prompt: Hashable, Identifiable { case brush, group, rename(UUID); var id: Self { self } }

    var body: some View {
        PanelSection(title: "Brushes", accessory: AnyView(menu)) {
            let w = max((panelWidth.flatMap { $0 > 0 ? $0 : nil } ?? 324) - 24, 160)
            VStack(alignment: .leading, spacing: 6) {
                BrushRow(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", curved: true).font(.system(size: 11))
                if model.showsRecents { RecentBrushes() }
                PresetSearchField(prompt: "Search Brushes", text: $model.search)
                BrushList(width: w) { prompt = .rename($0) }
                HStack(spacing: 9) {
                    PresetPanelButton(icon: "slider.horizontal.3", help: "Toggle the Brush Settings panel") { WorkspaceController.shared.toggle(PanelID.brushSettings) }
                    Spacer()
                    PresetPanelButton(icon: "folder", help: "Create new group") { prompt = .group }
                    PresetPanelButton(icon: "plus.square", help: "Create new brush") { prompt = .brush }
                    PresetPanelButton(icon: "trash", help: "Delete brush", off: model.selected == nil) { if let id = model.selected { model.askDelete(id) } }
                }
                .contentShape(Rectangle())
                .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: nil) }
            }
            .popover(item: $prompt) { p in
                if p == .brush { NewBrushPrompt { prompt = nil } } else {
                    PresetNamePrompt(title: title(p), name: startName(p)) { n in
                        prompt = nil
                        guard let n else { return }
                        if case .rename(let id) = p { model.rename(id, to: n) } else { model.addGroup(n) }
                    }
                }
            }
        }
        .onAppear { BrushShelf.shared.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in BrushShelf.shared.reload() }     // photon-cli may have changed them
    }

    private func title(_ p: Prompt) -> String {
        switch p { case .brush: "New Brush"; case .group: "New Group"; case .rename(let id): BrushShelf.shared.sheet.group(id) == nil ? "Rename Brush" : "Rename Group" }
    }
    private func startName(_ p: Prompt) -> String {
        switch p { case .brush: model.nextName; case .group: "Group \(BrushShelf.shared.sheet.groups.count + 1)"; case .rename(let id): model.name(id) ?? "" }
    }

    private var menu: some View {
        PresetPanelMenu {
            let named = model.selected.flatMap(model.name) != nil
            Button("New Brush Preset…") { prompt = .brush }
            Button("New Brush Group…") { prompt = .group }
            Button("Rename Brush…") { if let id = model.selected { prompt = .rename(id) } }.disabled(!named)
            Button("Delete Brush") { if let id = model.selected { model.askDelete(id) } }.disabled(!named)
            Divider()
            Toggle("Brush Name", isOn: $model.showsName)
            Toggle("Brush Stroke", isOn: $model.showsStroke)
            Toggle("Brush Tip", isOn: $model.showsTip)
            Divider()
            Toggle("Show Recent Brushes", isOn: $model.showsRecents)
            Button("Clear Recent Brushes") { BrushLibrary.shared.clearRecent(); BrushShelf.shared.reload() }.disabled(BrushShelf.shared.recent.isEmpty)
            Divider()
            Button("Restore Default Brushes…") { model.restoreDefaults() }
            Button("Import Brushes…") { model.askImport() }
            Button("Replace Brushes…") { model.askImport(replacing: true) }
            Button("Export Selected Brushes…") { model.askExport() }.disabled(BrushShelf.shared.sheet.all.isEmpty)
        }
    }
}

/// New Brush: its name and what goes with it.
struct NewBrushPrompt: View {
    let close: () -> Void
    @State private var name = BrushesPanelModel.shared.nextName
    @State private var size = true
    @State private var tool = false
    @State private var color = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Brush").font(.headline)
            HStack {
                BrushPicture(brush: BrushSettings(tip: Brushes.shared.settings.tip), width: 34, height: 34, tip: true).background(Color(white: 0.16))
                Text("Name:")
                TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 200).onSubmit(ok)
            }
            Toggle("Capture Brush Size in Preset", isOn: $size)
            Toggle("Include Tool Settings", isOn: $tool).help("The mode, the opacity and the flow")
            Toggle("Include Color", isOn: $color)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).suiteSpot("Cancel")
                Button("OK", action: ok).keyboardShortcut(.defaultAction).suiteSpot("OK")
            }
        }
        .toggleStyle(.checkbox)
        .padding(14)
    }

    private func ok() { BrushesPanelModel.shared.add(name: name, size: size, tool: tool, color: color); close() }
}

// MARK: - The picker

/// The brush preset picker: the options bar's, and the one at the pointer on a right-click. Size,
/// Hardness (and the tip's angle and roundness), the recent brushes and the groups.
struct PSBrushPickerView: View {
    @Bindable var session: DocumentSession
    @Bindable private var brushes = Brushes.shared
    @Bindable private var model = BrushesPanelModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TipDial(angle: tip(\.angle), roundness: tip(\.roundness)).frame(width: 54, height: 54)
                VStack(spacing: 2) {
                    BrushRow(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", curved: true)
                    BrushRow(title: "Hardness", value: $session.brushHardness, range: 0...100)
                        .disabled(brushes.held.tip.sample != nil).opacity(brushes.held.tip.sample == nil ? 1 : 0.45)
                }
            }
            Divider()
            RecentBrushes()
            PresetSearchField(prompt: "Search Brushes", text: $model.search)
            ScrollView { BrushList(width: 290) }.frame(height: 240)
            HStack {
                Button("Brush Settings") { WorkspaceController.shared.toggle(PanelID.brushSettings) }
                Spacer()
                Button("Import Brushes…") { model.askImport() }
            }
            .controlSize(.small)
        }
        .font(.system(size: 11))
        .padding(12)
        .frame(width: 320)
        .environment(\.colorScheme, .dark)
    }

    private func tip(_ k: WritableKeyPath<BrushTip, Double>) -> Binding<Double> {
        Binding(get: { brushes.settings.tip[keyPath: k] }, set: { v in var s = brushes.settings; s.tip[keyPath: k] = v; brushes.settings = s })
    }
}

/// The options bar's: the tip in hand, its size, and the picker on a click.
struct BrushPresetButton: View {
    @Bindable var session: DocumentSession
    @Bindable private var brushes = Brushes.shared
    @State private var open = false

    var body: some View {
        HStack(spacing: 2) {
            Button { open.toggle() } label: {
                HStack(spacing: 3) {
                    BrushPicture(brush: BrushSettings(tip: brushes.settings.tip), width: 20, height: 20, tip: true)
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 3).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Brush presets").accessibilityLabel("Brush presets").suiteSpot("Brush presets")
            .popover(isPresented: $open, arrowEdge: .bottom) { PSBrushPickerView(session: session) }
            Button { WorkspaceController.shared.toggle(PanelID.brushSettings) } label: { Image(systemName: "slider.horizontal.3").frame(width: 20, height: 18).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Toggle the Brush Settings panel" + psKeyHint("panels.brushSettings")).suiteSpot("Brush Settings button")
        }
    }
}

/// The options bar's airbrush: Build-up on and off.
struct AirbrushButton: View {
    @Bindable private var brushes = Brushes.shared
    var body: some View {
        Toggle(isOn: Binding(get: { brushes.isOn(.buildUp) }, set: { brushes.set(.buildUp, $0) })) { Image(systemName: "paintbrush.pointed") }
            .toggleStyle(.button).controlSize(.small)
            .help("Enable airbrush-style build-up effects: paint keeps coming while the pointer rests").accessibilityLabel("Build-up")
            .suiteSpot("Airbrush")
    }
}

// MARK: - Stepping through the presets (, and .)

@MainActor enum PSBrushPresets {
    static var all: [BrushPreset] { BrushShelf.shared.sheet.all }

    /// The one in hand.
    static var index: Int? { Brushes.shared.picked.flatMap { p in all.firstIndex { $0.id == p.id } } }

    static func apply(_ i: Int) {
        let l = all
        guard !l.isEmpty else { return }
        Brushes.shared.choose(l[(i % l.count + l.count) % l.count], remember: false)
    }

    /// , (−1) / . (+1)
    static func step(_ d: Int) { apply((index ?? (d > 0 ? -1 : 0)) + d) }
}

// MARK: - Define Brush Preset

extension DocumentModel {
    /// Edit ▸ Define Brush Preset…: what shows inside the selection (or on the whole canvas) as a tip:
    /// dark paints, white doesn't, and the selection's own softness counts.
    func defineBrushPreset(_ name: String) -> BrushPreset? {
        guard let img = defineBrushImage() else { return nil }
        return BrushPreset.define(name, from: img)
    }

    func defineBrushImage() -> CGImage? {
        let c = document.canvas, all = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        let r = (selectionBounds?.integral ?? all).intersection(all)
        guard r.width >= 1, r.height >= 1 else { return nil }
        // a tip is at most `maxSide` px, so a big area is drawn no bigger than that
        let k = min(1, CGFloat(BrushTipImage.maxSide) / max(r.width, r.height))
        let img = renderer.render(document, scale: k)
        let box = CGRect(x: (r.minX * k).rounded(.down), y: ((CGFloat(c.height) - r.maxY) * k).rounded(.down), width: max((r.width * k).rounded(), 1), height: max((r.height * k).rounded(), 1))
        guard let cg = renderer.cgImage(img.cropped(to: box), colorSpace: .sRGB) else { return nil }
        guard let sel = selection, let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let grey = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue), let px = grey.data else { return cg }
        // the selection as it is, softness and all
        let cover = DocumentSelection.image(sel, width: c.width, height: c.height, rasters: DocumentSelection.rasters(package)).transformed(by: CGAffineTransform(scaleX: k, y: k))
        DocumentRenderer.context.render(cover, toBitmap: px, rowBytes: grey.bytesPerRow, bounds: box, format: .L8, colorSpace: nil)
        guard let m = grey.makeImage() else { return cg }
        ctx.clip(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height), mask: m)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return ctx.makeImage()
    }
}

/// Edit ▸ Define Brush Preset…: names the brush.
struct DefineBrushDialog: View {
    let preset: BrushPreset
    let close: () -> Void
    @State private var name: String

    init(preset: BrushPreset, close: @escaping () -> Void) {
        self.preset = preset; self.close = close
        _name = State(initialValue: preset.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Brush Name").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                BrushPicture(brush: preset.brush, width: 72, height: 72, tip: true).background(Color(white: 0.16))
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(ok)
                    Text("\(Int(preset.brush.tip.diameter)) px").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { name = preset.name })
                Button("OK", action: ok).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 340)
    }

    private func ok() {
        var p = preset
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { p.name = n }
        BrushesPanelModel.shared.add(p)
        close()
    }

    @MainActor static func run(_ doc: DocumentModel?) {
        guard let doc else { NSSound.beep(); return }
        guard let p = doc.defineBrushPreset(BrushesPanelModel.shared.nextName) else {
            DocumentSession.shared.alert = "Could not define a brush because the selected area is empty or all white."
            return
        }
        PSDialog.present { close in DefineBrushDialog(preset: p, close: close) }
    }
}
