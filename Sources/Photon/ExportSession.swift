import AppKit
import PhotonCore
import SwiftUI

/// What the Export dialog works on: the settings shown on the right, the presets on the left, which
/// of them are ticked, and the export itself.
@MainActor @Observable final class ExportSession {
    var options = ExportOptions()
    var destination = ExportDestination()
    private(set) var presets: [ExportPreset] = []
    /// Presets ticked: all of them are exported in one go, each with its own settings.
    var ticked: Set<UUID> = []
    /// The preset whose settings are shown (clicked last).
    var shown: UUID?
    var running = false
    var progress = (done: 0, total: 0)
    var outcomes: [ExportRun.Outcome]?
    var problem: String?
    /// The Filename Template Editor is up.
    var editingTemplate = false
    /// Files with the same names are there: what to do with them is asked first.
    var asking: [ExportRun.Item]?
    @ObservationIgnored private var flag = EnhanceSession.CancelFlag()
    /// The folder last picked for “Choose folder later”.
    @ObservationIgnored private var chosen: URL?

    let store: ExportPresetStore
    /// Harness runs never read or write the app's settings, or the user's presets.
    private let defaults: UserDefaults?

    /// What a harness run's sheet starts with.
    static var harnessOptions = ExportOptions()

    init() {
        if LRSystem.harness {
            defaults = nil
            store = ExportPresetStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("photon-harness-export-presets-\(getpid())"))
        } else {
            defaults = .standard
            store = ExportPresetStore()
        }
        let last = Self.last(defaults)
        options = LRSystem.harness ? Self.harnessOptions : last.options
        destination = last.destination
        reload()
    }

    // MARK: What's kept between exports

    /// The dialog's last settings. The folder comes from where older versions kept it when there's
    /// nothing newer.
    static func last(_ d: UserDefaults?) -> (options: ExportOptions, destination: ExportDestination) {
        guard let d else { return (ExportOptions(), ExportDestination()) }
        let o = d.data(forKey: "exportOptions").flatMap { try? JSONDecoder().decode(ExportOptions.self, from: $0) } ?? ExportOptions()
        if let data = d.data(forKey: "exportDestination"), let dest = try? JSONDecoder().decode(ExportDestination.self, from: data) { return (o, dest) }
        let custom = d.string(forKey: "exportCustomFolder") ?? ""
        return (o, custom.isEmpty ? ExportDestination() : ExportDestination(.folder, path: custom, subfolder: ""))
    }

    private func remember(_ items: [ExportRun.Item]) {
        guard let defaults else { return }
        let e = JSONEncoder()
        defaults.set(try? e.encode(options), forKey: "exportOptions")
        defaults.set(try? e.encode(destination), forKey: "exportDestination")
        defaults.set(destination.base == .folder ? (destination.url(photos: nil)?.path ?? "") : "", forKey: "exportCustomFolder")
        // Export with Previous: the same again, presets ticked and all
        defaults.set(try? e.encode(chosenPresets), forKey: "exportPrevious")
    }

    /// What Export with Previous exports with; nil when there was no export yet.
    static func previous(_ d: UserDefaults = .standard) -> [ExportPreset]? {
        if let data = d.data(forKey: "exportPrevious"), let p = try? JSONDecoder().decode([ExportPreset].self, from: data), !p.isEmpty { return p }
        guard d.data(forKey: "exportOptions") != nil else { return nil }
        let l = last(d)
        return [ExportPreset(name: "Export", options: l.options, destination: l.destination)]
    }

    // MARK: Presets

    func reload() { presets = store.list() }
    func preset(_ id: UUID) -> ExportPreset? { (ExportPreset.builtIns + presets).first { $0.id == id } }

    func show(_ p: ExportPreset) { shown = p.id; options = p.options; destination = p.destination; problem = nil }

    /// The shown preset's settings were changed since it was clicked.
    var edited: Bool { shown.flatMap(preset).map { $0.options != options || $0.destination != destination } ?? false }

    /// What Export would export: the ticked presets, or the settings shown.
    var chosenPresets: [ExportPreset] {
        let t = (ExportPreset.builtIns + presets).filter { ticked.contains($0.id) }
        return t.isEmpty ? [ExportPreset(name: "Export", options: options, destination: destination)] : t
    }

    private func attempt(_ body: () throws -> Void) {
        do { try body(); problem = nil } catch { problem = error.localizedDescription }
        reload()
    }

    func add(_ name: String) { attempt { let p = try store.save(ExportPreset(name: name, options: options, destination: destination)); shown = p.id } }
    func rename(_ p: ExportPreset, to name: String) { attempt { var q = p; q.name = name; try store.save(q) } }
    func update(_ p: ExportPreset) { attempt { var q = p; q.options = options; q.destination = destination; try store.save(q); shown = q.id } }
    func remove(_ p: ExportPreset) { attempt { try store.delete(p.id); ticked.remove(p.id); if shown == p.id { shown = nil } } }

    func importPresets() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.init(filenameExtension: ExportPresetStore.fileExtension) ?? .json, .json]
        p.prompt = "Import"
        p.message = "Choose export presets (.\(ExportPresetStore.fileExtension))"
        if p.runModal() == .OK { attempt { for u in p.urls { try store.add(from: u) } } }
    }

    func export(_ preset: ExportPreset) {
        let p = NSSavePanel()
        p.nameFieldStringValue = PresetStore.fileName(for: preset.name).replacingOccurrences(of: ".json", with: "") + "." + ExportPresetStore.fileExtension
        if p.runModal() == .OK, let u = p.url { attempt { try store.export(preset, to: u) } }
    }

    // MARK: Exporting

    func example(_ item: PhotoItem?, of total: Int) -> String {
        guard let item else { return "" }
        let f = ExportNaming.facts(item, options: options, total: total)
        return (options.naming?.render(f) ?? f.name) + options.suffix + "." + (options.uppercaseExtension ? options.format.fileExtension.uppercased() : options.format.fileExtension)
    }

    /// The folders, asking for the ones to be chosen now; nil when that was cancelled or one can't be used.
    private func items(photos: URL?) -> [ExportRun.Item]? {
        let list = chosenPresets
        for p in list { if let why = p.options.naming?.problem { problem = (list.count > 1 ? "\(p.name): " : "") + why; return nil } }
        if list.contains(where: { $0.destination.base == .later }), !LRSystem.harness {
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
            p.prompt = "Export Here"
            p.directoryURL = chosen
            guard p.runModal() == .OK, let u = p.url else { return nil }
            chosen = u
        }
        var out: [ExportRun.Item] = []
        for p in list {
            guard let u = p.destination.url(photos: photos, chosen: chosen) else { problem = "Choose a folder to export to."; return nil }
            out.append(.init(name: p.name, options: p.options, folder: u))
        }
        return out
    }

    /// Whether files with an export's names are there and it says to ask about that. (A name with the
    /// finished size in it isn't known yet: those are numbered instead.)
    static func wouldAsk(_ items: [ExportRun.Item], scope: [PhotoItem]) -> Bool {
        items.contains { i in
            guard i.options.existing == .ask, i.options.naming?.needsSize != true else { return false }
            return ExportNaming.names(for: scope, options: i.options).contains { FileManager.default.fileExists(atPath: i.folder.appendingPathComponent($0).path) }
        }
    }

    func begin(_ scope: [PhotoItem], model: LibraryModel) {
        model.flushSaves()
        problem = nil
        guard let list = items(photos: model.folder) else { return }
        remember(list)
        if Self.wouldAsk(list, scope: scope) { asking = list } else { run(list, scope, model: model) }
    }

    /// `existing`: the answer to the question.
    func run(_ list: [ExportRun.Item], _ scope: [PhotoItem], existing: Exporter.Existing = .rename, model: LibraryModel) {
        asking = nil
        let jobs = scope.map { ExportJob(item: $0, settings: model.settings(for: $0.id)) }
        running = true
        progress = (0, jobs.count * list.count)
        let flag = EnhanceSession.CancelFlag()
        self.flag = flag
        Task {
            outcomes = await ExportRun.run(jobs, list, existing: existing, cancelled: { flag.isSet }) { done, total in Task { @MainActor in self.progress = (done, total) } }
            running = false
            if LRSystem.harness { for o in outcomes ?? [] { print("export:", o.item.name, "→", o.item.folder.lastPathComponent, o.results.map { r in r.error ?? "\(r.name) \(Int(r.size.width))×\(Int(r.size.height))" }) } }
        }
    }

    func cancel() { flag.set() }
}

