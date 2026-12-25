import Foundation

// Lightroom Classic's Photo ▸ Stacking. A stack is in the folder (kept with each photo) or in one
// collection (kept with the collection, where only it shows it); these work on either.

/// A command of the Stacking menu, on the selected photos.
public enum StackEdit: String, CaseIterable, Sendable {
    /// The selected photos become one stack, folded, the active one on top.
    case group
    /// The selected photos' stacks come apart.
    case unstack
    /// The selected photos leave their stacks.
    case remove
    /// The selected photos of a stack become one of their own; one photo alone takes those below it along.
    case split
    /// The active photo, in its stack.
    case moveToTop, moveUp, moveDown
    case collapse, expand
    /// S: folds the active photo's stack, or opens it.
    case toggle
    case collapseAll, expandAll

    /// The menu's name for it.
    public var name: String {
        switch self {
        case .group: "Group into Stack"
        case .unstack: "Unstack"
        case .remove: "Remove from Stack"
        case .split: "Split Stack"
        case .moveToTop: "Move to Top of Stack"
        case .moveUp: "Move Up in Stack"
        case .moveDown: "Move Down in Stack"
        case .collapse: "Collapse Stack"
        case .expand: "Expand Stack"
        case .toggle: "Collapse / Expand Stack"
        case .collapseAll: "Collapse All Stacks"
        case .expandAll: "Expand All Stacks"
        }
    }

    /// Only shows or hides photos: not a step to undo.
    public var folds: Bool { [.collapse, .expand, .toggle, .collapseAll, .expandAll].contains(self) }
}

extension StackLayout {
    /// The stacks of two photos or more, each from its top down. `items`: the photos in the order shown.
    public static func members<ID: Hashable>(_ items: [(id: ID, stack: PhotoStack?)]) -> [(stack: String, collapsed: Bool, ids: [ID])] {
        var order: [String] = [], piles: [String: [(id: ID, stack: PhotoStack)]] = [:]
        for (id, s) in items {
            guard let s else { continue }
            if piles[s.id] == nil { order.append(s.id) }
            piles[s.id, default: []].append((id, s))
        }
        return order.compactMap { k in
            guard let pile = piles[k], pile.count > 1 else { return nil }
            let down = pile.enumerated().sorted { a, b in
                if a.element.stack.top != b.element.stack.top { return a.element.stack.top }
                let p = a.element.stack.place ?? .max, q = b.element.stack.place ?? .max
                return p != q ? p < q : a.offset < b.offset
            }
            return (k, pile.contains { $0.stack.collapsed }, down.map(\.element.id))
        }
    }

