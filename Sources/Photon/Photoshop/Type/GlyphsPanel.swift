import AppKit
import PhotonCore
import SwiftUI

// Window ▸ Glyphs: a font's glyphs. Double-click puts one at the caret; a cell with a corner mark
// has other shapes (right-click shows them); Alternates for Selection shows those of the character
// selected in the text. The last ones used stay along the top.

/// A glyph used before, and its font.
struct RecentGlyph: Codable, Equatable { var font: String; var glyph: Int; var text: String; var alternate: Bool }

@MainActor @Observable final class GlyphsModel {
    static let shared = GlyphsModel()
    /// nil: the font of the text the panels act on.
    var font: String?
    var category = GlyphCategory.all
    var cell: CGFloat = 34
    private(set) var recent: [RecentGlyph] = GlyphsModel.read()
    static let recentLimit = 25

    private static var file: URL { DocumentPackage.supportDirectory.appendingPathComponent("Recent Glyphs.json") }
    private static func read() -> [RecentGlyph] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([RecentGlyph].self, from: $0) } ?? []
    }

    func font(doc: DocumentModel?) -> String { font ?? TypeEditor.shared.currentStyles(doc: doc).first?.font ?? "HelveticaNeue" }

    func used(_ g: TypeFontInfo.Glyph, font: String) {
        let r = RecentGlyph(font: font, glyph: g.id, text: g.text, alternate: g.isAlternate)
        recent.removeAll { $0 == r }
        recent.insert(r, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        guard let data = try? JSONEncoder().encode(recent) else { return }
        try? FileHygiene.makeDirectory(DocumentPackage.supportDirectory)
        try? data.write(to: Self.file, options: .atomic)
    }

    func shown(doc: DocumentModel?) -> [TypeFontInfo.Glyph] {
        let info = TypeFontInfo.of(font(doc: doc))
        if category == .alternates { return TypeEditor.shared.selectedCharacter.map { info.alternates(for: $0) } ?? [] }
        return info.glyphs.filter(category.contains)
    }

    func insert(_ g: TypeFontInfo.Glyph, doc: DocumentModel?) {
        let f = font(doc: doc)
        if TypeEditor.shared.insert(g, font: f, doc: doc) { used(g, font: f) }
    }
}

extension TypeEditor {
    /// The one character selected in the text being edited.
    var selectedCharacter: String? {
        guard editing != nil, selection.length > 0, let t = content else { return nil }
        let s = (t.plainText as NSString).substring(with: selection)
        return s.count == 1 ? s : nil
    }

    /// Types a glyph at the caret (over the selection) in `font`; what is typed next stays as it was.
    /// With a text layer but no caret it goes at the text's end.
    @discardableResult func insert(_ g: TypeFontInfo.Glyph, font: String, doc: DocumentModel?) -> Bool {
        if editing == nil, let doc, case .text? = doc.activeLayer?.content, let id = doc.activeLayerID { startEditing(id, in: doc) }
        guard editing != nil, let tv = textView else { NSSound.beep(); return false }
        var before = currentStyles(doc: doc).first ?? defaultRun
        before.alternate = nil
        var r = before
        r.font = font
        if g.isAlternate { r.alternate = AlternateGlyph(font: font, glyph: g.id, text: g.text) }
        setTyping(run: r)
        insertingGlyph = true
        tv.breakUndoCoalescing()
        tv.insertText(g.text, replacementRange: tv.selectedRange())
        tv.breakUndoCoalescing()
        insertingGlyph = false
        setTyping(run: before)
        return true
    }
}

/// One glyph, drawn from its outline.
struct GlyphShape: View {
    let font: String
    let glyph: Int
    var size: CGFloat = 22

    var body: some View {
        Canvas { ctx, s in
            let info = TypeFontInfo.of(font)
            let (path, advance) = info.outline(glyph, size: size)
            guard let path else { return }
            var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: (s.width - advance) / 2, ty: s.height / 2 + size * (info.ascent - info.descent) / 2)
            // a wide or tall one shrinks to its cell
            let b = path.boundingBox, k = min(1, (s.width - 4) / max(b.width, 1), (s.height - 4) / max(b.height, 1))
            if k < 1 { t = CGAffineTransform(translationX: -b.midX, y: -b.midY).concatenating(CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: s.width / 2, ty: s.height / 2)) }
            ctx.fill(Path(path).applying(t), with: .color(Color(white: 0.92)))
        }
    }
}

