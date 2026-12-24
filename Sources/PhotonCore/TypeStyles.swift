import Foundation

// Character Styles and Paragraph Styles (Window menu): named formatting kept with the document.
// Type keeps its whole formatting itself, as always, and a link to its styles: so the renderer, and
// builds that don't know styles, need nothing more. Changing a style changes the type that has it,
// attribute by attribute, wherever the type still has what the style said; where it differs, that's
// an override (the + after the style's name), which stays until it's cleared or the style redefined.

/// What a character style can set.
public enum CharacterField: String, CaseIterable, Codable, Hashable, Sendable {
    case font, size, leading, tracking, kerning, color, baselineShift, horizontalScale, verticalScale
    case fauxBold, fauxItalic, allCaps, smallCaps, underline, strikethrough, openType, axes

    public var label: String {
        switch self {
        case .font: "Font"
        case .size: "Size"
        case .leading: "Leading"
        case .tracking: "Tracking"
        case .kerning: "Kerning"
        case .color: "Color"
        case .baselineShift: "Baseline Shift"
        case .horizontalScale: "Horizontal Scale"
        case .verticalScale: "Vertical Scale"
        case .fauxBold: "Faux Bold"
        case .fauxItalic: "Faux Italic"
        case .allCaps: "All Caps"
        case .smallCaps: "Small Caps"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .openType: "OpenType Features"
        case .axes: "Variable Font Axes"
        }
    }

    func copy(_ a: TextRun, to b: inout TextRun) {
        switch self {
        case .font: b.font = a.font
        case .size: b.size = a.size
        case .leading: b.leading = a.leading
        case .tracking: b.tracking = a.tracking
        case .kerning: b.kerning = a.kerning
        case .color: b.color = a.color
        case .baselineShift: b.baselineShift = a.baselineShift
        case .horizontalScale: b.horizontalScale = a.horizontalScale
        case .verticalScale: b.verticalScale = a.verticalScale
        case .fauxBold: b.fauxBold = a.fauxBold
        case .fauxItalic: b.fauxItalic = a.fauxItalic
        case .allCaps: b.allCaps = a.allCaps
        case .smallCaps: b.smallCaps = a.smallCaps
        case .underline: b.underline = a.underline
        case .strikethrough: b.strikethrough = a.strikethrough
        case .openType: b.openType = a.openType
        case .axes: b.axes = a.axes
        }
    }

    func same(_ a: TextRun, _ b: TextRun) -> Bool {
        var c = b
        copy(a, to: &c)
        return c == b
    }
}

/// What a paragraph style can set besides its characters.
public enum ParagraphField: String, CaseIterable, Codable, Hashable, Sendable {
    case alignment, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter, hyphenate

    public var label: String {
        switch self {
        case .alignment: "Alignment"
        case .indentLeft: "Indent Left Margin"
        case .indentRight: "Indent Right Margin"
        case .indentFirst: "Indent First Line"
        case .spaceBefore: "Space Before"
        case .spaceAfter: "Space After"
        case .hyphenate: "Hyphenate"
        }
    }

    func copy(_ a: ParagraphStyle, to b: inout ParagraphStyle) {
        switch self {
        case .alignment: b.alignment = a.alignment
        case .indentLeft: b.indentLeft = a.indentLeft
        case .indentRight: b.indentRight = a.indentRight
        case .indentFirst: b.indentFirst = a.indentFirst
        case .spaceBefore: b.spaceBefore = a.spaceBefore
        case .spaceAfter: b.spaceAfter = a.spaceAfter
        case .hyphenate: b.hyphenate = a.hyphenate
        }
    }

    func same(_ a: ParagraphStyle, _ b: ParagraphStyle) -> Bool {
        var c = b
        copy(a, to: &c)
        return c == b
    }
}

