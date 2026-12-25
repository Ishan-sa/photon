import PhotonCore
import SwiftUI

// Edit ▸ Presets ▸ Export/Import Presets…: any presets of any library into one file or a folder, and
// back. Importing only adds.

@MainActor enum PresetExchangeDialog {
    static private(set) var model: PresetExchangeModel?

    static func present() {
        let m = PresetExchangeModel()
        if PSDialog.present({ close in PresetExchangeView(model: m) { model = nil; close() } }) { model = m }
    }
    static func close() { model = nil; PSDialog.closeCurrent() }
}

@MainActor @Observable final class PresetExchangeModel {
    enum Side: String, CaseIterable { case export = "Export Presets", bring = "Import Presets" }
    var side = Side.export { didSet { if side != oldValue { note = nil } } }

    /// Presets to tick, by kind.
    struct Choice {
        var items: [PresetKind: [PresetItem]] = [:]
        var on: [PresetKind: Set<String>] = [:]
        var pictures: [PresetKind: [String: PresetPicture]] = [:]
        var kinds: [PresetKind] { PresetKind.allCases.filter { items[$0]?.isEmpty == false } }
        var count: Int { on.values.reduce(0) { $0 + $1.count } }
        func has(_ k: PresetKind) -> Bool? { let n = on[k]?.count ?? 0; return n == 0 ? false : n == items[k]!.count ? true : nil }
        mutating func set(_ k: PresetKind, _ v: Bool) { on[k] = v ? Set(items[k]!.map(\.id)) : [] }
        mutating func set(_ v: Bool) { for k in kinds { set(k, v) } }
        mutating func flip(_ k: PresetKind, _ id: String) { if on[k, default: []].remove(id) == nil { on[k]!.insert(id) } }
    }
    var mine = Choice()
    var theirs = Choice()
    /// The kinds folded open.
    var open: Set<String> = []
    private var file: PresetSet?
    private(set) var fileName: String?
    private(set) var note: String?
    private(set) var failed = false

    init() {
        for k in PresetKind.allCases {
            mine.items[k] = PresetLibraries.items(k).filter { !$0.builtIn }
            mine.pictures[k] = k == .patterns ? Dictionary(PatternLibrary.shared.all.map { ($0.patternID, .pattern($0)) }, uniquingKeysWith: { a, _ in a })
                : PresetPicture.all(k, in: PresetLibraries.listed(k))
        }
        mine.set(true)
    }

    private func attempt(_ body: () throws -> String?) {
        do { note = try body(); failed = false } catch { note = error.localizedDescription; failed = true }
    }

    // MARK: Export

    func export(to u: URL, folder: Bool) {
        attempt {
            let s = PresetLibraries.set(mine.on.filter { !$0.value.isEmpty })
            if folder {
                let f = try PresetFile.write(s, toFolder: u)
                return "Exported \(mine.count) presets to “\(u.lastPathComponent)”: \(f.map(\.lastPathComponent).joined(separator: ", "))."
            }
            try PresetFile.write(s, to: u)
            return "Exported \(mine.count) presets to “\(u.lastPathComponent)”."
        }
    }
    func askExport(folder: Bool) {
        if let u = folder ? PresetPanels.folder("Choose a folder for the presets. Each kind gets a file.") : PresetPanels.save("Presets." + PresetFile.ext, [PresetFile.ext]) { export(to: u, folder: folder) }
    }

    // MARK: Import

    func read(_ u: URL) {
        file = nil; fileName = nil; theirs = Choice()
        attempt {
            let s = try PresetFile.read(u)
            file = s; fileName = u.lastPathComponent
            for k in PresetKind.allCases { theirs.items[k] = s.items(k); theirs.pictures[k] = PresetPicture.all(k, in: s) }
            theirs.set(true)
            return s.notes.isEmpty ? nil : s.notes.joined(separator: " ")
        }
    }
    func askRead() {
        if let u = PresetPanels.open("Choose a presets file, or a folder with several.", PresetFile.readable, folders: true) { read(u) }
    }

