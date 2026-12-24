import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Photoshop's Gradients panel (Window ▸ Gradients): Photon's gradients and the user's, in folders. Click
// gives the selected shape, type and fill layers the gradient, or makes a Gradient Fill layer (with the
// Gradient tool it's picked for the tool instead); + saves
// the current one. The same presets are in the Gradient Editor.

@MainActor @Observable
final class GradientsPanelModel {
    static let shared = GradientsPanelModel()
    private(set) var saved = GradientPresetLibrary.shared.saved
    private(set) var groups = GradientPresetLibrary.shared.groups
    enum Selection: Hashable { case preset(String), group(String) }
    var selected: Selection?
    var search = ""
    var folded: Set<String> = []
    var look = PresetLook.saved("ps.gradients.look") { didSet { look.save("ps.gradients.look") } }

    func reload() {
        let l = GradientPresetLibrary.shared, s = l.saved, g = l.groups
        if s != saved { saved = s }
        if g != groups { groups = g }
    }

    func change(_ body: (GradientPresetLibrary) throws -> Void) {
        do { try body(.shared) } catch { DocumentSession.shared.alert = error.localizedDescription }
        reload()
    }

    /// The group new gradients go in: the selected one, or the selected gradient's.
    var targetGroup: String? {
        switch selected {
        case .group(let g): groups.contains(g) ? g : nil
        case .preset(let n): saved.first { $0.name == n }?.group
        case nil: nil
        }
    }
    func isOwn(_ s: Selection?) -> Bool {
        switch s {
        case .group(let g): groups.contains(g)
        case .preset(let n): saved.contains { $0.name == n }
        case nil: false
        }
    }

    /// The active layer's gradient, or foreground to background.
    var current: GradientFill {
        let s = DocumentSession.shared
        switch s.active?.activeLayer?.content {
        case .fill(let f): if case .gradient(let g) = f.kind { return g }
        case .shape(let x): if case .gradient(let g) = x.fill?.kind { return g }
        default: break
        }
        return GradientPreset.builtIn(foreground: s.foreground, background: s.background)[0].gradient
    }

    var nextName: String { free("Gradient") }
    private func free(_ base: String) -> String {
        let taken = Set((saved + GradientPreset.builtIn()).map { $0.name.lowercased() })
        return (1...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    /// New Gradient. A name that's taken gets a number, so nothing saved is written over.
    func add(name: String) {
        var n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { n = nextName } else if (saved + GradientPreset.builtIn()).contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) { n = free(n) }
        let p = GradientPreset(n, current, group: targetGroup)
        change { try $0.add(p) }
        selected = .preset(n)
    }

    func addGroup(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces), g = n.isEmpty ? "Group \(groups.count + 1)" : n
        change { try $0.addGroup(g) }
        selected = .group(g)
    }

    func rename(_ s: Selection, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, isOwn(s) else { return }
        change { l in
            switch s {
            case .preset(let old): if try !l.rename(old, to: n) { DocumentSession.shared.alert = "There's already a gradient called “\(n)”." }
            case .group(let old): try l.renameGroup(old, to: n)
            }
        }
    }

    func delete(_ s: Selection) {
        guard isOwn(s) else { NSSound.beep(); return }
        change { l in switch s { case .preset(let n): try l.remove(n); case .group(let g): try l.removeGroup(g) } }
        if selected == s { selected = nil }
    }

    /// Delete, asking first for a group with gradients in it: there's no undo for the panel.
    func askDelete(_ s: Selection) {
        if case .group(let g) = s, saved.contains(where: { $0.group == g }), !PresetAlert.deletesGroup(g) { return }
        delete(s)
    }

    /// A drag let go on a gradient, a folder or below them all.
    func drop(on target: Selection?) -> Bool {
        defer { PresetDrag.item = nil }
        guard case .gradient(let p) = PresetDrag.item, isOwn(.preset(p.name)) else { return false }
        switch target {
        case nil: change { try $0.move(p.name, to: nil) }
        case .group(let g): guard groups.contains(g) else { return false }; change { try $0.move(p.name, to: g) }
        case .preset(let n):
            guard let at = saved.first(where: { $0.name == n }) else { return false }
            change { try $0.move(p.name, to: at.group, before: n) }
        }
        return true
    }

    // MARK: Files

