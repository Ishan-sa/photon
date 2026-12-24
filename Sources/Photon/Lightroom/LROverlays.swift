import AppKit
import PhotonCore
import SwiftUI

/// The Loupe info overlay (I cycles Info 1 / Info 2 / off, ⌘I shows or hides it): Lightroom's
/// lines at the top left of the photo.
struct InfoOverlayView: View {
    @Bindable var model: LibraryModel

    var body: some View {
        if model.infoOverlay != .off, let item = model.current {
            let info = model.photoInfo(item)
            let lines = model.infoOverlay == .info1 ? info.info1(croppedSize: croppedSize) : info.info2()
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    Text(l).font(.system(size: i == 0 ? 17 : 12, weight: i == 0 ? .semibold : .regular))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }

    /// The size the crop leaves (Info 1 shows Lightroom's cropped dimensions).
    private var croppedSize: CGSize? {
        guard let s = model.source, s.url == model.current?.master else { return nil }
        let e = model.edit
        return e.crop.isFull ? e.workingSize(s.size) : Pipeline.outputSize(s, e)
    }
}

/// ⌘/: the keys of the module in use, over the photo (any key or click closes it).
struct ShortcutsHelpView: View {
    @Bindable var model: LibraryModel

    enum Entry { case header(LRSection), row(LRRow) }

    /// The sections' rows in `count` columns of about the same length (a header never ends a column).
    static func columns(_ sections: [LRSection], count: Int) -> [[Entry]] {
        var all: [Entry] = []
        for s in sections { all.append(.header(s)); all += LRShortcuts.rows.filter { $0.section == s }.map(Entry.row) }
        let per = Int((Double(all.count) / Double(count)).rounded(.up))
        var out: [[Entry]] = [[]]
        for e in all {
            if out[out.count - 1].count >= per, out.count < count {
                if case .header? = out[out.count - 1].last { } else { out.append([]) }
            }
            out[out.count - 1].append(e)
        }
        return out
    }

    var body: some View {
        if model.showShortcutsHelp {
            let sections: [LRSection] = model.module == .library ? [.views, .zoom, .rating, .library, .export]
                : model.module == .map ? [.map, .views, .rating, .library] : model.module == .slideshow ? [.slideshow, .views, .rating, .library] : model.module == .print ? [.print, .views, .rating, .library] : model.module == .book ? [.book, .views, .rating, .library] : model.module == .web ? [.web, .views, .rating, .library] : [.views, .zoom, .develop, .rating, .export]
            ZStack {
                Color.black.opacity(0.55)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("\(model.module.label) Shortcuts").font(.title2.bold())
                            Spacer()
                            Text("Lightroom Classic keys · any key closes").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(alignment: .top, spacing: 22) {
                            ForEach(Array(Self.columns(sections, count: 3).enumerated()), id: \.offset) { _, column in
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(column.enumerated()), id: \.offset) { _, entry in
                                        switch entry {
                                        case .header(let s):
                                            Text(s.rawValue.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
                                                .padding(.top, 8)
                                        case .row(let r):
                                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                                Text(r.keys.replacingOccurrences(of: "\\`", with: "`"))
                                                    .font(.system(size: 11, weight: .semibold).monospaced())
                                                    .lineLimit(1).minimumScaleFactor(0.7)
                                                    .frame(width: 150, alignment: .trailing)
                                                Text(r.title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                                                    .minimumScaleFactor(0.8)
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                    }
                    .padding(24)
                }
                .frame(maxWidth: 1100, maxHeight: 760)
                .background(Color(white: 0.11).opacity(0.97), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12)))
                .padding(30)
            }
            .onTapGesture { model.showShortcutsHelp = false }
            .transition(.opacity)
        }
    }
}

/// ⌘K: keywords for the selected photos; ⇧⌘K: the current photo's keywords to edit.
struct KeywordSheet: View {
    @Bindable var model: LibraryModel
    let kind: KeywordSheetKind
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let n = model.libraryTargets.count
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .add ? "Add Keywords" : "Edit Keywords").font(.headline)
            Text(kind == .add ? "To \(n == 1 ? "“\(model.current?.displayName ?? "")”" : "\(n) photos"). Separate keywords with commas."
                              : "“\(model.current?.displayName ?? "")”. Separate keywords with commas; clear the field to remove them all.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("sunset, beach, Dubai", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
                .focused($focused)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .add ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if kind == .edit, let id = model.currentID { text = model.metadata(id).keywords.joined(separator: ", ") }
            focused = true
        }
    }

    private func save() {
        let k = model.keywords.take(text, model: model)
        if kind == .add {
            if !k.isEmpty { model.applyLibrary(.addKeywords(k)) }
        } else if let item = model.current {
            var m = model.metadata(item.id)
            m.keywords = k
            if let f = model.changeMarks([(item, m)], name: "Keywords") { model.alert = f }
            model.catalog.showToast(LibraryEdit.setKeywords(k).message(result: m, count: 1))
        }
        dismiss()
    }
}

/// ⇧⌘C (Copy Settings) and ⇧⌘S (Synchronize Settings): which groups of settings go.
struct SettingsGroupsSheet: View {
    @Bindable var model: LibraryModel
    let kind: SettingsSheetKind
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lr.copyGroups") private var stored = ""
    @State private var groups = Set(PresetGroup.allCases)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .copy ? "Copy Settings" : "Synchronize Settings").font(.headline)
            if kind == .sync {
                let n = model.selection.subtracting([model.currentID].compactMap { $0 }).count
                Text("From “\(model.current?.displayName ?? "")” to \(n) other photo\(n == 1 ? "" : "s").")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Check All") { groups = Set(PresetGroup.allCases) }.buttonStyle(.link)
                Button("Check None") { groups = [] }.buttonStyle(.link)
            }
            .font(.caption)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(PresetGroup.allCases) { g in
                    Toggle(g.label, isOn: Binding(get: { groups.contains(g) }, set: { if $0 { groups.insert(g) } else { groups.remove(g) } }))
                        .toggleStyle(.checkbox)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .copy ? "Copy" : "Synchronize") {
                    stored = groups.map(\.rawValue).sorted().joined(separator: ",")
                    if kind == .copy {
                        model.copySettings(groups: groups)
                        model.catalog.showToast("Settings copied (\(groups.count) group\(groups.count == 1 ? "" : "s"))")
                    } else {
                        model.syncToSelected(groups: groups)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(groups.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            let saved = Set(stored.split(separator: ",").compactMap { PresetGroup(rawValue: String($0)) })
            if !saved.isEmpty { groups = saved }
        }
    }
}
