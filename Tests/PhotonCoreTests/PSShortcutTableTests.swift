import Foundation
import Testing
@testable import PhotonCore

/// Photoshop mode's binding table against docs/shortcuts.md.
struct PSShortcutTableTests {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// (section, keys cell) of every row of docs/shortcuts.md's Photoshop section.
    private static func docRows() throws -> [(String, String)] {
        let text = try String(contentsOf: repo.appendingPathComponent("docs/shortcuts.md"), encoding: .utf8)
        guard let start = text.range(of: "## Photoshop mode") else { return [] }
        var section = ""
        var rows: [(String, String)] = []
        for line in text[start.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { break }
            if line.hasPrefix("### ") { section = String(line.dropFirst(4)); continue }
            guard line.hasPrefix("|"), !line.hasPrefix("|---"), !line.hasPrefix("| Keys") else { continue }
            // the first cell; "\|" isn't used in the keys column
            let cells = line.dropFirst().split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            rows.append((section, cells[0].trimmingCharacters(in: .whitespaces)))
        }
        return rows
    }

    @Test func everyDocRowMapsToTheTable() throws {
        let rows = try Self.docRows()
        #expect(rows.count > 150)
        for (section, keys) in rows {
            let hit = PSShortcutTable.all.contains { $0.section == section && $0.row == keys }
            #expect(hit, "docs/shortcuts.md row \(section) · \(keys) has no entry in PSShortcutTable")
        }
    }

    @Test func everyTableRowIsInTheDoc() throws {
        let rows = try Self.docRows()
        for x in PSShortcutTable.all {
            #expect(rows.contains { $0.0 == x.section && $0.1 == x.row }, "\(x.id): row “\(x.row)” isn't in docs/shortcuts.md § \(x.section)")
        }
    }

    @Test func noDuplicateKeysWithinPhotoshopMode() {
        var seen: [PSKeyCombo: PSShortcut] = [:]
        for x in PSShortcutTable.all {
            for c in Set(x.combos) {
                if let other = seen[c] {
                    // the same keys may only be shared by entries told apart by context (tool vs layer opacity…);
                    // while type is edited the text takes its keys first, whatever they do otherwise
                    let typing = [other.context, x.context].contains("editing type")
                    #expect((typing || other.context != nil && x.context != nil) && other.context != x.context,
                            "\(c) is bound to both \(other.id) and \(x.id)")
                }
                seen[c] = x
            }
        }
    }

    @Test func idsAreUnique() {
        let ids = PSShortcutTable.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func dispatchedKeysAreUnambiguous() {
        for x in PSShortcutTable.all where x.dispatched {
            for c in x.combos { #expect(PSShortcutTable.dispatched(for: c).count == 1, "\(c)") }
        }
    }

    @Test func comboParsing() {
        let c = PSKeyCombo("opt+shift+cmd+n")
        #expect(c.command && c.shift && c.option && !c.control && c.key == .char("n"))
        #expect(c.symbol == "⌥⇧⌘N")
        #expect(PSKeyCombo("f5").key == .function(5))
        #expect(PSKeyCombo("shift+tab") == PSKeyCombo(key: .tab, shift: true))
        #expect(PSKeyCombo("ctrl+cmd+f").symbol == "⌃⌘F")
        #expect(PSKeyCombo("cmd+-").symbol == "⌘−")
        #expect(PSKeyCombo("opt+delete").key == .delete)
    }

    @Test func blendLettersCoverEveryKeyedMode() {
        #expect(PSShortcutTable.blendLetters.count == 23)
        #expect(Set(PSShortcutTable.blendLetters.map(\.letter)).count == 23)
        for b in PSShortcutTable.blendLetters { #expect(BlendMode(rawValue: b.mode) != nil, "\(b.mode)") }
        // Photoshop has no keys for Darker Color, Lighter Color, Subtract and Divide
        let unkeyed: Set<BlendMode> = [.darkerColor, .lighterColor, .subtract, .divide]
        #expect(Set(PSShortcutTable.blendLetters.compactMap { BlendMode(rawValue: $0.mode) }) == Set(BlendMode.allCases).subtracting(unkeyed))
        let photoshop: [String: BlendMode] = ["n": .normal, "i": .dissolve, "k": .darken, "m": .multiply, "b": .colorBurn,
                                              "a": .linearBurn, "g": .lighten, "s": .screen, "d": .colorDodge, "w": .linearDodge,
                                              "o": .overlay, "f": .softLight, "h": .hardLight, "v": .vividLight, "j": .linearLight,
                                              "z": .pinLight, "l": .hardMix, "e": .difference, "x": .exclusion, "u": .hue,
                                              "t": .saturation, "c": .color, "y": .luminosity]
        for b in PSShortcutTable.blendLetters { #expect(photoshop[b.letter]?.rawValue == b.mode, "⇧⌥\(b.letter.uppercased())") }
        for b in PSShortcutTable.blendLetters {
            let e = PSShortcutTable.entry("layer.blend.\(b.mode)")
            #expect(e?.combos == [PSKeyCombo("shift+opt+\(b.letter)")] && e?.dispatched == true && e?.status == .new, "\(b.mode)")
        }
        #expect(PSShortcutTable.entry("layer.blend.linearDodge")?.title == "Blend Mode: Linear Dodge (Add)")
    }

    /// docs/shortcuts-audit.md is generated from the table; PHOTON_WRITE_AUDIT=1 rewrites it.
    @Test func auditDocIsCurrent() throws {
        let url = Self.repo.appendingPathComponent("docs/shortcuts-audit.md")
        let md = PSShortcutTable.auditMarkdown()
        if ProcessInfo.processInfo.environment["PHOTON_WRITE_AUDIT"] != nil { try md.write(to: url, atomically: true, encoding: .utf8) }
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        #expect(onDisk == md, "docs/shortcuts-audit.md is stale: run PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable")
    }
}