public struct CharacterTypeStyle: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// What it sets (the rest is left as the type has it), and the values.
    public var fields: Set<CharacterField>
    public var character: TextRun

    public init(name: String, fields: Set<CharacterField> = [], character: TextRun = TextRun("")) {
        self.name = name; self.fields = fields; self.character = character.look
    }
    enum CodingKeys: String, CodingKey { case id, name, fields, character }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        fields = Set(((try? c.decode([String].self, forKey: .fields)) ?? []).compactMap(CharacterField.init))
        character = (try? c.decode(TextRun.self, forKey: .character))?.look ?? TextRun("")
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(fields.map(\.rawValue).sorted(), forKey: .fields)
        try c.encode(character, forKey: .character)
    }
}

public struct ParagraphTypeStyle: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var fields: Set<CharacterField>
    public var character: TextRun
    public var paragraphFields: Set<ParagraphField>
    public var paragraph: ParagraphStyle

    public init(name: String, fields: Set<CharacterField> = [], character: TextRun = TextRun(""),
                paragraphFields: Set<ParagraphField> = [], paragraph: ParagraphStyle = ParagraphStyle()) {
        self.name = name; self.fields = fields; self.character = character.look
        self.paragraphFields = paragraphFields; self.paragraph = paragraph.look
    }
    enum CodingKeys: String, CodingKey { case id, name, fields, character, paragraphFields, paragraph }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        fields = Set(((try? c.decode([String].self, forKey: .fields)) ?? []).compactMap(CharacterField.init))
        character = (try? c.decode(TextRun.self, forKey: .character))?.look ?? TextRun("")
        paragraphFields = Set(((try? c.decode([String].self, forKey: .paragraphFields)) ?? []).compactMap(ParagraphField.init))
        paragraph = (try? c.decode(ParagraphStyle.self, forKey: .paragraph))?.look ?? ParagraphStyle()
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(fields.map(\.rawValue).sorted(), forKey: .fields)
        try c.encode(character, forKey: .character)
        try c.encode(paragraphFields.map(\.rawValue).sorted(), forKey: .paragraphFields)
        try c.encode(paragraph, forKey: .paragraph)
    }
}

/// A document's type styles, in the panels' order.
public struct TypeStyles: Codable, Equatable, Hashable, Sendable {
    public var paragraph: [ParagraphTypeStyle] = []
    public var character: [CharacterTypeStyle] = []
    public init(paragraph: [ParagraphTypeStyle] = [], character: [CharacterTypeStyle] = []) {
        self.paragraph = paragraph; self.character = character
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paragraph = (try? c.decodeIfPresent(LossyArray<ParagraphTypeStyle>.self, forKey: .paragraph))?.values ?? []
        character = (try? c.decodeIfPresent(LossyArray<CharacterTypeStyle>.self, forKey: .character))?.values ?? []
    }
    public var isEmpty: Bool { paragraph.isEmpty && character.isEmpty }

    public func paragraph(_ id: UUID?) -> ParagraphTypeStyle? { id.flatMap { i in paragraph.first { $0.id == i } } }
    public func character(_ id: UUID?) -> CharacterTypeStyle? { id.flatMap { i in character.first { $0.id == i } } }

    /// "Paragraph Style 1", 2…: the first name not taken.
    public func freeName(_ base: String, character isCharacter: Bool) -> String {
        let taken = Set(isCharacter ? character.map(\.name) : paragraph.map(\.name))
        return (1...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }!
    }

    /// Adds the styles whose names aren't here yet; returns how many.
    @discardableResult public mutating func load(_ o: TypeStyles, paragraphs: Bool = true, characters: Bool = true) -> Int {
        var n = 0
        if paragraphs {
            for s in o.paragraph where !paragraph.contains(where: { $0.name == s.name }) {
                var s = s
                if paragraph(s.id) != nil { s.id = UUID() }
                paragraph.append(s); n += 1
            }
        }
        if characters {
            for s in o.character where !character.contains(where: { $0.name == s.name }) {
                var s = s
                if character(s.id) != nil { s.id = UUID() }
                character.append(s); n += 1
            }
        }
        return n
    }
}

extension TextRun {
    /// The formatting alone: no text, no link to a style, no alternate glyph.
    var look: TextRun {
        var r = style
        r.characterStyle = nil; r.alternate = nil
        return r
    }
}