    func bring() {
        guard let file else { return }
        attempt {
            var s = file.picking(theirs.on)
            s.notes = []                                            // said when it was opened
            let r = try s.merge()
            PresetPanels.reload()
            for k in PresetKind.allCases { mine.items[k] = PresetLibraries.items(k).filter { !$0.builtIn }; mine.pictures[k] = PresetPicture.all(k, in: PresetLibraries.listed(k)) }
            mine.set(true)
            return r.summary
        }
    }
}

struct PresetExchangeView: View {
    @Bindable var model: PresetExchangeModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export/Import Presets").font(.headline)
            Picker("", selection: $model.side) { ForEach(PresetExchangeModel.Side.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            if model.side == .bring {
                HStack {
                    Button("Choose…") { model.askRead() }.help("A .photonpresets, .abr, .grd, .ase or .aco file, or a folder of them")
                    Text(model.fileName ?? "No file chosen").foregroundStyle(model.fileName == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                }
            }
            if model.side == .export { tree($model.mine, empty: "You have no presets of your own.") } else { tree($model.theirs, empty: "Choose a file or a folder to see its presets.") }
            note
            HStack {
                let n = model.side == .export ? model.mine.count : model.theirs.count
                Text("\(n) selected").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
                if model.side == .export {
                    Button("Export to Folder…") { model.askExport(folder: true) }.disabled(n == 0).help("A file for each kind: .abr, .grd and .ase for Photoshop, the rest in Photon's format")
                    Button("Export to File…") { model.askExport(folder: false) }.disabled(n == 0).keyboardShortcut(.defaultAction)
                } else {
                    Button("Import") { model.bring() }.disabled(n == 0).keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 560)
    }

    private var note: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if model.failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
            Text(model.note ?? (model.side == .export ? "Brushes take their tips along, and presets that use a pattern take its tile."
                                : "Importing only adds. A preset you have already is skipped, and one with the name of another of yours goes beside it."))
                .foregroundStyle(model.failed ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
    }

    private func tree(_ c: Binding<PresetExchangeModel.Choice>, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(c.wrappedValue.kinds) { k in
                        kindRow(k, c)
                        if isOpen(k) { ForEach(c.wrappedValue.items[k]!) { row(k, $0, c) } }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: model.side == .export ? 340 : 304)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
            .overlay { if c.wrappedValue.kinds.isEmpty { Text(empty).foregroundStyle(.secondary) } }
            HStack {
                Button("Select All") { c.wrappedValue.set(true) }
                Button("Select None") { c.wrappedValue.set(false) }
            }
            .controlSize(.small).disabled(c.wrappedValue.kinds.isEmpty)
        }
    }

    private func key(_ k: PresetKind) -> String { model.side.rawValue + k.rawValue }
    private func isOpen(_ k: PresetKind) -> Bool { model.open.contains(key(k)) }

    private func kindRow(_ k: PresetKind, _ c: Binding<PresetExchangeModel.Choice>) -> some View {
        let on = c.wrappedValue.has(k), n = c.wrappedValue.on[k]?.count ?? 0, all = c.wrappedValue.items[k]!.count
        return HStack(spacing: 6) {
            tick(on) { c.wrappedValue.set(k, on != true) }
            Button { if !model.open.insert(key(k)).inserted { model.open.remove(key(k)) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen(k) ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                    Text(k.label).fontWeight(.semibold)
                    Spacer()
                    Text(n == all ? "\(all)" : "\(n) of \(all)").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).frame(height: 26)
    }

    private func row(_ k: PresetKind, _ i: PresetItem, _ c: Binding<PresetExchangeModel.Choice>) -> some View {
        HStack(spacing: 8) {
            tick(c.wrappedValue.on[k]?.contains(i.id) == true) { c.wrappedValue.flip(k, i.id) }
            PresetPictureView(picture: c.wrappedValue.pictures[k]?[i.id])
            Text(i.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let g = i.group { Text(g).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.leading, 38).padding(.trailing, 10).frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture { c.wrappedValue.flip(k, i.id) }
    }

    /// nil: some of them.
    private func tick(_ on: Bool?, _ flip: @escaping () -> Void) -> some View {
        Button(action: flip) {
            Image(systemName: on == nil ? "minus.square.fill" : on == true ? "checkmark.square.fill" : "square")
                .foregroundStyle(on == false ? Color.secondary : Color.accentColor).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle).accessibilityValue(on == nil ? "mixed" : on == true ? "on" : "off")
    }
}