struct GlyphsPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = GlyphsModel.shared
    @Bindable private var editor = TypeEditor.shared
    @State private var hover: TypeFontInfo.Glyph?

    var body: some View {
        PanelSection(title: "Glyphs") {
            let doc = session.active
            let font = model.font(doc: doc), info = TypeFontInfo.of(font), family = TypeFonts.family(of: font)
            let glyphs = model.shown(doc: doc)
            VStack(alignment: .leading, spacing: 6) {
                recents(doc)
                HStack(spacing: 6) {
                    FontFamilyPopup(family: family, width: 150) { f in model.font = TypeFonts.font(family: f, style: TypeFonts.style(of: font)) }
                        .frame(height: 22)
                    FontStylePopup(family: family, style: TypeFonts.style(of: font)) { model.font = $0 }
                }
                Picker("Show:", selection: $model.category) {
                    ForEach(GlyphCategory.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .controlSize(.small)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: model.cell, maximum: model.cell * 1.6), spacing: 1)], spacing: 1) {
                        ForEach(glyphs) { g in cell(g, font, info, doc) }
                    }
                }
                .frame(height: 210)
                .background(Color(white: 0.13)).clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if glyphs.isEmpty {
                        Text(model.category == .alternates ? "Select one character in the text." : "The font has none.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(hover.map { "\($0.unicode)  GID \($0.id)" + ($0.tag.map { "  \($0)" } ?? "") } ?? "\(glyphs.count) glyphs")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Image(systemName: "minus.magnifyingglass").font(.system(size: 9)).foregroundStyle(.secondary)
                    Slider(value: $model.cell, in: 24...72).controlSize(.mini).frame(width: 70).help("Size of the glyphs shown")
                    Image(systemName: "plus.magnifyingglass").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
        }
    }

    /// Recently used.
    private func recents(_ doc: DocumentModel?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                if model.recent.isEmpty { Text("Recently used glyphs show here.").font(.system(size: 10)).foregroundStyle(.tertiary) }
                ForEach(Array(model.recent.enumerated()), id: \.offset) { _, r in
                    GlyphShape(font: r.font, glyph: r.glyph, size: 16).frame(width: 24, height: 24).background(Color(white: 0.13)).contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            let g = TypeFontInfo.Glyph(id: r.glyph, text: r.text, isAlternate: r.alternate)
                            if editor.insert(g, font: r.font, doc: doc) { model.used(g, font: r.font) }
                        }
                        .help("\(r.text)  \(TypeFonts.family(of: r.font)) \(TypeFonts.style(of: r.font))")
                }
            }
        }
        .frame(height: 24)
    }

    private func cell(_ g: TypeFontInfo.Glyph, _ font: String, _ info: TypeFontInfo, _ doc: DocumentModel?) -> some View {
        let more = !g.isAlternate && model.category != .alternates && info.alternates(for: g.text).count > 1
        return GlyphShape(font: font, glyph: g.id, size: model.cell * 0.62)
            .frame(height: model.cell)
            .background(hover?.id == g.id ? PSLook.accent.opacity(0.5) : Color(white: 0.19))
            .overlay(alignment: .bottomTrailing) {
                if more { Path { p in p.move(to: CGPoint(x: 6, y: 0)); p.addLine(to: CGPoint(x: 6, y: 6)); p.addLine(to: CGPoint(x: 0, y: 6)); p.closeSubpath() }.fill(Color(white: 0.6)).frame(width: 6, height: 6).padding(2) }
            }
            .contentShape(Rectangle())
            .onHover { if $0 { hover = g } else if hover?.id == g.id { hover = nil } }
            .onTapGesture(count: 2) { model.insert(g, doc: doc) }
            .contextMenu {
                if more {
                    ForEach(info.alternates(for: g.text)) { a in
                        Button { model.insert(a, doc: doc) } label: { Label { Text(a.tag ?? "\(a.text)") } icon: { Image(nsImage: Self.image(font, a.id)) } }
                    }
                }
            }
            .accessibilityLabel(g.unicode)
    }

    /// A glyph as a menu item's picture.
    static func image(_ font: String, _ glyph: Int) -> NSImage {
        let i = NSImage(size: NSSize(width: 26, height: 26), flipped: false) { r in
            let info = TypeFontInfo.of(font), (path, advance) = info.outline(glyph, size: 18)
            guard let path, let c = NSGraphicsContext.current?.cgContext else { return true }
            c.translateBy(x: (r.width - advance) / 2, y: 7)
            c.addPath(path); c.setFillColor(NSColor.black.cgColor); c.fillPath()
            return true
        }
        i.isTemplate = true
        return i
    }
}

