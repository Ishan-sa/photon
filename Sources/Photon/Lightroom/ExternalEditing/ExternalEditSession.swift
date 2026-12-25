import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Photo ▸ Edit In ▸ <program>…: what the dialog asks, and the work after it.
@MainActor @Observable final class ExternalEditSession: Identifiable {
    let id = UUID()
    let targets: [PhotoItem]
    let editor: ExternalEditor
    var what: ExternalEditWhat
    var stack: Bool
    var options: ExternalFileOptions
    var running = false
    var progress = 0.0
    private(set) var cancelled = false

    init(targets: [PhotoItem], editor: ExternalEditor, stack: Bool) {
        self.targets = targets; self.editor = editor; self.stack = stack
        options = editor.options
        what = .copyWithAdjustments
    }

    /// What every one of the photos can have.
    var choices: [ExternalEditWhat] { ExternalEditWhat.allCases.filter { w in targets.allSatisfy { ExternalEdit.choices($0).contains(w) } } }
    var hasRAW: Bool { targets.contains(where: \.isRAW) }

    func cancel() { cancelled = true }

    /// Makes the files off the main thread, adds them beside their originals, and hands them over.
    func run(model: LibraryModel, done: @escaping @MainActor () -> Void) {
        guard !running, choices.contains(what) else { NSSound.beep(); return }
        running = true; cancelled = false
        model.flushSaves()
        let jobs = targets.map { ($0, model.settings(for: $0.id), model.metadata($0.id)) }
        let what = what, options = options, stack = stack && what != .original, editor = editor
        Task {
            var made: [(item: PhotoItem, file: ExternalEdit.Prepared)] = [], failure: String?
            var marks: [URL: LibraryMetadata] = [:]
            for (n, (item, e, meta)) in jobs.enumerated() where !cancelled && failure == nil {
                let m = marks[item.id] ?? meta
                let r = await Task.detached(priority: .userInitiated) {
                    Result { try ExternalEdit.prepare(item, settings: e, marks: m, what: what, options: options, stack: stack, index: n, total: jobs.count) }
                }.value
                switch r {
                case .success(let p): made.append((item, p)); if let o = p.original { marks[item.id] = o }
                case .failure(let e): failure = e.localizedDescription
                }
                progress = Double(n + 1) / Double(jobs.count)
            }
            running = false
            let new = made.filter(\.file.isNew)
            if !new.isEmpty {
                model.join(new.map { (PhotoItem(master: $0.file.file), $0.item.master) })
                let stacked = new.compactMap { m in m.file.original.map { (m.item, $0) } }
                if !stacked.isEmpty, let f = model.catalog.set(stacked) { failure = failure ?? f }
            }
            if !made.isEmpty, !cancelled {
                for m in made { ExternalEditWatch.shared.watch(m.file.file, model: model) }
                do {
                    try await ExternalEditing.launcher.open(made.map(\.file.file), with: editor.app)
                    model.catalog.showToast(made.count == 1 ? "“\(made[0].file.file.lastPathComponent)” is open in \(editor.app.name)" : "\(made.count) photos are open in \(editor.app.name)")
                } catch { failure = failure ?? error.localizedDescription }
            }
            if let failure { model.alert = failure }
            done()
        }
    }
}

/// Looks after files other programs have open: when one is saved, the photo here is read again.
/// It asks the file itself (its size, date and number) a few times a minute: programs save in place, by
/// renaming, and onto drives that send no folder events.
@MainActor final class ExternalEditWatch {
    static let shared = ExternalEditWatch()
    private(set) var tracker = ExternalEditTracker()
    private weak var model: LibraryModel?
    private var loop: Task<Void, Never>?
    /// How often it looks, and how soon again after a change (seconds).
    var every = 2.0, again = 0.4
    private(set) var shown = 0

    func watch(_ file: URL, model: LibraryModel) {
        self.model = model
        tracker.track(file)
        if loop == nil { loop = Task { [weak self] in while let self, !Task.isCancelled { await self.look() } } }
    }

    private func look() async {
        var t = tracker
        let before = Set(t.tracked)
        let r = await Task.detached(priority: .utility) { let x = t.check(); return (t, x.saved, x.more) }.value
        t = r.0
        // files added while it looked
        for u in tracker.tracked where !before.contains(u) { t.track(u) }
        tracker = t
        if !r.1.isEmpty { shown += r.1.count; model?.reloadFiles(r.1) }
        try? await Task.sleep(for: .seconds(r.2 ? again : every))
    }
}

extension LibraryModel {
    private var editTargets: [PhotoItem] {
        let all = libraryTargets.isEmpty ? [current].compactMap { $0 } : libraryTargets, t = all.filter { !$0.isVideo }
        if t.isEmpty, !all.isEmpty { _ = refuseVideo("Edit In") }
        return t
    }

    /// ⌘E: Edit in Compose, unless Settings ▸ External Editing names another program.
    func editInPrimary() {
        if let p = ExternalEditingStore().load().primary { editIn(p) }
        else if source != nil { DocumentSession.shared.editInPhotoshop(from: self) }
    }

    /// ⌥⌘E: the Additional External Editor. The first time it asks which program that is.
    func editInAdditional() {
        if let a = ExternalEditingStore().load().additional { editIn(a) } else { editInOtherApplication() }
    }

    /// Edit In ▸ Edit in Other Application…: chooses the program (the first one stays, on ⌥⌘E).
    func editInOtherApplication() {
        guard current != nil, !editTargets.isEmpty else { return }
        if LRSystem.harness { print("edit in other application: asks for a program"); return }
        guard let app = ExternalAppPicker.choose(title: "Edit in…", prompt: "Edit", model: self) else { return }
        let store = ExternalEditingStore(), e = ExternalEditor(app: app, options: store.load().additional?.options ?? ExternalFileOptions())
        if store.load().additional == nil { do { try store.change { $0.additional = e } } catch { alert = error.localizedDescription } }
        editIn(e)
    }

    func editIn(_ e: ExternalEditor) {
        let t = editTargets
        guard !t.isEmpty else { if current == nil { NSSound.beep() }; return }
        externalEdit = ExternalEditSession(targets: t, editor: e, stack: ExternalEditingStore().load().stackWithOriginal)
    }
}

/// The open panel for a program (never in an automated run).
@MainActor enum ExternalAppPicker {
    static func choose(title: String, prompt: String, model: LibraryModel? = nil, failed: ((String) -> Void)? = nil) -> ExternalApp? {
        guard !LRSystem.harness else { return nil }
        let p = NSOpenPanel()
        p.title = title; p.prompt = prompt
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.applicationBundle]
        p.canChooseDirectories = false
        guard p.runModal() == .OK, let u = p.url else { return nil }
        do { return try ExternalApp(bundle: u) } catch { failed?(error.localizedDescription); model?.alert = error.localizedDescription; return nil }
    }
}
