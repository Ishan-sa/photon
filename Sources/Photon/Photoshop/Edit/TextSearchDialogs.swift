import AppKit
import PhotonCore
import SwiftUI

// Edit ▸ Find and Replace Text… and Check Spelling…: panels over the document. What they find is
// shown selected in its layer, being edited; a change there is part of that edit, Change All is one step.

@MainActor @Observable final class TextSearchModel {
    static func canRun(_ doc: DocumentModel?) -> Bool {
        guard let doc, !AdjustPanel.isOpen else { return false }
        return !TextSearch.layers(in: doc.document).isEmpty
    }

    let doc: DocumentModel
    var search = TextSearch("")
    var change = ""
    var allLayers = true
    var forward = true
    private(set) var message = ""
    /// What Find Next stopped at.
    private(set) var at: TextSearch.Place?
    private var editor: TypeEditor { .shared }

    init(_ doc: DocumentModel) { self.doc = doc }

    /// The one layer to look in when not all are.
    private var only: Set<UUID>? { allLayers ? nil : Set([doc.activeLayerID].compactMap { $0 }) }

    /// The next place after the caret (or the last one found), round again from the start.
    func next() {
        editor.syncFromStorage()
        let order = TextSearch.layers(in: doc.document).map(\.id), all = search.places(in: doc.document, only: only)
        guard !all.isEmpty else { at = nil; message = search.find.isEmpty ? "" : "“\(search.find)” wasn't found."; return }
        func key(_ p: TextSearch.Place) -> (Int, Int) { (order.firstIndex(of: p.layer) ?? 0, p.range.location) }
        var from: (Int, Int)?
        if editor.isEditing(doc), let e = editor.editing, let i = order.firstIndex(of: e.layerID) {
            from = (i, forward ? NSMaxRange(editor.selection) : editor.selection.location)
        } else if let a = doc.activeLayerID, let i = order.firstIndex(of: a) { from = (i, forward ? 0 : Int.max) }
        let found = forward ? all.first { p in from.map { key(p) >= $0 } ?? true } ?? all[0]
                            : all.last { p in from.map { key(p) < $0 } ?? true } ?? all[all.count - 1]
        show(found)
        message = "\((all.firstIndex(of: found) ?? 0) + 1) of \(all.count)"
    }

    private func show(_ p: TextSearch.Place) {
        at = p
        TextPlaces.show(p, in: doc)
    }

    /// What was found is still there and selected.
    var canChange: Bool { at.map { editor.isEditing(doc) && editor.editing?.layerID == $0.layer && editor.selection == $0.range } ?? false }

    func changeThis() {
        guard canChange else { return }
        editor.type(change)
        editor.syncFromStorage()
        at = nil
        message = "Changed."
    }

    func changeAll() {
        editor.commit()
        let all = search.places(in: doc.document, only: only)
        at = nil
        guard !all.isEmpty else { message = "“\(search.find)” wasn't found."; return }
        doc.change(label: "Find and Replace Text") { TextSearch.replace(all, with: change, in: &$0) }
        message = "Changed \(all.count) \(all.count == 1 ? "place" : "places")."
    }
}

@MainActor enum TextPlaces {
    /// The place selected in its layer, being edited.
    static func show(_ p: TextSearch.Place, in doc: DocumentModel) {
        let e = TypeEditor.shared
        e.editLayer(p.layer, in: doc, selectAll: false)
        e.setSelection(p.range)
    }
}

@MainActor enum FindReplaceDialog {
    private(set) static var current: TextSearchModel?
    static func present(_ doc: DocumentModel) {
        let m = TextSearchModel(doc)
        if AdjustPanel.present("Find And Replace Text", cancel: { finish() }, { FindReplaceView(model: m, finish: { finish() }) }) { current = m }
    }
    static func finish() {
        guard current != nil else { return }
        current = nil
        AdjustPanel.close()
    }
}

struct FindReplaceView: View {
    @Bindable var model: TextSearchModel
    let finish: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Find What:")
                TextField("", text: $model.search.find).textFieldStyle(.roundedBorder)
                Text("Change To:")
                TextField("", text: $model.change).textFieldStyle(.roundedBorder)
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading) {
                        Toggle("Search All Layers", isOn: $model.allLayers)
                        Toggle("Forward", isOn: $model.forward)
                        Toggle("Ignore Accents", isOn: $model.search.ignoreAccents)
                    }
                    VStack(alignment: .leading) {
                        Toggle("Case Sensitive", isOn: $model.search.caseSensitive)
                        Toggle("Whole Word Only", isOn: $model.search.wholeWord)
                    }
                }
                .toggleStyle(.checkbox).padding(.top, 4)
                Text(model.message.isEmpty ? " " : model.message).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 320)
            VStack(spacing: 8) {
                button("Done", true, finish).keyboardShortcut(.cancelAction)
                button("Find Next", !model.search.find.isEmpty) { model.next() }.keyboardShortcut(.defaultAction)
                button("Change", model.canChange) { model.changeThis() }
                button("Change All", !model.search.find.isEmpty) { model.changeAll() }
                button("Change/Find", model.canChange) { model.changeThis(); model.next() }
            }
        }
    }

    private func button(_ t: String, _ on: Bool, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Text(t).frame(width: 90) }.disabled(!on)
    }
}