extension ParagraphStyle {
    var look: ParagraphStyle { var p = self; p.style = nil; return p }
}

// MARK: - Styles on text

extension TextContent {
    /// One paragraph's characters.
    public func runs(ofParagraph i: Int) -> [TextRun] { runsByParagraph().filter { $0.paragraph == i }.map(\.run) }

    /// The runs cut at paragraph ends, each with its paragraph's index (a return belongs to the
    /// paragraph it ends).
    func runsByParagraph() -> [(run: TextRun, paragraph: Int)] {
        var out: [(TextRun, Int)] = [], p = 0
        for r in runs {
            var part = ""
            func flush() {
                guard !part.isEmpty else { return }
                var x = r
                x.text = part
                out.append((x, p)); part = ""
            }
            for u in r.text.unicodeScalars {
                part.unicodeScalars.append(u)
                if u.value == 10 || u.value == 13 || u.value == 0x2029 { flush(); p += 1 }
            }
            flush()
        }
        if out.isEmpty { out = [(runs.first ?? TextRun(""), 0)] }
        return out
    }

    private mutating func setRuns(_ r: [TextRun]) { runs = Self.merged(r) }

    /// What the styles say a run should be, given what it is: its paragraph's style, then its own.
    static func expected(_ r: TextRun, paragraph p: ParagraphTypeStyle?, character c: CharacterTypeStyle?) -> TextRun {
        var x = r
        if let p { for f in p.fields { f.copy(p.character, to: &x) } }
        if let c { for f in c.fields { f.copy(c.character, to: &x) } }
        return x
    }

    /// Changes the styles from `old` to `new` under the text: what still was as `old` said follows.
    func restyled(_ old: TypeStyles, _ new: TypeStyles) -> TextContent {
        var t = self
        let ps = paragraphStyles
        t.setRuns(runsByParagraph().map { r, i in
            let p = ps[Swift.min(i, ps.count - 1)].style
            return Self.follow(r, old.paragraph(p), old.character(r.characterStyle), new.paragraph(p), new.character(r.characterStyle))
        })
        t.paragraphs = ps.map { p in
            var q = p
            let o = old.paragraph(p.style), n = new.paragraph(p.style)
            for f in n?.paragraphFields ?? [] where o == nil || !o!.paragraphFields.contains(f) || f.same(o!.paragraph, p) { f.copy(n!.paragraph, to: &q) }
            if n == nil { q.style = nil }
            return q
        }
        return t
    }

    /// One run going from one pair of styles to another: overrides stay.
    private static func follow(_ r: TextRun, _ op: ParagraphTypeStyle?, _ oc: CharacterTypeStyle?,
                               _ np: ParagraphTypeStyle?, _ nc: CharacterTypeStyle?) -> TextRun {
        let was = expected(r, paragraph: op, character: oc), will = expected(r, paragraph: np, character: nc)
        var x = r
        for f in CharacterField.allCases where f.same(was, r) { f.copy(will, to: &x) }
        x.characterStyle = nc?.id
        return x
    }

    /// Gives characters a character style (nil = None: they keep how they look).
    public func applying(character id: UUID?, to range: NSRange?, styles: TypeStyles) -> TextContent {
        var t = self
        let all = NSRange(location: 0, length: length)
        let ps = paragraphStyles
        let new = styles.character(id)
        var at = 0
        let r = range ?? all
        t.setRuns(t.splitting(r).runsByParagraph().map { run, i in
            let n = (run.text as NSString).length
            defer { at += n }
            guard all.length == 0 || (at >= r.location && at < r.location + r.length) else { return run }
            let p = styles.paragraph(ps[Swift.min(i, ps.count - 1)].style)
            return Self.follow(run, p, styles.character(run.characterStyle), p, new)
        })
        return t
    }

    /// Runs cut at a range's ends, not merged.
    func splitting(_ r: NSRange) -> TextContent {
        var t = self
        let (b, i, a) = split(r)
        if !(b + i + a).isEmpty { t.runs = b + i + a }
        return t
    }