    /// What an export writes: the selected group or gradient, else the user's own (Photon's when there are none).
    var exported: [GradientPreset] {
        switch selected {
        case .group(let g): saved.filter { $0.group == g }
        case .preset(let n): (saved + GradientPreset.builtIn()).filter { $0.name == n }
        case nil: saved.isEmpty ? GradientPreset.builtIn() : saved
        }
    }

    func export(to url: URL) {
        do { try GradientFile.write(exported, to: url) } catch { DocumentSession.shared.alert = "Couldn't export the gradients: \(error.localizedDescription)" }
    }

    func askImport() {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "grd")].compactMap { $0 }
        p.allowsMultipleSelection = true
        p.prompt = "Import"
        if p.runModal() == .OK { for u in p.urls { PresetFiles.load(gradients: u) } }
    }

    func askExport() {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: "grd")].compactMap { $0 }
        p.nameFieldStringValue = switch selected { case .group(let n), .preset(let n): n + ".grd"; case nil: "Gradients.grd" }
        if p.runModal() == .OK, let u = p.url { export(to: u) }
    }

    // MARK: Pictures

    @ObservationIgnored private var pictures: [GradientFill: CGImage] = [:]

    /// The gradient from left to right, once for each.
    func picture(_ g: GradientFill) -> CGImage? {
        if let p = pictures[g] { return p }
        if pictures.count > 500 { pictures = [:] }
        let n = 64
        var px = [UInt8](repeating: 0, count: n * 4)
        for i in 0..<n {
            let t = Double(i) / Double(n - 1), c = g.color(at: t), a = g.opacity(at: t)
            px[i * 4] = UInt8(PSColorMath.byte(c.r)); px[i * 4 + 1] = UInt8(PSColorMath.byte(c.g)); px[i * 4 + 2] = UInt8(PSColorMath.byte(c.b)); px[i * 4 + 3] = UInt8(PSColorMath.byte(a))
        }
        let p = CGDataProvider(data: Data(px) as CFData).flatMap {
            CGImage(width: n, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        pictures[g] = p
        return p
    }
}

struct GradientsPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = GradientsPanelModel.shared
    @State private var prompt: Prompt?

    enum Prompt: Hashable, Identifiable { case gradient, group, rename(GradientsPanelModel.Selection); var id: Self { self } }

    var body: some View {
        PanelSection(title: "Gradients", accessory: AnyView(menu)) {
            let builtIn = GradientPreset.builtIn(foreground: session.foreground, background: session.background)
            let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
            VStack(alignment: .leading, spacing: 6) {
                PresetSearchField(prompt: "Search Gradients", text: $model.search)
                ForEach(GradientPreset.builtInGroups, id: \.self) { g in group(g, "built-in." + g, own: false, builtIn.filter { $0.group == g }, searching) }
                ForEach(model.groups, id: \.self) { g in group(g, g, own: true, model.saved.filter { $0.group == g }, searching) }
                tiles(found(model.saved.filter { $0.group == nil }, in: nil))
                buttons
            }
            .popover(item: $prompt) { p in
                PresetNamePrompt(title: title(p), name: startName(p)) { n in
                    prompt = nil
                    guard let n else { return }
                    switch p {
                    case .gradient: model.add(name: n)
                    case .group: model.addGroup(n)
                    case .rename(let s): model.rename(s, to: n)
                    }
                }
            }
        }
        .onAppear { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reload() }     // photon-cli may have changed them
    }

    private func title(_ p: Prompt) -> String {
        switch p { case .gradient: "New Gradient"; case .group: "New Group"; case .rename(.group): "Rename Group"; case .rename(.preset): "Rename Gradient" }
    }
    private func startName(_ p: Prompt) -> String {
        switch p { case .gradient: model.nextName; case .group: "Group \(model.groups.count + 1)"; case .rename(.group(let n)), .rename(.preset(let n)): n }
    }

    private func found(_ list: [GradientPreset], in group: String?) -> [GradientPreset] {
        let q = model.search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || group?.localizedCaseInsensitiveContains(q) == true ? list : list.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    // MARK: Parts

    private var menu: some View {
        PresetPanelMenu {
            Button("New Gradient Preset…") { prompt = .gradient }
            Button("New Gradient Group…") { prompt = .group }
            Button("Rename Gradient…") { if let s = model.selected { prompt = .rename(s) } }.disabled(!model.isOwn(model.selected))
            Button("Delete Gradient") { if let s = model.selected { model.askDelete(s) } }.disabled(!model.isOwn(model.selected))
            Divider()
            PresetLookItems(look: $model.look)
            Divider()
            Button("Import Gradients…") { model.askImport() }
            Button("Export Selected Gradients…") { model.askExport() }
        }
    }

    @ViewBuilder private func group(_ name: String, _ key: String, own: Bool, _ all: [GradientPreset], _ searching: Bool) -> some View {
        let list = found(all, in: name), open = searching || !model.folded.contains(key)
        if !searching || !list.isEmpty {
            let row = PresetFolderRow(name: name, open: open, selected: own && model.selected == .group(name), click: {
                if own { model.selected = .group(name) }
                if !model.folded.insert(key).inserted { model.folded.remove(key) }
            }, rename: { if own { prompt = .rename(.group(name)) } })
            if own {
                row.contextMenu {
                    Button("Rename Group…") { prompt = .rename(.group(name)) }
                    Button("Delete Group") { model.askDelete(.group(name)) }
                }
                .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: .group(name)) }
            } else { row }
            if open, !list.isEmpty { tiles(list).padding(.leading, 12) }
        }
    }

    @ViewBuilder private func tiles(_ list: [GradientPreset]) -> some View {
        let l = model.look
        if l.isList {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(list) { p in
                    tile(p, HStack(spacing: 7) {
                        GradientChip(gradient: p.gradient, width: l.isLarge ? 56 : 32, height: l.isLarge ? 26 : 14).equatable()
                        Text(p.name).font(.system(size: 11)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(2).background(model.selected == .preset(p.name) ? DocLayerRow.selection : .clear).contentShape(Rectangle()))
                }
            }
        } else {
            let w: CGFloat = l.isLarge ? 52 : 28, h: CGFloat = l.isLarge ? 40 : 20
            LazyVGrid(columns: [GridItem(.adaptive(minimum: w, maximum: w), spacing: 3)], alignment: .leading, spacing: 3) {
                ForEach(list) { p in
                    tile(p, GradientChip(gradient: p.gradient, width: w, height: h).equatable()
                        .overlay(Rectangle().strokeBorder(Color.white, lineWidth: model.selected == .preset(p.name) ? 1.5 : 0)))
                }
            }
        }
    }

    private func tile<V: View>(_ p: GradientPreset, _ v: V) -> some View {
        let own = model.isOwn(.preset(p.name))
        return v.help(p.name + "  (click: apply)")
            .accessibilityLabel(p.name)
            .suiteSpot(p.name)
            .onTapGesture {
                model.selected = .preset(p.name)
                if NSApp.currentEvent?.clickCount == 2 { if own { prompt = .rename(.preset(p.name)) }; return }
                guard let d = session.active else { NSSound.beep(); return }
                if session.tool == .gradient {              // it's what the tool draws next, too
                    PaintSettings.shared.gradient = GradientChoice(p)
                    if !d.selectionTakesPresets { return }
                }
                d.applyGradientPreset(p.gradient)
            }
            .contextMenu {
                Button("New Gradient…") { model.selected = .preset(p.name); prompt = .gradient }
                if own {
                    Button("Rename Gradient…") { prompt = .rename(.preset(p.name)) }
                    Button("Delete Gradient") { model.delete(.preset(p.name)) }
                }
            }
            .onDrag { PresetDrag.start(.gradient(p)) }
            .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: .preset(p.name)) }
    }

    private var buttons: some View {
        HStack(spacing: 9) {
            Spacer()
            PresetPanelButton(icon: "folder", help: "Create new group") { prompt = .group }
            PresetPanelButton(icon: "plus.square", help: "Create new gradient from the current one") { prompt = .gradient }
            PresetPanelButton(icon: "trash", help: "Delete gradient", off: !model.isOwn(model.selected)) { if let s = model.selected { model.askDelete(s) } }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [PresetDrag.type], isTargeted: nil) { _ in model.drop(on: nil) }
    }
}

/// One gradient over a checkerboard, redrawn only when it changes: a drag in the Color panel changes
/// the two foreground ones.
struct GradientChip: View, Equatable {
    let gradient: GradientFill
    let width: CGFloat, height: CGFloat
    var body: some View {
        ZStack {
            if !gradient.isOpaque { Checkerboard(cell: 4) }
            if let i = GradientsPanelModel.shared.picture(gradient) { Image(decorative: i, scale: 1).resizable().interpolation(.high) }
        }
        .frame(width: width, height: height)
        .overlay(Rectangle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
    }
}
