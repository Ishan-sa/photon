import PhotonCore
import SwiftUI

/// The Keyword Set part of Lightroom's Keywording panel: which set, and its nine keywords to click.
/// Those all the selected photos have are lit; ⌥ shows the numbers that go with it.
struct KeywordSetView: View {
    let model: LibraryModel

    var body: some View {
        let s = model.keywords.sets, set = s.sets.current
        let targets = model.libraryTargets, on = model.keywords.onPhotos(targets, model)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Keyword Set").font(.caption).foregroundStyle(.secondary).fixedSize()
                Menu(s.sets.isChanged(set.name) ? "\(set.name) (edited)" : set.name) { KeywordSetItems(model: model) }
                    .controlSize(.small)
                    .help("The next set is ⌥0, the one before ⌥⇧0")
            }
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(1..<4, id: \.self) { col in
                            let n = row * 3 + col, k = set.keyword(n)
                            KeywordSetPlace(number: n, keyword: k, has: k.map { model.keywords.has($0, targets, on) } ?? .none,
                                            enabled: !targets.isEmpty, showsNumber: s.showsNumbers) { s.toggle(n, model: model) }
                        }
                    }
                }
            }
        }
        .onModifierKeysChanged(mask: .option) { _, now in s.showsNumbers = now.contains(.option) }
    }
}

/// One of the nine.
private struct KeywordSetPlace: View {
    let number: Int
    let keyword: String?
    let has: LibraryKeywords.Has
    let enabled: Bool
    let showsNumber: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if showsNumber { Text("\(number)").font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(.secondary) }
                Text((keyword ?? "") + (has == .some ? "*" : "")).font(.caption).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(has == .all ? .primary : .secondary)
            }
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 20)
            .background(Color.white.opacity(has == .all ? 0.24 : 0.06), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled || keyword == nil)
        .help(keyword.map { "\(has == .all ? "Remove" : "Add") “\($0)” (⌥\(number))" + (has == .some ? "\nSome of the selected photos have it" : "") } ?? "")
        .accessibilityLabel(keyword.map { "\($0) on the selected photos" } ?? "Empty").accessibilityValue(has == .all ? "on" : has == .some ? "mixed" : "off")
    }
}

/// The sets to choose from, and Edit Set… (the panel's pop-up and Metadata ▸ Keyword Set).
struct KeywordSetItems: View {
    let model: LibraryModel

    var body: some View {
        let s = model.keywords.sets, now = s.sets.current.id
        ForEach(s.sets.all) { k in
            Button((k.id == now ? "✓ " : "") + k.name) { s.show(k.name, model: model) }
            if KeywordSets.isRecent(k.name) { Divider() }
        }
        Divider()
        Button("Edit Set…") { s.dialog = .edit }
    }
}

/// Lightroom's Metadata menu, as far as keywords go.
struct KeywordMetadataMenu: View {
    let model: LibraryModel

    var body: some View {
        let s = model.keywords.sets, library = model.module == .library, set = s.sets.current
        Menu("Keyword Set") {
            Button("Next Keyword Set  (⌥0)") { s.cycle(back: false, model: model) }
            Button("Previous Keyword Set  (⌥⇧0)") { s.cycle(back: true, model: model) }
            Divider()
            KeywordSetItems(model: model)
        }
        Menu("Add Keywords from Set") {
            ForEach(1..<(KeywordSet.count + 1), id: \.self) { n in
                if let k = set.keyword(n) { Button("\(k)  (⌥\(n))") { s.toggle(n, model: model) } }
            }
        }
        .disabled(!library || model.current == nil)
        Divider()
        Button("Set Keyword Shortcut…") { s.dialog = .shortcut }.keyboardShortcut("k", modifiers: [.command, .option, .shift])
        Button(s.sets.shortcut.isEmpty ? "Toggle Keyword Shortcut  (⇧K)" : "Toggle Keyword “\(s.shortcutText)”  (⇧K)") { s.toggleShortcut(model: model) }
            .disabled(!library || model.current == nil || s.sets.shortcut.isEmpty)
        Divider()
        Button((model.painter.isActive(model) ? "✓ " : "") + "Enable Painting") { model.painter.toggle(model) }
            .keyboardShortcut("k", modifiers: [.command, .option]).disabled(!library)
        Divider()
        Button("Edit Metadata Presets…") { MetadataPresetList.shared.editing = true }
        Divider()
        MetadataFileItems(model: model)                      // MetadataFileActions.swift
    }
}

