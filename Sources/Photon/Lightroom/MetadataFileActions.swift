import PhotonCore
import SwiftUI

/// Metadata ▸ Save Metadata to File (⌘S) and Read Metadata from File, on the selected photos or the current one.
extension LibraryModel {
    private var metadataPhotos: [PhotoItem] {
        let ids = selection.isEmpty ? Set([currentID].compactMap { $0 }) : selection
        return items.filter { ids.contains($0.id) }
    }

    /// Virtual copies have no file of their own to save to or read from.
    private func originals(_ what: String) -> [PhotoItem] {
        let all = metadataPhotos, list = all.filter { !$0.isVirtualCopy }
        if list.isEmpty, !all.isEmpty { catalog.showToast("Virtual copies have no metadata file to \(what)", seconds: 2.5) }
        return list
    }

    func saveMetadataToFile() {
        if isChanging { endChange() }
        struct Job: Sendable { let item: PhotoItem; let marks: LibraryMetadata; let settings: EditSettings? }
        let jobs = originals("save to").map { Job(item: $0, marks: metadata($0.id), settings: $0.isVideo ? nil : settings(for: $0.id)) }
        guard !jobs.isEmpty else { return }
        let list = keywords.list
        // after whatever is still being saved, so an .xmp is never written by two at once
        LibraryCatalog.inOrder { [weak self] in
            var left: [String] = [], problems: [String] = []
            for j in jobs {
                do { for l in try MetadataFiles.save(j.item, marks: j.marks, settings: j.settings, keywords: list).left where !left.contains(l) { left.append(l) } }
                catch { problems.append("\(j.item.master.lastPathComponent): \(error.localizedDescription)") }
            }
            let done = jobs.count - problems.count, notWritten = left, failed = problems
            Task { @MainActor in
                guard let self else { return }
                if !failed.isEmpty { self.alert = "Metadata couldn’t be saved for \(failed.count == 1 ? "one photo" : "\(failed.count) photos").\n" + failed.prefix(5).joined(separator: "\n") }
                guard done > 0 else { return }
                self.forgetInfo(jobs.map(\.item))
                let saved = "Saved metadata to \(done == 1 ? "file" : "\(done) files")"
                self.catalog.showToast(notWritten.isEmpty ? saved : saved + ". Only in Photon: " + notWritten.joined(separator: ", "), seconds: notWritten.isEmpty ? 1.6 : 4)
            }
        }
    }

    /// Lightroom asks first, as its Read can't be taken back whole; here one ⌘Z does.
    func readMetadataFromFile() {
        if isChanging { endChange() }
        let list = originals("read from")
        guard !list.isEmpty else { return }
        let now = list.map { ($0, metadata($0.id), $0.isVideo ? EditSettings() : settings(for: $0.id)) }
        LibraryCatalog.inOrder { [weak self] in
            var found: [(PhotoItem, MetadataFiles.Found)] = []
            for (item, m, s) in now { if let f = MetadataFiles.read(item, over: m, settings: s) { found.append((item, f)) } }
            let result = found
            Task { @MainActor in self?.take(result, of: list.count) }
        }
    }

    /// What the Metadata panel read from the files, to be read again.
    private func forgetInfo(_ list: [PhotoItem]) {
        for i in list { infoCache[i.id] = nil }
        folderListingMemo = nil
    }

    private func take(_ found: [(PhotoItem, MetadataFiles.Found)], of count: Int) {
        guard !found.isEmpty else {
            catalog.showToast(count == 1 ? "This photo has no metadata in it or beside it" : "These photos have no metadata in them or beside them", seconds: 2.5)
            return
        }
        forgetInfo(found.map(\.0))
        readMetadata(found)
        let none = count - found.count
        catalog.showToast("Read metadata from \(found.count == 1 ? "file" : "\(found.count) files")" + (none > 0 ? "; \(none) had none" : ""), seconds: 1.8)
    }
}

/// The two in the Metadata menu.
struct MetadataFileItems: View {
    let model: LibraryModel
    var body: some View {
        Button("Save Metadata to File") { model.saveMetadataToFile() }.keyboardShortcut("s", modifiers: .command)
            .disabled(model.current == nil || model.module == .book)      // (Create Saved Book there)
        Button("Read Metadata from File") { model.readMetadataFromFile() }.disabled(model.current == nil)
    }
}
