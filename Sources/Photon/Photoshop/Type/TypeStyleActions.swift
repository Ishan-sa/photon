import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// What the Paragraph Styles and Character Styles panels do, on the type being edited (its caret or
// selection), else on every selected text layer, else on the Type tool's settings for new text.
// The model is PhotonCore's TypeStyles.swift.

enum TypeStyleKind: String { case paragraph, character }

extension TypeEditor {
    /// The styles' own document.
    private var styleDoc: DocumentModel? { DocumentSession.shared.active }
    private var styles: TypeStyles { styleDoc?.document.styles ?? TypeStyles() }

    // MARK: What the panels show

    /// The style of the text the panels act on (nil inside: none; nil: mixed), and whether that text
    /// overrides it.
    func shownStyle(_ kind: TypeStyleKind, doc: DocumentModel?) -> (id: UUID??, overridden: Bool) {
        let st = doc?.document.styles ?? TypeStyles()
        switch kind {
        case .character:
            let runs = currentStyles(doc: doc)
            guard let f = runs.first, runs.allSatisfy({ $0.characterStyle == f.characterStyle }) else { return (nil, false) }
            let s = st.character(f.characterStyle)
            return (.some(s?.id), runs.contains { !TextContent.overrides($0, character: s).isEmpty })
        case .paragraph:
            let ps = currentParagraphStyles(doc: doc)
            guard let f = ps.first, ps.allSatisfy({ $0.style == f.style }) else { return (nil, false) }
            guard let s = st.paragraph(f.style) else { return (.some(nil), false) }
            func over(_ t: TextContent, _ idx: ClosedRange<Int>) -> Bool {
                idx.contains { let o = t.overrides(paragraph: $0, styles: st); return !o.characters.isEmpty || !o.paragraph.isEmpty }
            }
            if editing != nil, let t = content { return (.some(s.id), over(t, t.paragraphIndices(touching: selection))) }
            let ts = textLayers(doc)
            if !ts.isEmpty { return (.some(s.id), ts.contains { over($0.1, 0...($0.1.paragraphCount - 1)) }) }
            return (.some(s.id), false)
        }
    }

    // MARK: Changing the text

    /// Reformats the text the panels act on: `change` gets the text and what of it (nil: all).
    private func reformat(_ label: String, _ change: (TextContent, NSRange?, ClosedRange<Int>?) -> TextContent) {
        defer { touchStyles() }
        // the settings for new text go along
        var probe = defaultParagraph
        var run = defaultRun
        run.text = "x"
        probe.runs = [run]
        let d = change(probe, nil, nil)
        defaultRun = d.runs.first.map { var r = $0; r.text = ""; return r } ?? defaultRun
        defaultParagraph.paragraphs = [d.paragraphStyle(0)]
        if editing != nil { reformatEdited(label, change); return }
        guard let doc = styleDoc else { return }
        let ids = Set(textLayers(doc).map(\.0))
        guard !ids.isEmpty else { return }
        doc.change(label: label) { $0.editTexts(ids) { change($0, nil, nil) } }
    }

    func applyStyle(_ kind: TypeStyleKind, _ id: UUID?) {
        let st = styles
        switch kind {
        case .paragraph: reformat("Apply Paragraph Style") { t, _, p in t.applying(paragraph: id, to: p, styles: st) }
        case .character: reformat("Apply Character Style") { t, r, _ in t.applying(character: id, to: r, styles: st) }
        }
    }

    func clearOverrides(_ kind: TypeStyleKind) {
        let st = styles
        switch kind {
        case .paragraph: reformat("Clear Override") { t, _, p in t.clearingOverrides(paragraphs: p, styles: st) }
        case .character: reformat("Clear Override") { t, r, _ in t.clearingOverrides(characters: r, styles: st) }
        }
    }

    // MARK: Changing the styles

    /// The first characters and paragraph the panels act on: what a new or redefined style takes.
    private var sample: (run: TextRun, paragraph: ParagraphStyle) {
        (currentStyles(doc: styleDoc).first ?? defaultRun, currentParagraphStyles(doc: styleDoc).first ?? ParagraphStyle())
    }

    /// A change of the document's styles, one step; type being edited follows.
    private func changeStyles(_ label: String, _ body: (inout PhotonDocument) -> Void) {
        guard let doc = styleDoc else { return }
        syncFromStorage()                    // a change of this very moment is in it
        doc.change(label: label, body)
        reloadStorage()
        touchStyles()
    }