    /// Gives paragraphs a paragraph style (nil = none: they keep how they look).
    public func applying(paragraph id: UUID?, to indices: ClosedRange<Int>?, styles: TypeStyles) -> TextContent {
        var t = self
        let new = styles.paragraph(id), ps = paragraphStyles
        func touched(_ i: Int) -> Bool { indices?.contains(i) ?? true }
        t.setRuns(runsByParagraph().map { r, i in
            guard touched(i) else { return r }
            let c = styles.character(r.characterStyle)
            return Self.follow(r, styles.paragraph(ps[Swift.min(i, ps.count - 1)].style), c, new, c)
        })
        t.paragraphs = ps.enumerated().map { i, p in
            guard touched(i) else { return p }
            var q = p
            let old = styles.paragraph(p.style)
            for f in new?.paragraphFields ?? [] where old == nil || !old!.paragraphFields.contains(f) || f.same(old!.paragraph, p) { f.copy(new!.paragraph, to: &q) }
            q.style = new?.id
            return q
        }
        return t
    }

    /// Whether characters differ from their styles (the + in the Character Styles panel): from the
    /// character style they have.
    public static func overrides(_ r: TextRun, character c: CharacterTypeStyle?) -> Set<CharacterField> {
        guard let c else { return [] }
        return c.fields.filter { !$0.same(c.character, r) }
    }

    /// What a paragraph overrides of its paragraph style, its characters' too (what a character
    /// style sets isn't an override).
    public func overrides(paragraph i: Int, styles: TypeStyles) -> (characters: Set<CharacterField>, paragraph: Set<ParagraphField>) {
        let p = paragraphStyle(i)
        guard let s = styles.paragraph(p.style) else { return ([], []) }
        var fields = Set<CharacterField>()
        for (r, j) in runsByParagraph() where j == i {
            let c = styles.character(r.characterStyle)
            for f in s.fields where !(c?.fields.contains(f) ?? false) && !f.same(s.character, r) { fields.insert(f) }
        }
        return (fields, s.paragraphFields.filter { !$0.same(s.paragraph, p) })
    }

    /// Clear Override: characters back to what their styles say.
    public func clearingOverrides(characters range: NSRange?, styles: TypeStyles) -> TextContent {
        var t = self, at = 0
        let ps = paragraphStyles, r = range ?? NSRange(location: 0, length: length)
        t.setRuns(splitting(r).runsByParagraph().map { run, i in
            let n = (run.text as NSString).length
            defer { at += n }
            guard length == 0 || (at >= r.location && at < r.location + r.length) else { return run }
            return Self.expected(run, paragraph: styles.paragraph(ps[Swift.min(i, ps.count - 1)].style), character: styles.character(run.characterStyle))
        })
        return t
    }

    public func clearingOverrides(paragraphs indices: ClosedRange<Int>?, styles: TypeStyles) -> TextContent {
        var t = self
        let ps = paragraphStyles
        func touched(_ i: Int) -> Bool { indices?.contains(i) ?? true }
        t.setRuns(runsByParagraph().map { r, i in
            touched(i) ? Self.expected(r, paragraph: styles.paragraph(ps[Swift.min(i, ps.count - 1)].style), character: styles.character(r.characterStyle)) : r
        })
        t.paragraphs = ps.enumerated().map { i, p in
            guard touched(i), let s = styles.paragraph(p.style) else { return p }
            var q = p
            for f in s.paragraphFields { f.copy(s.paragraph, to: &q) }
            return q
        }
        return t
    }
}

// MARK: - Styles in a document

extension PhotonDocument {
    public var styles: TypeStyles {
        get { typeStyles ?? TypeStyles() }
        set { typeStyles = newValue.isEmpty ? nil : newValue }
    }

    /// Changes the document's styles; the type that has them follows. Point text keeps its anchor.
    public mutating func changeStyles(_ change: (inout TypeStyles) -> Void) {
        let old = styles
        var new = old
        change(&new)
        guard new != old else { return }
        styles = new
        editTexts { $0.restyled(old, new) }
    }