extension LibraryModel {
    /// ⌥⇧⌘E: exports the selected photos the way the last export did, no dialog. Opens the dialog
    /// when there was none, when it has a folder to ask for, or when files of the same names are there.
    func exportWithPrevious() {
        let picked = items.filter { selection.contains($0.id) }
        let scope = picked.isEmpty ? [current].compactMap { $0 } : picked
        guard !scope.isEmpty else { return }
        guard let presets = ExportSession.previous(), !presets.contains(where: { $0.destination.base == .later }) else { exportSheet = true; return }
        let list = presets.compactMap { p in p.destination.url(photos: folder).map { ExportRun.Item(name: p.name, options: p.options, folder: $0) } }
        guard list.count == presets.count else { exportSheet = true; return }
        if ExportSession.wouldAsk(list, scope: scope) {
            catalog.showToast("Files with those names are there already", seconds: 2.5)
            exportSheet = true
            return
        }
        flushSaves()
        let jobs = scope.map { ExportJob(item: $0, settings: settings(for: $0.id)) }
        let activity = ActivityCenter.shared.start("Exporting \(jobs.count) photo\(jobs.count == 1 ? "" : "s")"), flag = activity.flag
        Task {
            let r = await ExportRun.run(jobs, list, cancelled: { flag.isSet }) { d, t in Task { @MainActor in activity.detail = "\(d) of \(t)"; activity.fraction = Double(d) / Double(max(1, t)) } }
            ActivityCenter.shared.end(activity)
            let all = r.flatMap(\.results), failed = all.filter { $0.error != nil }
            let to = list.count == 1 ? list[0].folder.lastPathComponent : "\(list.count) folders"
            catalog.showToast(failed.isEmpty ? "Exported \(all.count) photo\(all.count == 1 ? "" : "s") to \(to)" : "Exported \(all.count - failed.count), \(failed.count) failed", seconds: 2.5)
            if let f = failed.first { alert = "\(failed.count) photo\(failed.count == 1 ? "" : "s") couldn't be exported.\n\(f.name): \(f.error ?? "")" }
            if LRSystem.harness { print("export with previous:", all.count, "to", list.map(\.folder.path)) }
        }
    }
}
