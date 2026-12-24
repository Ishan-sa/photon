import Foundation
import Testing
@testable import PhotonCore

@Suite struct LightroomShortcutsTests {
    /// The Lightroom section of docs/shortcuts.md as (keys, action) pairs, in order.
    static func docRows() throws -> [(keys: String, title: String)] {
        let doc = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/shortcuts.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        guard let start = text.range(of: "## Photos mode"), let end = text.range(of: "## Compose mode") else { return [] }
        var rows: [(String, String)] = []
        for line in text[start.upperBound..<end.lowerBound].split(separator: "\n") where line.hasPrefix("| ") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 3, cells[1] != "Keys", !cells[1].hasPrefix("---") else { continue }
            rows.append((cells[1], cells[2]))
        }
        return rows
    }

    @Test func everyDocRowIsInTheTableInOrder() throws {
        let doc = try Self.docRows()
        #expect(doc.count > 90)
        let table = LRShortcuts.rows.map { ($0.keys, $0.title) }
        #expect(doc.count == table.count)
        for (d, t) in zip(doc, table) {
            #expect(d.keys == t.0, "doc row \(d.keys) / table row \(t.0)")
            #expect(d.title == t.1, "doc action \(d.title) / table action \(t.1)")
        }
    }

    @Test func everyKeyRowHasBindingsAndGesturesAreNamedAsSuch() {
        for row in LRShortcuts.rows {
            let gesture = row.keys.contains("drag") || row.keys.contains("click") || row.keys.hasPrefix("⌥ (")
                || row.keys == "Caps Lock" || row.keys.hasPrefix("⇧+")
            #expect(row.isGesture == gesture, "\(row.keys)")
        }
    }

    @Test func noTwoBindingsShareAKeyInTheSameScope() {
        let c = LRShortcuts.collisions()
        #expect(c.isEmpty, "\(c.map { "\($0.0.key) \($0.0.action) / \($0.1.action) in \($0.0.scope)" })")
    }

    @Test func scopedKeysWinWhereTheyApplyAndFallBackElsewhere() {
        let x = LRKey(LRKeyCode.x)
        #expect(LRShortcuts.action(for: x, active: []) == .libraryKey)
        #expect(LRShortcuts.action(for: x, active: [.crop]) == .cropSwapOrientation)
        let o = LRKey(LRKeyCode.o)
        #expect(LRShortcuts.action(for: o, active: []) == nil)
        #expect(LRShortcuts.action(for: o, active: [.masking]) == .maskOverlay)
        #expect(LRShortcuts.action(for: o, active: [.masking, .crop]) == .cropCycleGuide)
        let bracket = LRKey(LRKeyCode.rightBracket)
        #expect(LRShortcuts.action(for: bracket, active: []) == .libraryKey)
        #expect(LRShortcuts.action(for: bracket, active: [.brush]) == .brushLarger)
        #expect(LRShortcuts.action(for: .shift(LRKeyCode.rightBracket), active: [.brush]) == .featherLarger)
        let backslash = LRKey(LRKeyCode.backslash)
        #expect(LRShortcuts.action(for: backslash, active: [.grid]) == .filterBar)
        #expect(LRShortcuts.action(for: backslash, active: []) == .beforeAfter)
        #expect(LRShortcuts.action(for: LRKey(LRKeyCode.a), active: []) == nil)
        #expect(LRShortcuts.action(for: LRKey(LRKeyCode.a), active: [.crop]) == .cropLockAspect)
    }

    /// Keyword sets and the keyword shortcut work in the Library only; K stays the brush, ⌘K Add Keywords.
    @Test func keywordKeysAreTheLibrarys() {
        let K = LRKeyCode.self
        for n in 1...9 {
            #expect(LRShortcuts.action(for: .opt(K.digits[n]), active: [.library, .grid]) == .keywordFromSet)
            #expect(LRShortcuts.action(for: .opt(K.keypadDigits[n]), active: [.library]) == .keywordFromSet)
            #expect(LRShortcuts.action(for: .opt(K.digits[n]), active: [.masking, .brush]) == nil)
        }
        #expect(LRShortcuts.action(for: .opt(K.digits[0]), active: [.library]) == .nextKeywordSet)
        #expect(LRShortcuts.action(for: LRKey(K.digits[0], option: true, shift: true), active: [.library]) == .previousKeywordSet)
        #expect(LRShortcuts.action(for: .shift(K.k), active: [.library]) == .toggleKeywordShortcut)
        #expect(LRShortcuts.action(for: .shift(K.k), active: []) == nil)
        #expect(LRShortcuts.action(for: LRKey(K.k, command: true, option: true), active: [.library, .grid]) == .enablePainting)
        #expect(LRShortcuts.action(for: LRKey(K.k, command: true, option: true), active: []) == nil)
        #expect(LRShortcuts.action(for: LRKey(K.k), active: [.library]) == .brushMask)
        #expect(LRShortcuts.action(for: LRKey(K.k, command: true), active: [.library]) == .addKeywords)
    }

    /// Settings ▸ Copy After's Settings to Before ⌥⇧⌘←, Copy Before's Settings to After ⌥⇧⌘→, Swap Before
    /// and After Settings ⌥⇧⌘↑ (Ctrl+Alt+Shift on Windows). Adobe's help page refuses automated fetches;
    /// checked against Julieanne Kost's (Adobe) Lightroom Classic Before & After tip, jkost.com.
    @Test func beforeAndAfterSettingsKeys() {
        func a(_ code: UInt16) -> LRAction? {
            LRShortcuts.action(for: LRKey(code, command: true, option: true, shift: true), active: [])
        }
        #expect(a(LRKeyCode.left) == .copyAfterToBefore)
        #expect(a(LRKeyCode.right) == .copyBeforeToAfter)
        #expect(a(LRKeyCode.up) == .swapBeforeAfter)
        // without ⌥ the arrows are something else (never the Before commands)
        #expect(LRShortcuts.action(for: LRKey(LRKeyCode.left, command: true, shift: true), active: []) != .copyAfterToBefore)
    }

    @Test func modifiersPickTheRightAction() {
        func a(_ k: LRKey) -> LRAction? { LRShortcuts.action(for: k, active: []) }
        #expect(a(LRKey(LRKeyCode.y)) == .beforeAfterLeftRight)
        #expect(a(.opt(LRKeyCode.y)) == .beforeAfterTopBottom)
        #expect(a(.shift(LRKeyCode.y)) == .beforeAfterSplit)
        #expect(a(LRKey(LRKeyCode.backslash)) == .beforeAfter)
        #expect(a(.cmd(LRKeyCode.i)) == .toggleInfoOverlay)
        #expect(a(LRKey(LRKeyCode.i)) == .cycleInfoOverlay)
        #expect(a(LRKey(LRKeyCode.e, command: true, option: true, shift: true)) == .exportWithPrevious)
        #expect(a(LRKey(LRKeyCode.e, command: true, shift: true)) == .export)
        #expect(a(LRKey(LRKeyCode.e, command: true, option: true)) == .editInOtherApp)
        #expect(a(.cmd(LRKeyCode.e)) == .editInPhotoshop)
        #expect(a(LRKey(LRKeyCode.digits[1], command: true, option: true)) == .libraryModule)
        #expect(a(LRKey(LRKeyCode.digits[2], command: true, option: true)) == .developModule)
        // ⇧ with a rating key still rates (and moves on); ⇧T is Guided Upright, not the toolbar
        #expect(a(.shift(LRKeyCode.digits[3])) == .libraryKey)
        #expect(a(.shift(LRKeyCode.p)) == .libraryKey)
        #expect(a(.shift(LRKeyCode.t)) == .guidedUpright)
        #expect(a(LRKey(LRKeyCode.t)) == .toggleToolbar)
        // keys nothing is bound to
        #expect(a(LRKey(LRKeyCode.digits[3], control: true)) == nil)
        #expect(a(.cmd(LRKeyCode.x)) == nil)
    }

    @Test func everyActionIsReachable() {
        let bound = Set(LRShortcuts.bindings.map(\.action))
        for a in LRAction.allCases { #expect(bound.contains(a), "\(a) has no key") }
    }

    @Test func ratingRowsAgreeWithLibraryEdit() {
        // the rows the table hands to LibraryEdit.forKey all mean something there
        for b in LRShortcuts.bindings where b.action == .libraryKey {
            #expect(LibraryEdit.forKey(b.key.code, command: b.key.command) != nil, "\(b.key)")
        }
    }
}
