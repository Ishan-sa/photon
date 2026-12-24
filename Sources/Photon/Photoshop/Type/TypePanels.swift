import AppKit
import PhotonCore
import SwiftUI

// Owner: type agent. Window ▸ Character and Paragraph. They edit the selected characters while
// type is being edited, every selected text layer otherwise, or the Type tool's settings for
// new text when no text layer is selected (Photoshop).

struct CharacterPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var editor = TypeEditor.shared

    var body: some View {
        PanelSection(title: "Character") {
            let doc = session.active
            let st = editor.currentStyles(doc: doc)
            let para = editor.currentParagraph(doc: doc)
            let font = uniform(st) { $0.font }
            let family = font.map(TypeFonts.family)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    FontFamilyPopup(family: family, width: 150) { f in
                        editor.applyCharacter("Font") { r in
                            if let ps = TypeFonts.font(family: f, style: TypeFonts.style(of: r.font)) { r.font = ps }
                        }
                    }
                    .frame(height: 22)
                    FontStylePopup(family: family, style: font.map(TypeFonts.style)) { ps in editor.applyCharacter("Font") { $0.font = ps } }
                }
                HStack(spacing: 10) {
                    number("textformat.size", nil, uniform(st) { $0.size }, "pt", 0.5...1296, "Font size", "Font Size") { r, v in r.size = v }
                    TypeNumberField(symbol: "arrow.up.and.down.text.horizontal", value: uniform(st) { $0.leading } ?? nil,
                                    unit: "pt", placeholder: uniform(st) { $0.leading } == .some(nil) ? "Auto" : "",
                                    range: 0.5...5000, width: 50, help: "Leading (empty = Auto, 120%)",
                                    commit: { v in editor.applyCharacter("Leading") { $0.leading = v } },
                                    scrub: { v in editor.applyCharacter("Leading", live: true) { $0.leading = v } },
                                    scrubEnded: { editor.endLive("Leading") })
                }
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Text("V/A").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        Picker("", selection: Binding(get: { uniform(st) { $0.kerning } ?? .metrics }, set: { k in
                            editor.applyCharacter("Kerning") { $0.kerning = k }
                        })) {
                            Text("Metrics").tag(TextKerning.metrics)
                            Text("Optical").tag(TextKerning.optical)
                            Text("0").tag(TextKerning.none)
                        }
                        .labelsHidden().controlSize(.small).frame(width: 82)
                        .help("Kerning between characters")
                    }
                    number(nil, "VA", uniform(st) { $0.tracking }, "", -1000...10000, "Tracking (1/1000 em)", "Tracking", step: 10) { r, v in r.tracking = v }
                }
                HStack(spacing: 10) {
                    number(nil, "IT", uniform(st) { $0.verticalScale }, "%", 1...1000, "Vertical scale", "Vertical Scale") { r, v in r.verticalScale = v }
                    number(nil, "T↔", uniform(st) { $0.horizontalScale }, "%", 1...1000, "Horizontal scale", "Horizontal Scale") { r, v in r.horizontalScale = v }
                }
                HStack(spacing: 10) {
                    number(nil, "A↑", uniform(st) { $0.baselineShift }, "pt", -1000...1000, "Baseline shift", "Baseline Shift") { r, v in r.baselineShift = v }
                    HStack(spacing: 5) {
                        Text("Color:").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        TypeColorWell(color: uniform(st) { $0.color }, size: 15)
                    }
                }
                HStack(spacing: 3) {
                    toggle(nil, "T", uniform(st) { $0.fauxBold } == true, "Faux Bold (⇧⌘B)") { r, v in r.fauxBold = v }
                    toggle(nil, "𝑇", uniform(st) { $0.fauxItalic } == true, "Faux Italic (⇧⌘I)") { r, v in r.fauxItalic = v }
                    toggle(nil, "TT", uniform(st) { $0.allCaps } == true, "All Caps (⇧⌘K)") { r, v in r.allCaps = v }
                    toggle(nil, "Tᴛ", uniform(st) { $0.smallCaps } == true, "Small Caps (⇧⌘H)") { r, v in r.setSmallCaps(v) }
                    toggle("underline", nil, uniform(st) { $0.underline } == true, "Underline (⇧⌘U)") { r, v in r.underline = v }
                    toggle("strikethrough", nil, uniform(st) { $0.strikethrough } == true, "Strikethrough (⇧⌘/)") { r, v in r.strikethrough = v }
                }
                OpenTypeButtons(styles: st)
                if let font, !TypeFontInfo.of(font).axes.isEmpty {
                    FontAxisSliders(font: font, axes: uniform(st) { $0.axes } ?? nil, ended: { editor.endLive("Font Variation") }) { v in
                        editor.applyCharacter("Font Variation", live: true) { $0.axes = v }
                    }
                }
                HStack(spacing: 6) {
                    Text("Anti-alias").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { para.antiAlias }, set: { aa in editor.applyParagraph("Anti-Alias") { $0.antiAlias = aa } })) {
                        ForEach(TextAntiAlias.allCases, id: \.self) { Text(TypeMenuActions.label($0)).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).frame(width: 90)
                    Spacer(minLength: 0)
                    Text(target(doc)).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .font(.system(size: 11))
        }
    }

    private func target(_ doc: DocumentModel?) -> String {
        if editor.editing != nil { return editor.selection.length > 0 ? "Selected text" : "Typing" }
        if !editor.textLayers(doc).isEmpty { return "Whole layer" }
        return "New text"
    }

    private func number(_ symbol: String?, _ label: String?, _ v: Double?, _ unit: String, _ range: ClosedRange<Double>,
                        _ help: String, _ history: String, step: Double = 1, _ set: @escaping (inout TextRun, Double) -> Void) -> some View {
        TypeNumberField(symbol: symbol, label: label, value: v, unit: unit, range: range, step: step, width: 50, help: help,
                        commit: { x in if let x { editor.applyCharacter(history) { set(&$0, x) } } },
                        scrub: { x in editor.applyCharacter(history, live: true) { set(&$0, x) } },
                        scrubEnded: { editor.endLive(history) })
    }

    private func toggle(_ symbol: String?, _ text: String?, _ on: Bool, _ help: String, _ set: @escaping (inout TextRun, Bool) -> Void) -> some View {
        TypeToggleButton(symbol: symbol, text: text, on: on, help: help) {
            editor.applyCharacter(help.components(separatedBy: " (").first ?? "Character") { set(&$0, !on) }
        }
    }
}

