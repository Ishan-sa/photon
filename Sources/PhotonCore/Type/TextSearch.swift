import AppKit
import Foundation

// Edit ▸ Find and Replace Text… and Check Spelling…: over the document's text layers.

/// What Find and Replace Text looks for.
public struct TextSearch: Equatable, Sendable {
    public var find: String
    public var caseSensitive = false
    public var wholeWord = false
    /// é is e.
    public var ignoreAccents = false
    public init(_ find: String, caseSensitive: Bool = false, wholeWord: Bool = false, ignoreAccents: Bool = false) {
        self.find = find; self.caseSensitive = caseSensitive; self.wholeWord = wholeWord; self.ignoreAccents = ignoreAccents
    }

    /// A place in a text layer.
    public struct Place: Equatable, Sendable {
        public var layer: UUID
        public var range: NSRange
        public init(layer: UUID, range: NSRange) { self.layer = layer; self.range = range }
    }

    public func ranges(in text: String) -> [NSRange] {
        guard !find.isEmpty else { return [] }
        var o: NSString.CompareOptions = []
        if !caseSensitive { o.insert(.caseInsensitive) }
        if ignoreAccents { o.insert(.diacriticInsensitive) }
        let s = text as NSString
        var out: [NSRange] = [], from = 0
        while from < s.length {
            let r = s.range(of: find, options: o, range: NSRange(location: from, length: s.length - from))
            guard r.location != NSNotFound, r.length > 0 else { break }
            if !wholeWord || Self.standsAlone(r, in: s) { out.append(r); from = NSMaxRange(r) }
            else { from = NSMaxRange(s.rangeOfComposedCharacterSequence(at: r.location)) }
        }
        return out
    }

    private static func standsAlone(_ r: NSRange, in s: NSString) -> Bool {
        func letter(_ i: Int) -> Bool {
            guard i >= 0, i < s.length else { return false }
            let c = s.substring(with: s.rangeOfComposedCharacterSequence(at: i))
            return c.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" } ?? false
        }
        return !letter(r.location - 1) && !letter(NSMaxRange(r))
    }

    /// The text layers Photoshop looks through: the visible, unlocked ones, from the top of the Layers panel.
    public static func layers(in doc: PhotonDocument) -> [DocLayer] {
        var out: [DocLayer] = []
        func walk(_ ls: [DocLayer]) {
            for l in ls.reversed() where l.visible && !l.locks.all {
                if l.isGroup { walk(l.children) } else if case .text = l.content { out.append(l) }
            }
        }
        walk(doc.layers)
        return out
    }

    /// Every place it stands (`only`: in this layer).
    public func places(in doc: PhotonDocument, only: Set<UUID>? = nil) -> [Place] {
        Self.layers(in: doc).filter { only?.contains($0.id) != false }.flatMap { l -> [Place] in
            guard case .text(let t) = l.content else { return [] }
            return ranges(in: t.plainText).map { Place(layer: l.id, range: $0) }
        }
    }

    /// Changes the places to `text`, each in the style it starts with; point text stays where it is set.
    public static func replace(_ places: [Place], with text: String, in doc: inout PhotonDocument) {
        let ppi = doc.canvas.ppi
        for (id, ps) in Dictionary(grouping: places, by: \.layer) {
            doc.update(id) { l in
                guard case .text(let t) = l.content else { return }
                var u = t
                for p in ps.sorted(by: { $0.range.location > $1.range.location }) where NSMaxRange(p.range) <= (u.plainText as NSString).length {
                    u = u.replacing(p.range, with: text, style: u.part(p.range).first)
                }
                let named = l.name == l.content.defaultName
                l.content = .text(u.kept(at: t, ppi: ppi))
                if named { l.name = l.content.defaultName }
            }
        }
    }
}

extension TextContent {
    /// This text put where `t` had its anchor (point text grows from it).
    public func kept(at t: TextContent, ppi: Double) -> TextContent {
        guard !isParagraph, !t.isParagraph, path == nil else { return self }
        var u = self
        u.transform = Self.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(self, ppi: ppi))
        return u
    }
}

/// A word macOS's spelling checker doesn't know.
public struct SpellingMistake: Equatable, Sendable {
    public var place: TextSearch.Place
    public var word: String
    public var suggestions: [String]
}

@MainActor public enum SpellingCheck {
    /// The language names the checker has (“en”, “fr_CA”…).
    public static var languages: [String] { NSSpellChecker.shared.availableLanguages }

    /// `language` nil: whichever each text is in. `ignoring`: words let go for now.
    public static func mistakes(in doc: PhotonDocument, only: Set<UUID>? = nil, language: String? = nil, ignoring: Set<String> = []) -> [SpellingMistake] {
        TextSearch.layers(in: doc).filter { only?.contains($0.id) != false }.flatMap { l -> [SpellingMistake] in
            guard case .text(let t) = l.content else { return [] }
            return mistakes(in: t.plainText, language: language, ignoring: ignoring).map { .init(place: .init(layer: l.id, range: $0.0), word: $0.1, suggestions: $0.2) }
        }
    }

    static func mistakes(in text: String, language: String?, ignoring: Set<String>) -> [(NSRange, String, [String])] {
        let c = NSSpellChecker.shared, s = text as NSString
        var out: [(NSRange, String, [String])] = [], from = 0
        while from < s.length {
            let r = c.checkSpelling(of: text, startingAt: from, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            guard r.location != NSNotFound, r.length > 0, r.location >= from else { break }
            let w = s.substring(with: r)
            if !ignoring.contains(w) { out.append((r, w, c.guesses(forWordRange: r, in: text, language: language, inSpellDocumentWithTag: 0) ?? [])) }
            from = NSMaxRange(r)
        }
        return out
    }
}
