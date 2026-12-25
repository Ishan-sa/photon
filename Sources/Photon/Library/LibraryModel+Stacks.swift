import AppKit
import PhotonCore

/// Photo ▸ Stacking. In a folder the stacks are kept with each photo; a collection has its own, which only
/// it shows; smart collections and published folders have none (Lightroom Classic).
extension LibraryModel {
    /// The stack the photo is in where it's being shown.
    func stack(_ id: URL) -> PhotoStack? { catalog.stack(id) }

    var canStack: Bool { isolatedPhoto == nil && collections.canStack }

    /// The selected photos (or the current one), as ⌘G and the like act on.
    var stackTargets: [PhotoItem] {
        let sel = items.filter { selection.contains($0.id) }
        return sel.isEmpty ? [current].compactMap { $0 } : sel
    }

    private var stackList: [(id: URL, stack: PhotoStack?)] { sorted(items).map { ($0.id, stack($0.id)) } }

    private func stackChanges(_ edit: StackEdit) -> [(id: URL, stack: PhotoStack?)] {
        guard canStack else { return [] }
        return StackLayout.changes(edit, selected: Set(stackTargets.map(\.id)), active: currentID, in: stackList)
    }

    /// For the menus: photos in no stack have nothing to take apart, and the top one nowhere up to go.
    func canStack(_ edit: StackEdit) -> Bool {
        guard canStack else { return false }
        switch edit {
        case .group: return selection.count > 1
        case .collapseAll, .expandAll: return items.count > 1
        default: break
        }
        let at = stackTargets.compactMap { i in stackPositions[i.id].map { (id: i.id, index: $0.index, count: $0.count) } }
        switch edit {
        case .split: return at.contains { $0.index > 1 }
        case .moveToTop, .moveUp: return currentID.flatMap { stackPositions[$0] }.map { $0.index > 1 } ?? false
        case .moveDown: return currentID.flatMap { stackPositions[$0] }.map { $0.index < $0.count } ?? false
        case .collapse: return at.contains { stack($0.id)?.collapsed == false }
        case .expand: return at.contains { stack($0.id)?.collapsed == true }
        default: return !at.isEmpty
        }
    }

    func stack(_ edit: StackEdit) {
        guard isolatedPhoto == nil else { return }
        guard canStack else { NSSound.beep(); catalog.showToast("Photos can be stacked in a folder or a collection"); return }
        let changes = stackChanges(edit)
        guard !changes.isEmpty else {
            if !edit.folds || edit == .toggle { NSSound.beep() }
            if edit == .group { catalog.showToast("Select two or more photos to stack") }
            return
        }
        let order = visibleItems.map(\.id), made = Set(changes.compactMap(\.stack?.id))
        guard setStacks(changes, name: edit.folds ? nil : edit.name) else { return }
        showStackTop(order: order)
        let n = items.filter { stack($0.id).map { made.contains($0.id) } ?? false }.count
        switch edit {
        case .group: catalog.showToast("Grouped \(n) photos into a stack")
        case .unstack: catalog.showToast("Unstacked \(changes.count) photos")
        case .toggle, .collapse, .expand: catalog.showToast(changes[0].stack?.collapsed == true ? "Stack collapsed" : "Stack expanded (\(n) photos)")
        case .remove: catalog.showToast("Removed from Stack")
        case .split: catalog.showToast("Stack split")
        default: break
        }
    }

    /// The current photo went under the top of a folded stack: the top one is current then.
    private func showStackTop(order: [URL]) {
        if let cur = currentID, let s = stack(cur), !visibleItems.contains(where: { $0.id == cur }),
           let top = StackLayout.members(stackList).first(where: { $0.stack == s.id })?.ids.first, visibleItems.contains(where: { $0.id == top }) { select(top) }
        keepCurrentVisible(order: order)
    }

    /// Puts photos in stacks (nil: in none) where they're being shown: with the photos, or in the collection.
    /// `name`: the step ⌘Z takes back; nil for folding, which isn't one.
    @discardableResult
    func setStacks(_ changes: [(id: URL, stack: PhotoStack?)], name: String?) -> Bool {
        guard canStack, !changes.isEmpty else { return false }
        if let c = collections.activeCollection {
            let before = changes.map { (id: $0.id, before: stack($0.id), after: $0.stack) }
            guard collections.change(self, { try $0.setStacks(changes, in: c.id) }) != nil else { return false }
            if let name { addStackStep(name, in: c.id, before) }
            return true
        }
        let new = Dictionary(changes.map { ($0.id, $0.stack) }, uniquingKeysWith: { a, _ in a })
        let list = items.compactMap { i -> (PhotoItem, LibraryMetadata)? in
            guard let s = new[i.id] else { return nil }
            var m = metadata(i.id)
            m.stack = s
            return (i, m)
        }
        if let f = name.map({ changeMarks(list, name: $0) }) ?? catalog.set(list) { alert = f; return false }
        return true
    }

    /// Takes a collection's stack step back or makes it again; false when nothing of it is left to do.
    func takeStacks(_ list: [(id: URL, before: PhotoStack?, after: PhotoStack?)], in collection: UUID, back: Bool) -> Bool {
        guard let c = collections.lib[collection] else { return false }
        let new = list.filter { c.stacks[CollectionLibrary.key($0.id)] == (back ? $0.after : $0.before) && c.photos.contains(CollectionLibrary.key($0.id)) }
            .map { (id: $0.id, stack: back ? $0.before : $0.after) }
        guard !new.isEmpty else { return false }
        let order = visibleItems.map(\.id)
        guard collections.change(self, { try $0.setStacks(new, in: collection) }) != nil else { return false }
        keepCurrentVisible(order: order)
        return true
    }

    /// A photo dropped between two of its own open stack goes there in it.
    func dropInStack(_ id: URL, gap: Int, shown: [URL]) -> Bool {
        guard canStack else { return false }
        return setStacks(StackLayout.dropped(id, gap: gap, shown: shown, in: stackList), name: "Reorder Stack")
    }

    /// A photo made from ones in the collection shown (a merge, an enhanced one), stacked with them in their folder,
    /// is on top of them in the collection too.
    func stackInCollection(_ photo: URL, over sources: [URL]) {
        guard let c = collections.activeCollection, c.kind == .collection else { return }
        func key(_ u: URL) -> String { u.resolvingSymlinksInPath().path }
        let from = Set(sources.map(key)), top = key(photo)
        guard let made = items.first(where: { key($0.id) == top })?.id else { return }
        let under = items.filter { !$0.isVirtualCopy && from.contains(key($0.master)) }.map(\.id)
        guard let first = under.first else { return }
        let s = stack(first)
        let ids = [made] + (s.flatMap { s in StackLayout.members(stackList).first { $0.stack == s.id }?.ids } ?? under).filter { $0 != made }
        let id = s?.id ?? UUID().uuidString
        setStacks(ids.enumerated().map { ($1, PhotoStack(id: id, top: $0 == 0, collapsed: s?.collapsed ?? false, place: $0)) }, name: nil)
    }
}