struct ParagraphPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var editor = TypeEditor.shared

    var body: some View {
        PanelSection(title: "Paragraph") {
            let doc = session.active
            let p = editor.currentParagraph(doc: doc)
            // the paragraphs it acts on; values that differ between them show blank (Photoshop)
            let ps = editor.currentParagraphStyles(doc: doc)
            VStack(alignment: .leading, spacing: 7) {
                alignmentRow(ps)
                HStack(spacing: 10) {
                    number("arrow.right.to.line", same(ps) { $0.indentLeft }, "Indent left margin", "Indent Left") { $0.indentLeft = $1 }
                    number("arrow.left.to.line", same(ps) { $0.indentRight }, "Indent right margin", "Indent Right") { $0.indentRight = $1 }
                }
                number("increase.indent", same(ps) { $0.indentFirst }, "Indent first line", "Indent First Line") { $0.indentFirst = $1 }
                HStack(spacing: 10) {
                    number("arrow.up.to.line", same(ps) { $0.spaceBefore }, "Add space before paragraph", "Space Before") { $0.spaceBefore = $1 }
                    number("arrow.down.to.line", same(ps) { $0.spaceAfter }, "Add space after paragraph", "Space After") { $0.spaceAfter = $1 }
                }
                hyphenate(ps)
                HStack(spacing: 0) {
                    if !p.isParagraph, editor.editing != nil || !editor.textLayers(doc).isEmpty {
                        Text("Point text: justify wraps only in paragraph boxes.").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    Text(target(doc)).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .font(.system(size: 11))
        }
    }

    private func target(_ doc: DocumentModel?) -> String {
        if editor.editing != nil {
            let n = editor.currentParagraphTargets
            return n == 1 ? "This paragraph" : "\(n) paragraphs"
        }
        if !editor.textLayers(doc).isEmpty { return "All paragraphs" }
        return "New text"
    }

    private func same<T: Equatable>(_ ps: [ParagraphStyle], _ key: (ParagraphStyle) -> T) -> T? {
        guard let f = ps.first else { return nil }
        let v = key(f)
        return ps.allSatisfy { key($0) == v } ? v : nil
    }

    private func alignmentRow(_ ps: [ParagraphStyle]) -> some View {
        let current = same(ps) { $0.alignment }
        return HStack(spacing: 2) {
            ForEach(PhotonCore.TextAlignment.allCases, id: \.self) { (a: PhotonCore.TextAlignment) in
                alignButton(a, on: current == a)
                if a == .right { Spacer().frame(width: 6) }
            }
        }
    }

    private func alignButton(_ a: PhotonCore.TextAlignment, on: Bool) -> some View {
        TypeToggleButton(symbol: a.symbol, on: on, help: a.label + (a.shortcut.map { " (\($0))" } ?? "")) {
            editor.applyParagraphStyle("Paragraph Alignment") { $0.alignment = a }
        }
        .overlay(alignment: .bottomTrailing) {
            if a == .justifyAll { Text("A").font(.system(size: 6, weight: .bold)).offset(x: -2, y: -1) }
        }
    }

    /// The Hyphenate checkbox; a dash when the paragraphs differ.
    private func hyphenate(_ ps: [ParagraphStyle]) -> some View {
        let v = same(ps) { $0.hyphenate }
        let apply = Binding<Bool>(get: { v ?? false }, set: { x in editor.applyParagraphStyle("Hyphenate") { $0.hyphenate = x } })
        let sources: [Binding<Bool>] = v == nil ? [apply, .constant(true)] : [apply]
        return Toggle("Hyphenate", sources: sources, isOn: \.self)
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Break long words at line ends in paragraph text")
    }

    private func number(_ symbol: String, _ v: Double?, _ help: String, _ history: String, _ set: @escaping (inout ParagraphStyle, Double) -> Void) -> some View {
        TypeNumberField(symbol: symbol, value: v, unit: "pt", range: -1296...1296, width: 50, help: help,
                        commit: { x in if let x { editor.applyParagraphStyle(history) { set(&$0, x) } } },
                        scrub: { x in editor.applyParagraphStyle(history, live: true) { set(&$0, x) } },
                        scrubEnded: { editor.endLive(history) })
    }
}