    /// Runs `edit` on every text layer's content (`only`: on those).
    public mutating func editTexts(_ only: Set<UUID>? = nil, _ edit: (TextContent) -> TextContent) {
        let ppi = canvas.ppi
        for l in allLayers where only?.contains(l.id) ?? true {
            guard case .text(let t) = l.content else { continue }
            var u = edit(t)
            guard u != t else { continue }
            if !u.isParagraph, !t.isParagraph {
                u.transform = TextContent.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(u, ppi: ppi))
            }
            update(l.id) { $0.content = .text(u) }
        }
    }

    public mutating func setParagraphStyle(_ s: ParagraphTypeStyle) {
        changeStyles { st in
            if let i = st.paragraph.firstIndex(where: { $0.id == s.id }) { st.paragraph[i] = s } else { st.paragraph.append(s) }
        }
    }
    public mutating func setCharacterStyle(_ s: CharacterTypeStyle) {
        changeStyles { st in
            if let i = st.character.firstIndex(where: { $0.id == s.id }) { st.character[i] = s } else { st.character.append(s) }
        }
    }

    /// Deletes styles; the type that had them keeps how it looks.
    public mutating func deleteStyles(_ ids: Set<UUID>) {
        changeStyles { st in
            st.paragraph.removeAll { ids.contains($0.id) }
            st.character.removeAll { ids.contains($0.id) }
        }
    }
}

// MARK: - New and redefined styles

extension CharacterTypeStyle {
    /// A style of how `run` looks: everything that isn't as a plain new run's.
    public static func from(_ run: TextRun, name: String, all: Bool = true) -> CharacterTypeStyle {
        let plain = TextRun("")
        let r = run.look
        return CharacterTypeStyle(name: name, fields: Set(CharacterField.allCases.filter { all && [.font, .size, .color].contains($0) || !$0.same(plain, r) }), character: r)
    }

    /// Redefine Style: takes over what the characters have, where they differ from it.
    public func redefined(by run: TextRun) -> CharacterTypeStyle {
        var s = self
        let r = run.look
        for f in CharacterField.allCases where fields.contains(f) || !f.same(TextRun(""), r) && !f.same(character, r) {
            f.copy(r, to: &s.character); s.fields.insert(f)
        }
        return s
    }
}

extension ParagraphTypeStyle {
    /// A paragraph style is whole: it sets every character and paragraph setting.
    public static func from(_ run: TextRun, _ p: ParagraphStyle, name: String) -> ParagraphTypeStyle {
        ParagraphTypeStyle(name: name, fields: Set(CharacterField.allCases), character: run,
                           paragraphFields: Set(ParagraphField.allCases), paragraph: p)
    }

    public func redefined(by run: TextRun, _ p: ParagraphStyle) -> ParagraphTypeStyle {
        var s = self
        let r = run.look, plain = TextRun("")
        for f in CharacterField.allCases where fields.contains(f) || !f.same(plain, r) { f.copy(r, to: &s.character); s.fields.insert(f) }
        for f in ParagraphField.allCases where paragraphFields.contains(f) || !f.same(ParagraphStyle(), p) { f.copy(p, to: &s.paragraph); s.paragraphFields.insert(f) }
        return s
    }
}

// MARK: - Default type styles

extension TypeStyles {
    private static var defaultsFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Default Type Styles.json") }

    /// Type ▸ Save Default Type Styles: what a new document starts with (nothing until then).
    public static var defaults: TypeStyles {
        (try? Data(contentsOf: defaultsFile)).flatMap { try? JSONDecoder().decode(TypeStyles.self, from: $0) } ?? TypeStyles()
    }
    public static func saveDefaults(_ s: TypeStyles) throws {
        try FileHygiene.makeDirectory(DocumentPackage.supportDirectory)
        try JSONEncoder().encode(s).write(to: defaultsFile, options: .atomic)
    }
}
