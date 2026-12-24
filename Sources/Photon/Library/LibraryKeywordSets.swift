import AppKit
import Observation
import PhotonCore

/// The dialog of the keyword sets that's open.
enum KeywordSetDialog: String, Identifiable {
    case edit, shortcut
    var id: String { rawValue }
}

/// Lightroom's keyword sets and keyword shortcut on the app side (`keyword-sets.json`): the set in
/// the Keywording panel, whose keywords ⌥1 to ⌥9 put on the selected photos, and ⇧K's keyword.
@MainActor @Observable
final class LibraryKeywordSets {
    private(set) var sets = KeywordSetStore().load()
    var dialog: KeywordSetDialog?
    /// ⌥ is held: the panel shows each keyword's number (Lightroom).
    var showsNumbers = false
    @ObservationIgnored private let store = KeywordSetStore()
    /// Keywords being put on photos from Recent Keywords, which stays in its order then.
    @ObservationIgnored private var inPlace = false

    /// Reads them again (photon-cli may have changed them).
    func reload() { let s = store.load(); if s != sets { sets = s } }

    private func changing<T>(_ body: (inout KeywordSets) throws -> T) throws -> T {
        var now = sets
        let r = try store.update { s -> T in let r = try body(&s); now = s; return r }
        if now != sets { sets = now }
        return r
    }

    /// Changes them and saves; the reason is shown when it can't be.
    func change(_ model: LibraryModel, _ body: (inout KeywordSets) throws -> Void) {
        do { try changing(body) } catch { model.alert = error.localizedDescription }
    }

    // MARK: The set shown

    func show(_ name: String, model: LibraryModel) { change(model) { try $0.show(name) } }

    /// ⌥0 / ⌥⇧0.
    func cycle(back: Bool, model: LibraryModel) {
        change(model) { $0.cycle(back: back) }
        model.catalog.showToast("Keyword Set: \(sets.current.name)")
    }

    /// ⌥1 to ⌥9, or a click on the keyword: on all the selected photos, or off them when they all have it.
    func toggle(_ n: Int, model: LibraryModel) {
        guard let k = sets.current.keyword(n) else {
            NSSound.beep()
            model.catalog.showToast("No keyword \(n) in “\(sets.current.name)”")
            return
        }
        inPlace = KeywordSets.isRecent(sets.current.name)
        model.keywords.toggle([k], model: model)
        inPlace = false
    }

    /// Keywords that photos got, for Recent Keywords.
    func used(_ keywords: [String], model: LibraryModel) { change(model) { $0.used(keywords, inPlace: inPlace) } }

    /// The Edit Keyword Set dialog's Change: `was` is the set it edited (nil: a new one). Returns why it can't be.
    func save(_ name: String, was: String?, places: [String], model: LibraryModel) -> String? {
        do {
            let k = try model.keywords.changing(model) { l in try places.map { try l.typedPlace($0) } }
            try changing { s in
                if let was {
                    if !KeywordSets.isBuiltIn(was), name != was { try s.rename(was, to: name) }
                    try s.save(KeywordSet(name, k))
                } else { try s.create(KeywordSet(name, k)) }
                try s.show(name)
            }
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: The keyword shortcut

    /// "Dubai", or several with commas between (Lightroom takes both).
    var shortcutText: String { sets.shortcut.joined(separator: ", ") }

    func isShortcut(_ name: String) -> Bool { sets.shortcut.count == 1 && sets.shortcut[0].caseInsensitiveCompare(name) == .orderedSame }

    /// Set Keyword Shortcut's Set; blank: none. Returns why it can't be.
    func setShortcut(_ text: String, model: LibraryModel) -> String? {
        do {
            let k = try model.keywords.changing(model) { try $0.typed(text) }
            try changing { $0.setShortcut(k) }
            return nil
        } catch { return error.localizedDescription }
    }

    /// ⇧K: on all the selected photos, or off them when they all have it.
    func toggleShortcut(model: LibraryModel) {
        guard !sets.shortcut.isEmpty else {
            NSSound.beep()
            model.catalog.showToast("No keyword shortcut yet: Metadata ▸ Set Keyword Shortcut… (⌥⇧⌘K)", seconds: 3)
            return
        }
        model.keywords.toggle(sets.shortcut, model: model)
    }
}