// MARK: - OpenType features and axes (the Character panel)

/// The Character panel's OpenType buttons; the ones the font has nothing for are dimmed.
struct OpenTypeButtons: View {
    let styles: [TextRun]
    private static let signs: [(TypeFeature, String)] = [(.standardLigatures, "fi"), (.contextualAlternates, "𝒪"), (.discretionaryLigatures, "st"), (.swash, "𝒜"),
                                                          (.stylisticAlternates, "aa"), (.titlingAlternates, "𝕋"), (.ordinals, "1st"), (.fractions, "½")]
    var body: some View {
        let editor = TypeEditor.shared
        let infos = Set(styles.map(\.font)).map(TypeFontInfo.of)
        let sets = Set(infos.flatMap(\.sets)).sorted()
        HStack(spacing: 3) {
            ForEach(Self.signs, id: \.0) { f, sign in
                let has = infos.contains { $0.has(f) }, on = uniform(styles) { $0.has(f) } == true
                TypeToggleButton(symbol: nil, text: sign, on: on && has, help: f.label) { editor.toggleFeature(f, styles: styles) }
                    .disabled(!has).opacity(has ? 1 : 0.35)
            }
            Menu {
                ForEach([TypeFeature.oldstyle, .ornaments], id: \.self) { f in
                    Toggle(f.label, isOn: Binding(get: { uniform(styles) { $0.has(f) } == true }, set: { _ in editor.toggleFeature(f, styles: styles) }))
                        .disabled(!infos.contains { $0.has(f) })
                }
                if !sets.isEmpty { Divider() }
                ForEach(sets, id: \.self) { n in
                    Toggle(infos.compactMap { $0.setNames[n] }.first ?? "Stylistic Set \(n)", isOn: Binding(get: { styles.allSatisfy { $0.stylisticSets.contains(n) } }, set: { on in
                        editor.applyCharacter("Stylistic Sets") { if on { $0.stylisticSets.insert(n) } else { $0.stylisticSets.remove(n) } }
                    }))
                }
            } label: { Text("OT").font(.system(size: 10, weight: .semibold)) }
            .menuStyle(.borderlessButton).fixedSize().help("More OpenType features and stylistic sets")
        }
    }
}

extension TypeEditor {
    func toggleFeature(_ f: TypeFeature, styles: [TextRun]) {
        let on = !(uniform(styles) { $0.has(f) } == true)
        applyCharacter(f.label) { $0.set(f, on) }
    }
}

/// A variable font's axes as sliders (Weight, Width, Slant…).
struct FontAxisSliders: View {
    let font: String?
    let axes: [String: Double]?
    var ended: () -> Void = {}
    let set: ([String: Double]?) -> Void

    init(font: String?, axes: [String: Double]?, ended: @escaping () -> Void = {}, set: @escaping ([String: Double]?) -> Void) {
        self.font = font; self.axes = axes; self.ended = ended; self.set = set
    }

    var body: some View {
        let list = font.map { TypeFontInfo.of($0).axes } ?? []
        VStack(alignment: .leading, spacing: 3) {
            ForEach(list, id: \.tag) { a in
                let v = axes?[a.tag] ?? a.value
                HStack(spacing: 6) {
                    Text(a.name).font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 60, alignment: .leading).lineLimit(1)
                    Slider(value: Binding(get: { v }, set: { x in
                        var n = axes ?? [:]
                        n[a.tag] = x.rounded()
                        set(n)
                    }), in: a.min...a.max, onEditingChanged: { if !$0 { ended() } }).controlSize(.mini)
                    Text(String(Int(v.rounded()))).font(.system(size: 10.5).monospacedDigit()).frame(width: 32, alignment: .trailing)
                }
            }
        }
    }
}