/// Edit Set…: a set's nine keywords, in their places; New Set keeps what's typed under a new name.
struct KeywordSetSheet: View {
    let model: LibraryModel
    /// The set being edited (nil: a new one).
    @State private var was: String?
    @State private var name: String
    @State private var places: [String]
    @State private var problem: String?
    @State private var asksDelete = false

    init(model: LibraryModel) {
        self.model = model
        let sets = model.keywords.sets.sets, now = sets.current, recent = KeywordSets.isRecent(now.name)
        _was = State(initialValue: recent ? nil : now.name)
        _name = State(initialValue: recent ? Self.newName(sets) : now.name)
        _places = State(initialValue: now.keywords)
    }

    private static func newName(_ sets: KeywordSets) -> String {
        var n = "Custom", i = 2
        while sets[n] != nil { n = "Custom \(i)"; i += 1 }
        return n
    }

    var body: some View {
        let sets = model.keywords.sets.sets, builtIn = was.map(KeywordSets.isBuiltIn) ?? false
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Keyword Set").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Set:").gridColumnAlignment(.trailing)
                    Picker("", selection: Binding(get: { was }, set: choose)) {
                        ForEach(sets.all.filter { !KeywordSets.isRecent($0.name) }) { Text($0.name).tag(Optional($0.name)) }
                        Divider()
                        Text("New Set").tag(String?.none)
                    }
                    .labelsHidden()
                }
                GridRow { Text("Name:"); TextField("", text: $name).disabled(builtIn) }
            }
            GroupBox("Keywords") {
                Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(0..<3, id: \.self) { row in
                        GridRow {
                            ForEach(0..<3, id: \.self) { col in
                                HStack(spacing: 4) {
                                    Text("⌥\(row * 3 + col + 1)").font(.caption).foregroundStyle(.secondary)
                                    TextField("", text: $places[row * 3 + col])
                                }
                            }
                        }
                    }
                }
                .padding(4)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let was, builtIn, let b = KeywordSet.builtIn.first(where: { $0.name == was }) {
                    Button("Restore Defaults") { places = b.keywords }.disabled(places == b.keywords)
                } else if was != nil { Button("Delete Set…") { asksDelete = true } }
                Spacer()
                Button("Cancel") { model.keywords.sets.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(was == nil ? "Create" : "Change", action: save).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18).frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Delete the keyword set “\(was ?? "")”?", isPresented: $asksDelete) {
            Button("Delete", role: .destructive) {
                guard let was else { return }
                model.keywords.sets.change(model) { try $0.delete(was) }
                model.keywords.sets.dialog = nil
            }
        } message: { Text("Photos keep the keywords they have.") }
    }

    private func choose(_ n: String?) {
        problem = nil
        was = n
        guard let n, let s = model.keywords.sets.sets[n] else { name = Self.newName(model.keywords.sets.sets); return }
        name = s.name
        places = s.keywords
    }

    private func save() {
        problem = model.keywords.sets.save(name.trimmingCharacters(in: .whitespaces), was: was, places: places, model: model)
        if problem == nil { model.keywords.sets.dialog = nil }
    }
}

/// Metadata ▸ Set Keyword Shortcut…
struct KeywordShortcutSheet: View {
    let model: LibraryModel
    @State private var text: String
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(model: LibraryModel) { self.model = model; _text = State(initialValue: model.keywords.sets.shortcutText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Keyword Shortcut").font(.headline)
            Text("⇧K puts this keyword on the selected photos, or takes it off when they all have it. Clear the field for none.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Dubai", text: $text).textFieldStyle(.roundedBorder).focused($focused)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { model.keywords.sets.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("Set") {
                    problem = model.keywords.sets.setShortcut(text, model: model)
                    if problem == nil { model.keywords.sets.dialog = nil }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 380)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { focused = true }
    }
}