// MARK: - Check Spelling

@MainActor @Observable final class SpellingModel {
    let doc: DocumentModel
    /// nil: whichever each text is in.
    var language: String? { didSet { look() } }
    var allLayers = true { didSet { look() } }
    var change = ""
    private(set) var mistake: SpellingMistake?
    private var ignored: Set<String> = []
    /// Let go once: the word there.
    private var passed: [TextSearch.Place] = []
    private let start: UUID?

    init(_ doc: DocumentModel) {
        self.doc = doc
        start = doc.activeLayerID
        TypeEditor.shared.commit()
        look()
    }

    func look() {
        TypeEditor.shared.syncFromStorage()
        mistake = SpellingCheck.mistakes(in: doc.document, only: allLayers ? nil : Set([start].compactMap { $0 }), language: language, ignoring: ignored)
            .first { !passed.contains($0.place) }
        change = mistake?.suggestions.first ?? mistake?.word ?? ""
        if let p = mistake?.place { TextPlaces.show(p, in: doc) }
    }

    func ignore() { if let p = mistake?.place { passed.append(p) }; look() }
    func ignoreAll() { if let w = mistake?.word { ignored.insert(w) }; look() }
    func changeThis() {
        guard let m = mistake else { return }
        TypeEditor.shared.type(change)
        TypeEditor.shared.syncFromStorage()
        moved(m.place, by: (change as NSString).length - m.place.range.length)
        look()
    }
    func changeAll() {
        guard let m = mistake else { return }
        TypeEditor.shared.commit()
        let all = TextSearch(m.word, caseSensitive: true, wholeWord: true).places(in: doc.document, only: allLayers ? nil : Set([start].compactMap { $0 }))
        doc.change(label: "Check Spelling") { TextSearch.replace(all, with: change, in: &$0) }
        for p in all.reversed() { moved(p, by: (change as NSString).length - p.range.length) }
        look()
    }
    /// The word goes into this Mac's own dictionary.
    func add() { if let w = mistake?.word { NSSpellChecker.shared.learnWord(w) }; look() }

    /// What was let go further along the same text is somewhere else now.
    private func moved(_ p: TextSearch.Place, by d: Int) {
        for i in passed.indices where passed[i].layer == p.layer && passed[i].range.location > p.range.location { passed[i].range.location += d }
    }
}

@MainActor enum SpellingDialog {
    private(set) static var current: SpellingModel?
    static func present(_ doc: DocumentModel) {
        guard !AdjustPanel.isOpen else { NSSound.beep(); return }
        let m = SpellingModel(doc)
        if AdjustPanel.present("Check Spelling", cancel: { finish() }, { SpellingView(model: m, finish: { finish() }) }) { current = m }
    }
    static func finish() {
        guard current != nil else { return }
        current = nil
        AdjustPanel.close()
    }
}

struct SpellingView: View {
    @Bindable var model: SpellingModel
    let finish: () -> Void

    var body: some View {
        let m = model.mistake
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Not in Dictionary:")
                Text(m?.word ?? "Spell check complete.").foregroundStyle(m == nil ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(5).background(.black.opacity(0.2), in: .rect(cornerRadius: 5))
                Text("Change To:")
                TextField("", text: $model.change).textFieldStyle(.roundedBorder).disabled(m == nil)
                Text("Suggestions:")
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(m?.suggestions ?? [], id: \.self) { s in
                            Text(s).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(s == model.change ? Color.accentColor.opacity(0.6) : .clear).contentShape(.rect)
                                .onTapGesture { model.change = s }
                        }
                    }
                }
                .frame(height: 110).background(.black.opacity(0.2), in: .rect(cornerRadius: 5))
                Picker("Language:", selection: $model.language) {
                    Text("Automatic").tag(String?.none)
                    ForEach(SpellingCheck.languages, id: \.self) { l in Text(Locale.current.localizedString(forIdentifier: l) ?? l).tag(String?.some(l)) }
                }
                Toggle("Check All Layers", isOn: $model.allLayers).toggleStyle(.checkbox)
            }
            .frame(width: 320)
            VStack(spacing: 8) {
                button("Done", true, finish).keyboardShortcut(.cancelAction)
                button("Ignore", m != nil) { model.ignore() }
                button("Ignore All", m != nil) { model.ignoreAll() }
                button("Change", m != nil) { model.changeThis() }.keyboardShortcut(.defaultAction)
                button("Change All", m != nil) { model.changeAll() }
                button("Add", m != nil) { model.add() }.help("Adds the word to this Mac's dictionary")
            }
        }
    }

    private func button(_ t: String, _ on: Bool, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Text(t).frame(width: 90) }.disabled(!on)
    }
}