    /// What a command changes: photos and their new stacks (nil: in none). Empty: there's nothing it can do.
    /// `items`: the photos in the order shown; `active`: the photo shown largest.
    public static func changes<ID: Hashable>(_ edit: StackEdit, selected: Set<ID>, active: ID?, in items: [(id: ID, stack: PhotoStack?)],
                                             newID: () -> String = { UUID().uuidString }) -> [(id: ID, stack: PhotoStack?)] {
        let stacks = members(items)
        var new: [ID: PhotoStack?] = [:]
        /// A stack as it is now; one photo alone is in none.
        func set(_ id: String, _ ids: [ID], collapsed: Bool) {
            for (i, m) in ids.enumerated() { new[m] = .some(ids.count > 1 ? PhotoStack(id: id, top: i == 0, collapsed: collapsed, place: i) : nil) }
        }
        let chosen = selected.isEmpty ? Set([active].compactMap { $0 }) : selected
        let mine = stacks.filter { $0.ids.contains(where: chosen.contains) }
        switch edit {
        case .group:
            // a folded stack comes whole
            let whole = chosen.union(mine.filter(\.collapsed).flatMap(\.ids))
            var ids = items.map(\.id).filter(whole.contains)
            guard ids.count > 1 else { return [] }
            for s in mine where !s.collapsed { set(s.stack, s.ids.filter { !whole.contains($0) }, collapsed: false) }
            if let active, let i = ids.firstIndex(of: active) { ids.insert(ids.remove(at: i), at: 0) }
            set(newID(), ids, collapsed: true)
        case .unstack:
            for s in mine { for m in s.ids { new[m] = .some(nil) } }
        case .remove:
            for s in mine {
                set(s.stack, s.ids.filter { !chosen.contains($0) }, collapsed: s.collapsed)
                for m in s.ids where chosen.contains(m) { new[m] = .some(nil) }
            }
        case .split:
            for s in mine {
                var away = s.ids.filter(chosen.contains)
                if away.count == 1 { away = Array(s.ids[s.ids.firstIndex(of: away[0])!...]) }
                guard away.count < s.ids.count else { continue }
                set(s.stack, s.ids.filter { !away.contains($0) }, collapsed: s.collapsed)
                set(newID(), away, collapsed: s.collapsed)
            }
        case .moveToTop, .moveUp, .moveDown:
            guard let a = active ?? chosen.first, let s = stacks.first(where: { $0.ids.contains(a) }), let i = s.ids.firstIndex(of: a) else { return [] }
            let to = edit == .moveToTop ? 0 : edit == .moveUp ? i - 1 : i + 1
            guard to != i, s.ids.indices.contains(to) else { return [] }
            var ids = s.ids
            ids.insert(ids.remove(at: i), at: to)
            set(s.stack, ids, collapsed: s.collapsed)
        case .collapse, .expand, .toggle, .collapseAll, .expandAll:
            let all = edit == .collapseAll || edit == .expandAll
            let lead = stacks.first { s in active.map(s.ids.contains) ?? false } ?? mine.first
            let fold = edit == .toggle ? !(lead?.collapsed ?? true) : edit == .collapse || edit == .collapseAll
            let which = all ? stacks : edit == .toggle ? [lead].compactMap { $0 } : mine
            let theirs = Set(which.map(\.stack))
            // (their order stays unsaid when it was)
            for (id, s) in items { if var s, theirs.contains(s.id), s.collapsed != fold { s.collapsed = fold; new[id] = .some(s) } }
        }
        return items.compactMap { i in
            guard let n = new[i.id], n != i.stack else { return nil }
            return (i.id, n)
        }
    }

    /// The stacks after a photo was dropped between two others of its own open stack: its new order, or nothing
    /// when it wasn't dropped inside it. `shown`: the photos as shown; `gap`: 0 is before the first of them.
    public static func dropped<ID: Hashable>(_ photo: ID, gap: Int, shown: [ID], in items: [(id: ID, stack: PhotoStack?)]) -> [(id: ID, stack: PhotoStack?)] {
        guard let s = members(items).first(where: { $0.ids.contains(photo) }), !s.collapsed, (0...shown.count).contains(gap) else { return [] }
        let before = gap > 0 ? shown[gap - 1] : nil, after = gap < shown.count ? shown[gap] : nil
        guard [before, after].compactMap({ $0 }).contains(where: { $0 != photo && s.ids.contains($0) }) else { return [] }
        var ids = s.ids.filter { $0 != photo }
        if let after, after != photo, let i = ids.firstIndex(of: after) { ids.insert(photo, at: i) }
        else if let before, before != photo, let i = ids.firstIndex(of: before) { ids.insert(photo, at: i + 1) }
        guard ids != s.ids, ids.count == s.ids.count else { return [] }
        let had = Dictionary(items.map { ($0.id, $0.stack) }, uniquingKeysWith: { a, _ in a })
        return ids.enumerated().compactMap { i, id in
            let n = PhotoStack(id: s.stack, top: i == 0, collapsed: false, place: i)
            return had[id] == .some(n) ? nil : (id, n)
        }
    }

    /// The photos with each stack's together, from its top down, where its top is (or the first of them shown).
    public static func together<ID: Hashable>(_ items: [(id: ID, stack: PhotoStack?)]) -> [ID] {
        let stacks = members(items)
        guard !stacks.isEmpty else { return items.map(\.id) }
        var under: [ID: [ID]] = [:], moved = Set<ID>()
        for s in stacks { under[s.ids[0]] = Array(s.ids.dropFirst()); moved.formUnion(s.ids.dropFirst()) }
        return items.flatMap { i in moved.contains(i.id) ? [] : [i.id] + (under[i.id] ?? []) }
    }
}
