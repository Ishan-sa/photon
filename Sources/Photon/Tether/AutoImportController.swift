import AppKit
import Observation
import PhotonCore

/// File ▸ Auto Import: photos saved into a watched folder (by the camera maker's own program, say) are moved
/// to their destination and shown.
@MainActor @Observable final class AutoImportController {
    static let shared = AutoImportController()

    var draft: ArrivalDraft?
    private(set) var isOn = false
    private(set) var count = 0
    private(set) var trouble: String?

    @ObservationIgnored weak var model: LibraryModel?
    @ObservationIgnored private var watch: FolderWatch?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var options: ArrivalOptions?
    @ObservationIgnored private var first = false
    /// Seconds between looks at the folder.
    @ObservationIgnored var every = 1.0

    static func fresh() -> ArrivalOptions {
        ArrivalOptions(destination: FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser, session: "Auto Imported Photos")
    }

    func showSettings(_ m: LibraryModel) {
        model = m
        let p = TetherPreferences.load().autoImport
        draft = ArrivalDraft(p.options ?? Self.fresh(), kind: .autoImport, watched: p.folder)
    }

    /// OK in the settings. The folder has to be empty when it's chosen, as in Lightroom.
    static func problem(_ d: ArrivalDraft, was: URL?) -> String? {
        guard let f = d.watched else { return "Choose the folder to watch." }
        if let r = FolderWatch.refusal(f, d.options) { return r.localizedDescription }
        if was.map({ SafeFiles.same($0, f) }) != true {
            let n = FolderWatch.photos(in: f).count
            if n > 0 { return "“\(f.lastPathComponent)” has \(n) photo\(n == 1 ? "" : "s") in it. Choose an empty folder: what's in a watched folder is moved out of it." }
        }
        return nil
    }

    func use(_ d: ArrivalDraft) {
        var p = TetherPreferences.load()
        p.autoImport.folder = d.watched
        p.autoImport.options = d.options
        save(p)
        if isOn { stop(); start(p.autoImport, shows: true) }
    }

    /// Enable Auto Import. Without a folder yet, its settings come first.
    func toggle(_ m: LibraryModel) {
        model = m
        var p = TetherPreferences.load()
        if !isOn, p.autoImport.folder == nil { showSettings(m); return }
        p.autoImport.enabled = !isOn
        save(p)
        if isOn { stop() } else { start(p.autoImport, shows: true) }
    }

    /// At launch, when it was left on. A check run never picks up anybody's watched folder by itself.
    func resume(_ m: LibraryModel) {
        model = m
        guard !QuietRun.on, !isOn else { return }
        let p = TetherPreferences.load().autoImport
        if p.enabled { start(p, shows: false) }
    }

    private func save(_ p: TetherPreferences) {
        do { try p.save() } catch { model?.catalog.showToast("The Auto Import settings couldn't be saved: \(error.localizedDescription)", seconds: 4) }
    }

    private func start(_ a: TetherPreferences.AutoImport, shows: Bool) {
        guard let folder = a.folder else { return }
        let o = a.options ?? Self.fresh()
        do {
            let w = try FolderWatch(folder: folder, options: o, recipe: o.recipe(presets: Preset.builtIns + PresetLibrary.shared.presets))
            watch = w; options = o; first = shows; isOn = true; trouble = nil; count = 0
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    let s = await w.scan()
                    guard let self, !Task.isCancelled || !s.arrived.isEmpty else { break }
                    self.took(s, o)
                    try? await Task.sleep(for: .seconds(self.every))
                }
                await w.close()
            }
        } catch {
            isOn = false
            model?.alert = "Auto Import isn't on: \(error.localizedDescription)"
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil; watch = nil; isOn = false
    }

    private func took(_ s: FolderWatch.Scan, _ o: ArrivalOptions) {
        for a in s.arrived {
            if a.isNewFrame { count += 1 }
            if let n = a.note { model?.catalog.showToast(n, seconds: 5) }
            if model?.arrive(a, session: o.session, in: o.sessionFolder, advance: o.autoAdvance, first: first) == true { first = false }
        }
        if let p = s.problems.first {
            trouble = p.words
            model?.catalog.showToast(p.words + (s.problems.count > 1 ? " (and \(s.problems.count - 1) more)" : ""), seconds: 6)
        }
    }
}