    /// Create New Style: from the text there is, else of the tool's settings. It isn't applied
    /// until it's clicked (Photoshop).
    @discardableResult func newStyle(_ kind: TypeStyleKind, name: String? = nil) -> UUID? {
        guard styleDoc != nil else { return nil }
        syncFromStorage()
        let s = sample, st = styles
        switch kind {
        case .paragraph:
            let n = ParagraphTypeStyle.from(s.run, s.paragraph, name: name ?? st.freeName("Paragraph Style", character: false))
            changeStyles("New Paragraph Style") { $0.setParagraphStyle(n) }
            return n.id
        case .character:
            let n = CharacterTypeStyle.from(s.run, name: name ?? st.freeName("Character Style", character: true))
            changeStyles("New Character Style") { $0.setCharacterStyle(n) }
            return n.id
        }
    }

    /// Redefine Style: the style takes over the text's overrides, and all type that has it follows.
    func redefineStyle(_ kind: TypeStyleKind) {
        syncFromStorage()
        guard let id = shownStyle(kind, doc: styleDoc).id ?? nil else { return }
        let s = sample
        switch kind {
        case .paragraph:
            guard let n = styles.paragraph(id)?.redefined(by: s.run, s.paragraph) else { return }
            changeStyles("Redefine Paragraph Style") { $0.setParagraphStyle(n) }
        case .character:
            guard let n = styles.character(id)?.redefined(by: s.run) else { return }
            changeStyles("Redefine Character Style") { $0.setCharacterStyle(n) }
        }
    }

    func duplicateStyle(_ id: UUID) {
        changeStyles("Duplicate Style") { d in
            if let i = d.styles.paragraph.firstIndex(where: { $0.id == id }) {
                var s = d.styles.paragraph[i]
                s.id = UUID(); s.name += " copy"
                d.styles.paragraph.insert(s, at: i + 1)
            } else if let i = d.styles.character.firstIndex(where: { $0.id == id }) {
                var s = d.styles.character[i]
                s.id = UUID(); s.name += " copy"
                d.styles.character.insert(s, at: i + 1)
            }
        }
    }

    func renameStyle(_ id: UUID, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        changeStyles("Rename Style") { d in
            if let i = d.styles.paragraph.firstIndex(where: { $0.id == id }) { d.styles.paragraph[i].name = n }
            if let i = d.styles.character.firstIndex(where: { $0.id == id }) { d.styles.character[i].name = n }
        }
    }

    func deleteStyles(_ ids: Set<UUID>) { changeStyles("Delete Style") { $0.deleteStyles(ids) } }

    // MARK: Loading and defaults

    /// Load Styles…: those of another Photon document whose names aren't here yet.
    func loadStyles(_ kind: TypeStyleKind) {
        let p = NSOpenPanel()
        p.message = "Choose a Photon document to load its \(kind.rawValue) styles"
        p.prompt = "Load"
        p.canChooseDirectories = true
        guard p.runModal() == .OK, let url = p.url else { return }
        loadStyles(kind, from: url)
    }

    func loadStyles(_ kind: TypeStyleKind, from url: URL) {
        do {
            let other = try DocumentPackage(directory: url).read().styles
            let n = add(other, "Load Styles", paragraphs: kind == .paragraph, characters: kind == .character)
            if n == 0 { DocumentSession.shared.alert = "“\(url.deletingPathExtension().lastPathComponent)” has no \(kind.rawValue) styles that aren't here already." }
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }

    @discardableResult private func add(_ o: TypeStyles, _ label: String, paragraphs: Bool = true, characters: Bool = true) -> Int {
        var n = 0
        changeStyles(label) { n = $0.styles.load(o, paragraphs: paragraphs, characters: characters) }
        return n
    }

    /// Type ▸ Save Default Type Styles / Load Default Type Styles.
    func saveDefaultStyles() {
        do { try TypeStyles.saveDefaults(styles) } catch { DocumentSession.shared.alert = error.localizedDescription }
    }
    func loadDefaultStyles() { add(TypeStyles.defaults, "Load Default Type Styles") }
}

// MARK: - The options dialog

/// Paragraph Style Options / Character Style Options (double-click a style): its name and what it
/// sets, on the picture as you change it when Preview is on.
struct TypeStyleOptions: View {
    static func present(_ kind: TypeStyleKind, _ id: UUID, _ doc: DocumentModel) {
        TypeEditor.shared.commit()
        let st = doc.document.styles
        switch kind {
        case .paragraph: guard let s = st.paragraph(id) else { return }; show(doc, .init(paragraph: s))
        case .character: guard let s = st.character(id) else { return }; show(doc, .init(character: s))
        }
    }
    private static func show(_ doc: DocumentModel, _ d: Draft) {
        PSDialog.present { close in TypeStyleOptions(doc: doc, start: d, draft: d, close: close) }
    }

