import AppKit
import PhotonCore

/// Snapshots (named versions saved in the photo's sidecar) and virtual copies (extra,
/// independent sets of edits for one photo, each in its own sidecar).
extension LibraryModel {
    // MARK: Snapshots

    /// Photo ▸ New Snapshot: saves the current settings under a name (the date and time unless
    /// one is given, ready to be renamed in the Snapshots panel).
    func newSnapshot(named name: String? = nil) {
        guard let id = currentID else { return }
        if isChanging { endChange() }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let snap = Snapshot(name: trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? Snapshot.defaultName(), settings: edit)
        storeSnapshots(snapshots(for: id) + [snap], for: id)
        if name == nil { renamingSnapshot = snap.id }
    }

    /// Puts a snapshot's settings on the photo, as one undo step.
    func applySnapshot(_ snapID: UUID) {
        guard let id = currentID, let snap = snapshots(for: id).first(where: { $0.id == snapID }) else { return }
        change(label: "Snapshot: \(snap.name)") { $0 = snap.settings }
        if let l = selectedLayerID, !snap.settings.layers.contains(where: { $0.id == l }) { selectedLayerID = nil }
        if let g = selectedGuide, g >= snap.settings.guides.count { selectedGuide = nil }
    }

    func renameSnapshot(_ snapID: UUID, to name: String) {
        guard let id = currentID else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = snapshots(for: id)
        guard !n.isEmpty, let i = list.firstIndex(where: { $0.id == snapID }), list[i].name != n else { return }
        list[i].name = n
        storeSnapshots(list, for: id)
    }

    /// Right-click ▸ Update with Current Settings.
    func updateSnapshot(_ snapID: UUID) {
        guard let id = currentID else { return }
        if isChanging { endChange() }
        var list = snapshots(for: id)
        guard let i = list.firstIndex(where: { $0.id == snapID }) else { return }
        list[i].settings = edit
        storeSnapshots(list, for: id)
    }

    func deleteSnapshot(_ snapID: UUID) {
        guard let id = currentID else { return }
        if renamingSnapshot == snapID { renamingSnapshot = nil }
        storeSnapshots(snapshots(for: id).filter { $0.id != snapID }, for: id)
    }

    // MARK: Virtual copies

    /// Photo ▸ Create Virtual Copy: a second, independent set of edits for the current photo,
    /// starting from its current settings, shown next to it in the filmstrip and selected.
    func createVirtualCopy() {
        guard let item = current else { return }
        if isChanging { endChange() }
        let taken = Set(VirtualCopy.indices(of: item.master)).union(items.filter { $0.master == item.master }.compactMap(\.copyIndex))
        let copy = item.virtualCopy((taken.max() ?? 0) + 1)
        let s = edit
        do {
            LibraryCatalog.finishWrites()
            try Sidecar.save(s, snapshots: [], for: copy.id)
        } catch {
            alert = error.localizedDescription
            return
        }
        insertVirtualCopy(copy, settings: s)
        select(copy.id)
    }

    /// Filmstrip ▸ Remove Virtual Copy…: asks, then deletes only that copy's sidecar.
    func confirmRemoveVirtualCopy(_ id: URL) {
        guard let item = items.first(where: { $0.id == id }), let label = item.copyLabel else { return }
        let a = NSAlert()
        a.messageText = "Remove \(label) of “\(item.master.lastPathComponent)”?"
        a.informativeText = "This copy's edits and snapshots are deleted. The photo and its other versions aren't touched."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { removeVirtualCopy(id) }
    }

    /// Deletes a virtual copy: its sidecar goes to the Trash (deleted where there is no Trash).
    func removeVirtualCopy(_ id: URL) {
        guard VirtualCopy.parse(id) != nil, items.contains(where: { $0.id == id }) else { return }
        if isChanging { endChange() }
        let file = Sidecar.url(for: id)
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) {
            do {
                if (try? fm.trashItem(at: file, resultingItemURL: nil)) == nil { try fm.removeItem(at: file) }
            } catch {
                alert = "Couldn't remove the copy: \(error.localizedDescription)"
                return
            }
            FileHygiene.dropAppleDouble(for: file)
        }
        forgetVirtualCopy(id)
    }
}
