import AppKit
import ImageIO
import Observation
import PhotonCore

/// The Import window's state (⇧⌘I, Lightroom Classic's Import): a source, its photos with check
/// marks, Add or Copy, and the copy's options. The listing and copying are PhotonCore's
/// `PhotoImporter`, the same code as `photon-cli import`.
@MainActor @Observable
final class ImportSession {
    enum Source: Equatable {
        case folder(URL)
        case files([URL])

        var urls: [URL] {
            switch self {
            case .folder(let u): [u]
            case .files(let list): list
            }
        }
        var title: String {
            switch self {
            case .folder(let u): u.lastPathComponent
            case .files(let list): list.count == 1 ? list[0].lastPathComponent : "\(list.count) chosen photos"
            }
        }
        var folder: URL? { if case .folder(let u) = self { u } else { nil } }
    }

    private static let defaults = UserDefaults.standard

    var source: Source?
    var includeSubfolders = UserDefaults.standard.bool(forKey: "import.subfolders") {
        didSet { Self.defaults.set(includeSubfolders, forKey: "import.subfolders"); if source?.folder != nil { reload() } }
    }
    /// The source's photos, in the chosen order.
    private(set) var candidates: [ImportCandidate] = []
    private(set) var loading = false
    /// Photos with a check mark: the ones Import brings in.
    var checked: Set<URL> = []
    var sort = ImportSort(rawValue: UserDefaults.standard.string(forKey: "import.sort") ?? "") ?? .captureTime {
        didSet { Self.defaults.set(sort.rawValue, forKey: "import.sort"); candidates = PhotoImporter.sorted(candidates, by: sort) }
    }
    /// Copy into `destination` (true) or Add, using the photos where they are (false).
    var copy = UserDefaults.standard.bool(forKey: "import.copy") {
        didSet { Self.defaults.set(copy, forKey: "import.copy"); refreshDuplicates() }
    }
    var destination: URL? = UserDefaults.standard.string(forKey: "import.destination").map { URL(fileURLWithPath: $0, isDirectory: true) } {
        didSet { Self.defaults.set(destination?.path, forKey: "import.destination"); refreshDuplicates() }
    }
    var byDate = UserDefaults.standard.bool(forKey: "import.byDate") {
        didSet { Self.defaults.set(byDate, forKey: "import.byDate"); refreshDuplicates() }
    }
    var withPartner = UserDefaults.standard.bool(forKey: "import.withJPEG") {
        didSet { Self.defaults.set(withPartner, forKey: "import.withJPEG") }
    }
    var skipDuplicates = UserDefaults.standard.object(forKey: "import.skipDuplicates") as? Bool ?? true {
        didSet { Self.defaults.set(skipDuplicates, forKey: "import.skipDuplicates"); refreshDuplicates() }
    }
    /// Apply During Import: a develop preset, a metadata preset and keywords for every photo brought in.
    var developPreset = UserDefaults.standard.string(forKey: "import.developPreset").flatMap(UUID.init) {
        didSet { Self.defaults.set(developPreset?.uuidString, forKey: "import.developPreset") }
    }
    var metadataPreset = UserDefaults.standard.string(forKey: "import.metadataPreset") {
        didSet { Self.defaults.set(metadataPreset, forKey: "import.metadataPreset") }
    }
    var keywords = UserDefaults.standard.string(forKey: "import.keywords") ?? "" {
        didSet { Self.defaults.set(keywords, forKey: "import.keywords") }
    }
    var developPresets: [Preset] { Preset.builtIns + PresetLibrary.shared.presets }

    /// What Apply During Import puts on the photos; the keywords join the Keyword List.
    private func recipe(_ model: LibraryModel) -> ArrivalRecipe {
        let p = MetadataPresetList.shared.named(metadataPreset).map(model.ready)
        return ArrivalRecipe(texts: p?.texts ?? PhotoTexts(), keywords: (p?.keywords ?? []) + (LibraryMetadata.parseKeywords(keywords).isEmpty ? [] : model.keywords.take(keywords, model: model)),
                             develop: developPresets.first { $0.id == developPreset })
    }

