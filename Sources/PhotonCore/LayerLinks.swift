import Foundation

// Layer ▸ Link Layers / Unlink Layers / Select Linked Layers (owner: track 3).
//
// Photoshop's linked layers: layers that share a link move and transform together (Move tool,
// Free Transform, nudges, flips) though only one of them is selected. A layer belongs to at most
// one link (`DocLayer.link`); ⇧-clicking its link icon turns the link off for that layer alone
// (`linkDisabled`, a red X on the icon) until it is ⇧-clicked again. Saved in `.photon` and in
// PSD as Photoshop does: image resource 1026 (a 2-byte link group per layer record, 0 = none) and
// 1072 (1 byte per record: the link enabled).

extension PhotonDocument {
    /// `ids` with every layer linked to them (through links that are on), in document order.
    public func withLinked(_ ids: [UUID]) -> [UUID] {
        let all = allLayers
        let groups = Set(ids.compactMap { id in all.first { $0.id == id }.flatMap { $0.linkDisabled ? nil : $0.link } })
        guard !groups.isEmpty else { return ids }
        var out = ids, seen = Set(ids)
        for l in all where !l.linkDisabled {
            if let g = l.link, groups.contains(g), seen.insert(l.id).inserted { out.append(l.id) }
        }
        return out
    }

    /// The layers linked to `id` (itself included when it has a link), in document order.
    public func linkedLayers(of id: UUID) -> [UUID] {
        guard let g = layer(id)?.link else { return [] }
        return allLayers.filter { $0.link == g }.map(\.id)
    }

    /// True when every one of `ids` (two or more) shares one link: the chain button then unlinks.
    public func areLinked(_ ids: [UUID]) -> Bool {
        let links = ids.map { layer($0)?.link }
        guard let first = links.first, let g = first else { return false }
        return links.allSatisfy { $0 == g }
    }

    /// Layer ▸ Link Layers: the layers (two or more) share a new link. Others they were linked
    /// with keep their old link among themselves (a link left with one layer goes away).
    @discardableResult
    public mutating func link(_ ids: [UUID]) -> Bool {
        let real = ids.filter { layer($0) != nil }
        guard Set(real).count >= 2 else { return false }
        let g = UUID()
        for id in real { update(id) { $0.link = g; $0.linkDisabled = false } }
        pruneLinks()
        return true
    }

    /// Layer ▸ Unlink Layers: the layers leave their links.
    @discardableResult
    public mutating func unlink(_ ids: [UUID]) -> Bool {
        var changed = false
        for id in ids where layer(id)?.link != nil {
            update(id) { $0.link = nil; $0.linkDisabled = false }
            changed = true
        }
        if changed { pruneLinks() }
        return changed
    }

    /// The chain button: unlink when the layers are all linked together, else link them.
    @discardableResult
    public mutating func toggleLink(_ ids: [UUID]) -> Bool {
        areLinked(ids) ? unlink(ids) : link(ids)
    }

    /// ⇧-click on a link icon: that layer's link off (red X) or back on.
    @discardableResult
    public mutating func toggleLinkEnabled(_ id: UUID) -> Bool {
        guard layer(id)?.link != nil else { return false }
        update(id) { $0.linkDisabled.toggle() }
        return true
    }

    /// Links that only one layer still has are cleared.
    public mutating func pruneLinks() {
        var count: [UUID: Int] = [:]
        for l in allLayers { if let g = l.link { count[g, default: 0] += 1 } }
        for l in allLayers { if let g = l.link, count[g, default: 0] < 2 { update(l.id) { $0.link = nil; $0.linkDisabled = false } } }
    }

    /// The links as groups of layer ids (document order), for lists and the CLI.
    public var linkGroups: [[UUID]] {
        var order: [UUID] = [], members: [UUID: [UUID]] = [:]
        for l in allLayers {
            guard let g = l.link else { continue }
            if members[g] == nil { order.append(g) }
            members[g, default: []].append(l.id)
        }
        return order.compactMap { members[$0] }
    }
}

// MARK: - PSD

/// The PSD side of links: per layer record, the link group (resource 1026) and whether it's on
/// (resource 1072).
public enum PSDLinks {
    public static let groupsResource = 0x0402
    public static let enabledResource = 0x0430

    /// The two resources for records whose links are `links` (record order; nil = not linked).
    public static func resources(_ links: [(link: UUID?, enabled: Bool)]) -> [(id: Int, data: Data)] {
        guard links.contains(where: { $0.link != nil }) else { return [] }
        var numbers: [UUID: UInt16] = [:]
        var groups = PSDBytes(), on = PSDBytes()
        for l in links {
            var n: UInt16 = 0
            if let g = l.link {
                if let k = numbers[g] { n = k } else { n = UInt16(min(numbers.count + 1, 65535)); numbers[g] = n }
            }
            groups.u16(n)
            on.u8(l.link != nil && !l.enabled ? 0 : 1)
        }
        return [(groupsResource, groups.data), (enabledResource, on.data)]
    }

    /// Per record: its link (one UUID per group number) and whether it's on.
    public static func read(groups: Data?, enabled: Data?, records: Int) -> [(link: UUID?, enabled: Bool)] {
        var out = [(link: UUID?, enabled: Bool)](repeating: (nil, true), count: records)
        guard let groups else { return out }
        let bytes = [UInt8](groups)
        let flags = enabled.map { [UInt8]($0) } ?? []
        var ids: [UInt16: UUID] = [:]
        var count: [UInt16: Int] = [:]
        for i in 0..<min(records, bytes.count / 2) { let n = UInt16(bytes[i * 2]) << 8 | UInt16(bytes[i * 2 + 1]); if n != 0 { count[n, default: 0] += 1 } }
        for i in 0..<min(records, bytes.count / 2) {
            let n = UInt16(bytes[i * 2]) << 8 | UInt16(bytes[i * 2 + 1])
            guard n != 0, count[n, default: 0] >= 2 else { continue }
            let g = ids[n] ?? UUID()
            ids[n] = g
            out[i] = (g, i < flags.count ? flags[i] != 0 : true)
        }
        return out
    }
}