    /// Either kind of style in one shape.
    struct Draft: Equatable {
        var id: UUID, name: String, fields: Set<CharacterField>, run: TextRun
        var paragraphFields: Set<ParagraphField>?
        var paragraph = ParagraphStyle()
        init(paragraph s: ParagraphTypeStyle) {
            id = s.id; name = s.name; fields = s.fields; run = s.character; paragraphFields = s.paragraphFields; paragraph = s.paragraph
        }
        init(character s: CharacterTypeStyle) { id = s.id; name = s.name; fields = s.fields; run = s.character }
        func write(to d: inout PhotonDocument) {
            if let paragraphFields {
                var s = ParagraphTypeStyle(name: name, fields: fields, character: run, paragraphFields: paragraphFields, paragraph: paragraph)
                s.id = id
                d.setParagraphStyle(s)
            } else {
                var s = CharacterTypeStyle(name: name, fields: fields, character: run)
                s.id = id
                d.setCharacterStyle(s)
            }
        }
    }
    enum Page: String, CaseIterable {
        case basic = "Basic Character Formats", advanced = "Advanced Character Formats", openType = "OpenType Features", indents = "Indents and Spacing"
    }

    let doc: DocumentModel
    let start: Draft
    @State var draft: Draft
    let close: () -> Void
    @State var page = Page.basic
    @State private var preview = true
    private var isParagraph: Bool { start.paragraphFields != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isParagraph ? "Paragraph Style Options" : "Character Style Options").font(.headline)
            HStack { Text("Style Name:"); TextField("", text: $draft.name).frame(width: 260) }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Page.allCases.filter { isParagraph || $0 != .indents }, id: \.self) { p in
                        Text(p.rawValue).font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 5)
                            .frame(width: 190, alignment: .leading)
                            .background(p == page ? PSLook.accent.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            .onTapGesture { page = p }
                    }
                }
                VStack(alignment: .leading, spacing: 9) { fields }
                    .frame(width: 352, height: 260, alignment: .topLeading)
            }
            HStack {
                Toggle("Preview", isOn: $preview).toggleStyle(.checkbox)
                Spacer()
                PSCancelButton(cancel: cancel, reset: { draft = start })
                Button("OK") { finish() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { doc.beginGesture(label: isParagraph ? "Paragraph Style Options" : "Character Style Options") }
        .onChange(of: draft) { show() }
        .onChange(of: preview) { show() }
    }

    private func show() {
        let d = preview ? draft : start
        doc.live { d.write(to: &$0) }
        TypeEditor.shared.touchStyles()
    }
    private func cancel() {
        doc.live { start.write(to: &$0) }
        doc.endGesture()
        TypeEditor.shared.touchStyles()
        close()
    }
    private func finish() {
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { draft.name = start.name }
        doc.live { draft.write(to: &$0) }
        doc.endGesture(label: isParagraph ? "Paragraph Style Options" : "Character Style Options")
        TypeEditor.shared.touchStyles()
        close()
    }

    /// A setting's row: whether the style sets it, and the value.
    private func row<C: View>(_ f: CharacterField, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { draft.fields.contains(f) }, set: { if $0 { draft.fields.insert(f) } else { draft.fields.remove(f) } }))
                .labelsHidden().toggleStyle(.checkbox)
                .help("Whether the style sets \(f.label)")
            Text(f.label).font(.system(size: 11)).frame(width: 116, alignment: .leading)
            control().disabled(!draft.fields.contains(f)).opacity(draft.fields.contains(f) ? 1 : 0.4)
        }
        .frame(height: 22)
    }
    private func number(_ v: Double?, _ unit: String, _ range: ClosedRange<Double>, auto: Bool = false, _ set: @escaping (Double?) -> Void) -> some View {
        TypeNumberField(value: v, unit: unit, placeholder: auto ? "Auto" : nil, range: range, commit: { x in if x != nil || auto { set(x) } })
    }

    @ViewBuilder private var fields: some View {
        switch page {
        case .basic:
            let family = TypeFonts.family(of: draft.run.font)
            row(.font) {
                FontFamilyPopup(family: family, width: 110) { f in
                    if let ps = TypeFonts.font(family: f, style: TypeFonts.style(of: draft.run.font)) { draft.run.font = ps }
                }
                .frame(width: 110, height: 22)
                FontStylePopup(family: family, style: TypeFonts.style(of: draft.run.font)) { draft.run.font = $0 }
            }
            row(.size) { number(draft.run.size, "pt", 0.5...1296) { draft.run.size = $0 ?? draft.run.size } }
            row(.leading) { number(draft.run.leading, "pt", 0.5...5000, auto: true) { draft.run.leading = $0 } }
            row(.kerning) {
                Picker("", selection: $draft.run.kerning) {
                    Text("Metrics").tag(TextKerning.metrics); Text("Optical").tag(TextKerning.optical); Text("0").tag(TextKerning.none)
                }
                .labelsHidden().controlSize(.small).frame(width: 90)
            }
            row(.tracking) { number(draft.run.tracking, "", -1000...10000) { draft.run.tracking = $0 ?? 0 } }
            row(.color) {
                ColorPicker("", selection: Binding(get: { Color(.sRGB, red: draft.run.color.r, green: draft.run.color.g, blue: draft.run.color.b) }, set: { c in
                    if let n = NSColor(c).usingColorSpace(.sRGB) { draft.run.color = RGB(n.redComponent, n.greenComponent, n.blueComponent) }
                }), supportsOpacity: false).labelsHidden()
            }
            row(.allCaps) { Toggle("", isOn: $draft.run.allCaps).labelsHidden().controlSize(.small) }
            row(.smallCaps) { Toggle("", isOn: Binding(get: { draft.run.smallCaps }, set: { draft.run.setSmallCaps($0) })).labelsHidden().controlSize(.small) }
        case .advanced:
            row(.horizontalScale) { number(draft.run.horizontalScale, "%", 1...1000) { draft.run.horizontalScale = $0 ?? 100 } }
            row(.verticalScale) { number(draft.run.verticalScale, "%", 1...1000) { draft.run.verticalScale = $0 ?? 100 } }
            row(.baselineShift) { number(draft.run.baselineShift, "pt", -1000...1000) { draft.run.baselineShift = $0 ?? 0 } }
            row(.fauxBold) { Toggle("", isOn: $draft.run.fauxBold).labelsHidden().controlSize(.small) }
            row(.fauxItalic) { Toggle("", isOn: $draft.run.fauxItalic).labelsHidden().controlSize(.small) }
            row(.underline) { Toggle("", isOn: $draft.run.underline).labelsHidden().controlSize(.small) }
            row(.strikethrough) { Toggle("", isOn: $draft.run.strikethrough).labelsHidden().controlSize(.small) }
            row(.axes) { FontAxisSliders(font: draft.run.font, axes: draft.run.axes) { draft.run.axes = $0 } }
        case .openType:
            row(.openType) { EmptyView() }
            let info = TypeFontInfo.of(draft.run.font)
            LazyVGrid(columns: [GridItem(.fixed(155), alignment: .leading), GridItem(.fixed(155), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(TypeFeature.menu, id: \.self) { f in
                    Toggle(f.label, isOn: Binding(get: { draft.run.has(f) }, set: { draft.run.set(f, $0) }))
                        .toggleStyle(.checkbox).font(.system(size: 11)).disabled(!info.has(f))
                }
            }
            .disabled(!draft.fields.contains(.openType))
        case .indents:
            HStack(spacing: 8) {
                Text("Alignment").font(.system(size: 11)).frame(width: 116, alignment: .leading)
                HStack(spacing: 2) {
                    ForEach(PhotonCore.TextAlignment.allCases, id: \.self) { a in
                        TypeToggleButton(symbol: a.symbol, on: draft.paragraph.alignment == a, help: a.label) { set(.alignment) { $0.alignment = a } }
                    }
                }
            }
            indent(.indentLeft, draft.paragraph.indentLeft) { $0.indentLeft = $1 }
            indent(.indentRight, draft.paragraph.indentRight) { $0.indentRight = $1 }
            indent(.indentFirst, draft.paragraph.indentFirst) { $0.indentFirst = $1 }
            indent(.spaceBefore, draft.paragraph.spaceBefore) { $0.spaceBefore = $1 }
            indent(.spaceAfter, draft.paragraph.spaceAfter) { $0.spaceAfter = $1 }
            Toggle("Hyphenate", isOn: Binding(get: { draft.paragraph.hyphenate }, set: { v in set(.hyphenate) { $0.hyphenate = v } }))
                .toggleStyle(.checkbox).font(.system(size: 11))
        }
    }

    private func set(_ f: ParagraphField, _ body: (inout ParagraphStyle) -> Void) {
        draft.paragraphFields?.insert(f)
        body(&draft.paragraph)
    }
    private func indent(_ f: ParagraphField, _ v: Double, _ body: @escaping (inout ParagraphStyle, Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(f.label).font(.system(size: 11)).frame(width: 116, alignment: .leading)
            number(v, "pt", -1296...1296) { x in set(f) { body(&$0, x ?? 0) } }
        }
    }
}