    /// Append to the photos already open instead of showing only the imported ones.
    var addToOpen = false
    /// Recently used source folders, newest first.
    private(set) var recents: [URL] = (UserDefaults.standard.stringArray(forKey: "import.recentSources") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    /// Copy: suspected duplicates (a file with the same name and size already where it would go) → that file.
    private(set) var duplicates: [URL: URL] = [:]
    private(set) var running = false
    private(set) var progress = (done: 0, total: 0)
    var problem: String?

    @ObservationIgnored private var anchor: URL?
    @ObservationIgnored private var loadToken = 0
    @ObservationIgnored private var thumbCache: [URL: NSImage] = [:]

    init(source: Source? = nil) {
        if let source { setSource(source) }
    }

    // MARK: Source

    func setSource(_ s: Source) {
        source = s
        if let f = s.folder {
            let list = [f] + recents.filter { $0.standardizedFileURL != f.standardizedFileURL }
            recents = Array(list.prefix(8))
            Self.defaults.set(recents.map(\.path), forKey: "import.recentSources")
        }
        reload()
    }

    /// Recent sources still there (a card that's been ejected drops out until it's back).
    var availableRecents: [URL] { recents.filter { FileManager.default.fileExists(atPath: $0.path) } }

    /// Lists the source's photos off the main thread; every photo starts checked.
    func reload() {
        guard let source else { return }
        loadToken += 1
        let token = loadToken, urls = source.urls, sub = includeSubfolders, sort = sort
        loading = true
        problem = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { PhotoImporter.sorted(try PhotoImporter.candidates(in: urls, includeSubfolders: sub), by: sort) }
            await MainActor.run {
                guard token == self.loadToken else { return }
                self.loading = false
                switch result {
                case .success(let list):
                    self.candidates = list
                    self.checked = Set(list.map(\.id))
                case .failure(let e):
                    self.candidates = []
                    self.checked = []
                    self.problem = "Can't read “\(source.title)”: \(e.localizedDescription)"
                }
                self.anchor = nil
                self.refreshDuplicates()
            }
        }
    }

    /// A memory card or other removable disk: Copy is the safer choice (Lightroom only offers Copy for cards).
    var sourceIsRemovable: Bool {
        guard let u = source?.urls.first else { return false }
        return (try? u.resourceValues(forKeys: [.volumeIsRemovableKey]))?.volumeIsRemovable == true
    }

    // MARK: Check marks

    /// Click: toggles one photo. Shift-click: every photo from the last one clicked to this one
    /// takes this one's new state (Lightroom's range).
    func toggle(_ id: URL, range: Bool = false) {
        let on = !checked.contains(id)
        if range, let a = anchor, let i = candidates.firstIndex(where: { $0.id == a }), let j = candidates.firstIndex(where: { $0.id == id }) {
            let ids = candidates[min(i, j)...max(i, j)].map(\.id)
            if on { checked.formUnion(ids) } else { checked.subtract(ids) }
        } else if on { checked.insert(id) } else { checked.remove(id) }
        anchor = id
    }

    func checkAll() { checked = Set(candidates.map(\.id)) }
    func uncheckAll() { checked = [] }

    /// Checks only these photos (file names), for the harness.
    func checkOnly(_ names: [String]) {
        let keys = Set(names.map { $0.lowercased() })
        checked = Set(candidates.filter { c in
            keys.contains(c.name.lowercased()) || keys.contains(c.master.deletingPathExtension().lastPathComponent.lowercased())
        }.map(\.id))
    }

    // MARK: What Import will do

    var options: ImportOptions {
        ImportOptions(destination: copy ? destination : nil, byDate: byDate, withPartner: withPartner, skipDuplicates: skipDuplicates)
    }

    /// Checked photos, in order.
    var chosen: [ImportCandidate] { candidates.filter { checked.contains($0.id) } }

    /// How many photos Import brings in (Copy leaves suspected duplicates out).
    var importCount: Int {
        copy && skipDuplicates ? chosen.filter { duplicates[$0.id] == nil }.count : chosen.count
    }

    var canImport: Bool { !running && !loading && !chosen.isEmpty && (!copy || destination != nil) }

    private func refreshDuplicates() {
        guard copy, destination != nil, skipDuplicates, !candidates.isEmpty else { duplicates = [:]; return }
        let plan = PhotoImporter.plan(candidates, options: options)
        duplicates = Dictionary(plan.duplicates.compactMap { s in s.existing.map { (s.candidate.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    /// Where a copy goes, for the options column ("Shoots/2026/2026-12-17").
    var destinationExample: String? {
        guard let d = destination else { return nil }
        let sample = chosen.first?.date ?? Date()
        return byDate ? d.lastPathComponent + "/" + PhotoImporter.dateFolder(sample) : d.lastPathComponent
    }

    // MARK: Import

    /// Imports the checked photos and shows them in the window (only them, like Lightroom's
    /// Previous Import, unless "Add to the photos already open"). Copy copies first, off the main thread.
    func run(into model: LibraryModel, then done: @escaping @MainActor () -> Void = {}) {
        guard canImport else { return }
        let list = chosen
        let merge = addToOpen
        let recipe = recipe(model)
        model.flushSaves()
        guard copy, let dest = destination else {
            let urls = list.map(\.master)
            guard !recipe.isEmpty else {
                finish(model, urls: urls, merge: merge, note: nil)
                done()
                return
            }
            // (added to the open photos: those that are open already stay as they are)
            let open = merge ? Set(model.items.map { CollectionLibrary.key($0.master) }) : []
            running = true
            problem = nil
            progress = (0, 0)
            Task.detached(priority: .userInitiated) {
                let failed = recipe.apply(to: urls.filter { !open.contains(CollectionLibrary.key($0)) })
                await MainActor.run {
                    self.running = false
                    self.finish(model, urls: urls, merge: merge, note: Self.unsaved(failed))
                    done()
                }
            }
            return
        }
        running = true
        problem = nil
        let plan = PhotoImporter.plan(list, options: options)
        progress = (0, plan.copies.count)
        Task.detached(priority: .userInitiated) {
            let r = PhotoImporter.perform(plan) { d, t in
                Task { @MainActor in self.progress = (d, t) }
            }
            let failed = recipe.apply(to: r.imported)
            await MainActor.run {
                self.running = false
                var notes: [String] = []
                if !r.duplicates.isEmpty {
                    notes.append("\(r.duplicates.count) suspected duplicate\(r.duplicates.count == 1 ? " was" : "s were") already in “\(dest.lastPathComponent)” and not copied again.")
                }
                if !r.failures.isEmpty {
                    notes.append("\(r.failures.count) couldn't be copied: " + r.failures.prefix(5).map { "\($0.source.lastPathComponent) (\($0.reason))" }.joined(separator: "; "))
                }
                if let n = Self.unsaved(failed) { notes.append(n) }
                // nothing new (all duplicates): show the copies already there
                let urls = r.imported.isEmpty ? r.duplicates : r.imported
                if urls.isEmpty {
                    self.problem = notes.joined(separator: " ")
                    return
                }
                self.finish(model, urls: urls, merge: merge, note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
                if LRSystem.harness || CommandLine.arguments.contains("--import-sheet") {
                    print("import: copied \(r.imported.map(\.lastPathComponent)) partners \(r.partners.map(\.lastPathComponent)) sidecars \(r.sidecars.map(\.lastPathComponent)) duplicates \(r.duplicates.map(\.lastPathComponent)) failed \(r.failures.count)")
                }
                done()
            }
        }
    }

    private static func unsaved(_ failed: [(photo: URL, reason: String)]) -> String? {
        failed.isEmpty ? nil : "\(failed.count) came in, but the keywords, metadata or develop settings couldn't be saved: "
            + failed.prefix(5).map { "\($0.photo.lastPathComponent) (\($0.reason))" }.joined(separator: "; ")
    }

    private func finish(_ model: LibraryModel, urls: [URL], merge: Bool, note: String?) {
        model.open(urls: urls, name: "Previous Import", merge: merge)
        if urls.count > 1 { model.goToGrid() }
        model.importSession = nil
        if let note { model.alert = note }
    }

    // MARK: Panels

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Choose"
        p.message = "Choose a folder, card or drive to import from"
        if let f = source?.folder ?? recents.first { p.directoryURL = f }
        if p.runModal() == .OK, let u = p.url { setSource(.folder(u)) }
    }

    func choosePhotos() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .rawImage]
        p.prompt = "Choose"
        p.message = "Choose the photos to import (a RAW's JPEG comes along as its partner)"
        if let f = source?.folder ?? recents.first { p.directoryURL = f }
        if p.runModal() == .OK, !p.urls.isEmpty { setSource(.files(p.urls)) }
    }

    func chooseDestination() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Copy Here"
        p.message = "Choose where the copies go"
        if let d = destination { p.directoryURL = d }
        if p.runModal() == .OK, let u = p.url { destination = u }
    }

    // MARK: Thumbnails

    /// A small thumbnail, made off the main thread from the file's embedded preview when it has one.
    func thumbnail(_ c: ImportCandidate) async -> NSImage? {
        if let t = thumbCache[c.id] { return t }
        let url = c.thumbnailSource
        let cg = await Task.detached(priority: .utility) { Self.makeThumbnail(url) }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbCache[c.id] = img
        return img
    }

    nonisolated static func makeThumbnail(_ url: URL) -> CGImage? {
        if PhotoScanner.isVideo(url) { return VideoFrames.thumbnail(url, at: 0, maxPixel: 256, exact: false) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 256]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Harness flags for the Import window, run after `--open` loads its folder:
///   --import-sheet <folder or photo,photo>   open Import on that source and print what it lists
///   --import-subfolders  --import-copy <dest>  --import-by-date  --import-with-jpeg
///   --import-allow-duplicates  --import-merge  --import-sort name
///   --import-separate-jpegs   turns on Settings ▸ General's "Treat JPEG files next to raw files as separate photos"
///   --import-only a.ARW,b    check only these   --import-uncheck a.ARW,b   uncheck these
///   --import-keys "cmd+d cmd+a"  key presses sent to the sheet (as --lr-keys)
///   --import-clicks "a.JPG shift:c.JPG"   clicks on photos' cells (shift: a ⇧-click range)
///   --import-develop "Name"  --import-metadata "Name"  --import-keywords "a, b"   Apply During Import
///   --import-snapshot out.png   the window with the sheet (out.sheet.png is the sheet alone)
///   --import-run                press Import, then print what the window shows
enum ImportHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        func list(_ flag: String) -> [String] { value(flag)?.split(separator: ",").map(String.init) ?? [] }
        guard let src = value("--import-sheet") else { return }
        let s = ImportSession()
        s.includeSubfolders = a.contains("--import-subfolders")
        s.copy = value("--import-copy") != nil
        s.destination = value("--import-copy").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? s.destination
        s.byDate = a.contains("--import-by-date")
        s.withPartner = a.contains("--import-with-jpeg")
        let wasSeparate = LibraryPreferences.separateJPEGs
        if a.contains("--import-separate-jpegs") { LibraryPreferences.separateJPEGs = true }
        defer { LibraryPreferences.separateJPEGs = wasSeparate }
        s.skipDuplicates = !a.contains("--import-allow-duplicates")
        s.addToOpen = a.contains("--import-merge")
        if value("--import-sort") == "name" { s.sort = .name } else { s.sort = .captureTime }
        s.developPreset = value("--import-develop").flatMap { n in s.developPresets.first { $0.name == n }?.id }
        s.metadataPreset = value("--import-metadata"); s.keywords = value("--import-keywords") ?? ""
        let paths = src.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        var dir: ObjCBool = false
        let isFolder = paths.count == 1 && FileManager.default.fileExists(atPath: paths[0].path, isDirectory: &dir) && dir.boolValue
        s.setSource(isFolder ? .folder(paths[0]) : .files(paths))
        model.importSession = s
        for _ in 0..<100 where s.loading { try? await Task.sleep(for: .milliseconds(100)) }
        if !list("--import-only").isEmpty { s.checkOnly(list("--import-only")) }
        for n in list("--import-uncheck") {
            if let c = s.candidates.first(where: { $0.name.lowercased() == n.lowercased() }), s.checked.contains(c.id) { s.toggle(c.id) }
        }
        if let keys = value("--import-keys") {
            try? await Task.sleep(for: .milliseconds(500))
            let sheet = NSApp.windows.first { $0.sheetParent != nil && $0.isVisible }
            print("import: the cursor is in a field: \(sheet?.firstResponder is NSTextView)")
            for k in keys.split(separator: " ") {
                LibraryHarness.press(String(k), in: sheet)
                try? await Task.sleep(for: .milliseconds(200))
                print("import key \(k): \(s.checked.count) of \(s.candidates.count) checked; library selection \(model.selection.count)")
            }
        }
        for spec in (value("--import-clicks") ?? "").split(separator: " ").map(String.init) {
            let shift = spec.hasPrefix("shift:")
            let name = shift ? String(spec.dropFirst(6)) : spec
            if let c = s.candidates.first(where: { $0.name.lowercased() == name.lowercased() }) { s.toggle(c.id, range: shift) }
            print("import click \(spec): checked \(s.chosen.map(\.name))")
        }
        print("import sheet: from \(s.source?.title ?? "-") (\(s.includeSubfolders ? "with" : "no") subfolders) \(s.copy ? "copy to \(s.destination?.path ?? "-")\(s.byDate ? " by date" : "")\(s.withPartner ? " +jpeg" : "")" : "add");",
              "\(s.checked.count) of \(s.candidates.count) selected; import \(s.importCount); duplicates \(s.duplicates.count)\(s.problem.map { "; problem: \($0)" } ?? "")")
        for c in s.candidates {
            print("  [\(s.checked.contains(c.id) ? "x" : " ")] \(c.name)\(c.item.badge.map { " <\($0)>" } ?? "")\(c.companion.map { " + \($0.lastPathComponent)" } ?? "")\(c.sidecars.isEmpty ? "" : " sidecars " + c.sidecars.map(\.lastPathComponent).joined(separator: ","))",
                  c.captureDate != nil ? "captured" : "file date", PhotoImporter.dateFolder(c.date), s.duplicates[c.id] != nil ? "DUPLICATE" : "", "| \(c.item.editingNote)")
        }
        try? await Task.sleep(for: .milliseconds(1500))          // thumbnails
        if let out = value("--import-snapshot") { Debug.snapshot(model, to: URL(fileURLWithPath: out)) }
        guard a.contains("--import-run") else { return }
        s.run(into: model)
        for _ in 0..<200 where model.importSession != nil && (s.running || s.problem == nil) { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
        print("after import: title “\(model.title)” items \(model.items.map(\.id.lastPathComponent)) current \(model.current?.id.lastPathComponent ?? "-")",
              "module \(model.module.rawValue) view \(model.viewLayout.rawValue) sheet \(model.importSession == nil ? "closed" : "open") alert \(model.alert ?? "-")")
    }
}
