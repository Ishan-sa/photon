import AppKit
import CoreText
import PhotonCore
import SwiftUI

// Owner: type agent. Controls shared by the Type options bar and the Character/Paragraph panels:
// font family and style menus (built when opened, each family drawn in its own face), the
// text colour swatch, and Photoshop's scrubby number fields.

// MARK: - Fonts

@MainActor enum TypeFonts {
    static let families: [String] = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    /// (PostScript name, style name) for each face of a family.
    static func members(_ family: String) -> [(ps: String, style: String)] {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { m in
            guard m.count >= 2, let ps = m[0] as? String, let st = m[1] as? String else { return nil }
            return (ps, st)
        }
    }

    static func family(of ps: String) -> String {
        CTFontCopyFamilyName(CTFontCreateWithName(ps as CFString, 12, nil)) as String
    }

    static func style(of ps: String) -> String {
        (CTFontCopyName(CTFontCreateWithName(ps as CFString, 12, nil), kCTFontStyleNameKey) as String?) ?? "Regular"
    }

    /// The face of `family` closest to `style` (same name, else Regular, else the first).
    static func font(family: String, style: String) -> String? {
        let m = members(family)
        return (m.first { $0.style == style } ?? m.first { $0.style == "Regular" || $0.style == "Roman" } ?? m.first)?.ps
    }
}

/// Font family menu: an NSPopUpButton whose items are made when it opens.
struct FontFamilyPopup: NSViewRepresentable {
    /// nil = mixed.
    let family: String?
    var width: CGFloat = 170
    let onPick: (String) -> Void

    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: width, height: 22), pullsDown: false)
        b.controlSize = .small
        b.font = .systemFont(ofSize: 11)
        b.menu?.delegate = context.coordinator
        b.target = context.coordinator
        b.action = #selector(Coordinator.picked(_:))
        context.coordinator.button = b
        return b
    }

    func updateNSView(_ b: NSPopUpButton, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.current = family
        context.coordinator.showCurrent()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var onPick: (String) -> Void
        var current: String?
        weak var button: NSPopUpButton?
        private var built = false
        init(onPick: @escaping (String) -> Void) { self.onPick = onPick }

        /// Closed: one item showing the current family (the full list is built on open).
        func showCurrent() {
            guard let b = button, !built else { if let f = current { button?.selectItem(withTitle: f) }; return }
            b.removeAllItems()
            b.addItem(withTitle: current ?? "")
        }

        nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                guard !built else { return }
                built = true
                menu.removeAllItems()
                let preview = FontPreviewSize.current.points
                for f in TypeFonts.families {
                    let item = NSMenuItem(title: f, action: #selector(picked(_:)), keyEquivalent: "")
                    item.target = self
                    if let pt = preview, let ps = TypeFonts.font(family: f, style: "Regular"), let font = NSFont(name: ps, size: pt) {
                        item.attributedTitle = NSAttributedString(string: f, attributes: [.font: font])
                    }
                    menu.addItem(item)
                }
                if let c = current { button?.selectItem(withTitle: c) }
            }
        }

        nonisolated func menuDidClose(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                // keep the built list; just re-select the current family
                if let c = current { button?.selectItem(withTitle: c) }
            }
        }

        @objc func picked(_ sender: Any?) {
            let title = (sender as? NSMenuItem)?.title ?? button?.titleOfSelectedItem
            if let t = title, t != current { onPick(t) }
        }
    }
}

/// The faces of a family (Regular, Bold, Italic…).
struct FontStylePopup: View {
    let family: String?
    let style: String?
    let onPick: (String) -> Void

    var body: some View {
        let members = family.map(TypeFonts.members) ?? []
        Menu {
            ForEach(members, id: \.ps) { m in
                Button(m.style) { onPick(m.ps) }
            }
        } label: {
            Text(style ?? " ").font(.system(size: 11)).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .frame(minWidth: 70, maxWidth: 110)
        .padding(.horizontal, 6).frame(height: 20)
        .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 3))
        .disabled(members.isEmpty)
    }
}

// MARK: - Colour

/// The text colour swatch: opens the system colour panel; changes are live and become one
/// History step when they stop.
struct TypeColorWell: View {
    /// nil = mixed.
    let color: RGB?
    var size: CGFloat = 18

    var body: some View {
        Button { TypeColorTarget.shared.open(color ?? .black) } label: {
            ZStack {
                if let c = color {
                    Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
                } else {
                    LinearGradient(colors: [.red, .green, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(width: size * 1.6, height: size)
            .overlay(Rectangle().stroke(Color.white.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Text colour")
    }
}

@MainActor final class TypeColorTarget: NSObject, NSWindowDelegate {
    static let shared = TypeColorTarget()
    private var settle: Task<Void, Never>?
    private var setting = false

    func open(_ c: RGB) {
        let p = NSColorPanel.shared
        p.showsAlpha = false
        p.setTarget(nil); p.setAction(nil)
        setting = true
        p.color = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        setting = false
        p.setTarget(self)
        p.setAction(#selector(changed(_:)))
        p.isContinuous = true
        p.orderFront(nil)
    }

    @objc func changed(_ sender: NSColorPanel) {
        guard !setting, let c = sender.color.usingColorSpace(.sRGB) else { return }
        let rgb = RGB(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        TypeEditor.shared.applyCharacter("Character Color", live: true) { $0.color = rgb }
        settle?.cancel()
        settle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            TypeEditor.shared.endLive("Character Color")
        }
    }
}

// MARK: - Numbers

/// A Photoshop number field: an icon or label you can drag left/right to scrub, and a text field.
/// Empty when the selection mixes values; `placeholder` names nil (e.g. leading's "Auto").
struct TypeNumberField: View {
    var symbol: String?
    var label: String?
    let value: Double?
    var unit = ""
    var placeholder: String? = nil
    var range: ClosedRange<Double> = -1000...1000
    var step = 1.0
    var width: CGFloat = 52
    var help = ""
    /// nil from the field = cleared (Auto, where that applies).
    let commit: (Double?) -> Void
    var scrub: ((Double) -> Void)?
    var scrubEnded: (() -> Void)?

    @State private var text = ""
    @State private var scrubStart: Double?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 3) {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
                if let label { Text(label).font(.system(size: 10.5, weight: .medium)) }
            }
            .foregroundStyle(.secondary)
            .frame(minWidth: 16)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                let base = scrubStart ?? value ?? 0
                if scrubStart == nil { scrubStart = base }
                let v = min(range.upperBound, max(range.lowerBound, (base + (g.translation.width / 2).rounded() * step)))
                text = format(v)
                (scrub ?? { commit($0) })(v)
            }.onEnded { _ in
                scrubStart = nil
                scrubEnded?()
            })
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            TextField(placeholder ?? "", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .frame(width: width)
                .padding(.horizontal, 4).frame(height: 20)
                .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 3))
                .onSubmit { submit() }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .psArrowSteps(focused: focused) { up, shift in arrow(up: up, shift: shift) }
        }
        .help(help)
        .onAppear { text = value.map(format) ?? "" }
        .onChange(of: value) { _, v in if !focused { text = v.map(format) ?? "" } }
    }

    private func format(_ v: Double) -> String {
        let n = abs(v - v.rounded()) < 0.005 ? String(Int(v.rounded())) : String(format: "%.1f", v)
        return unit.isEmpty ? n : unit == "%" ? n + "%" : n + " " + unit
    }

    /// ↑ / ↓ in the field: one step (⇧ ten) from what it shows; each press is committed.
    private func arrow(up: Bool, shift: Bool) {
        let shown = value.map(format) ?? ""
        let base = text == shown ? value ?? 0 : FieldStepping.parse(text) ?? value ?? 0
        let v = FieldStepping.arrow(base, up: up, step: step, shift: shift, in: range)
        text = format(v)
        if v != value { commit(v) }
    }

    private func submit() {
        let digits = text.filter { "0123456789.-".contains($0) }
        if digits.isEmpty {
            if placeholder != nil, value != nil { commit(nil) }
            else { text = value.map(format) ?? "" }
        } else if let d = Double(digits) {
            let v = min(range.upperBound, max(range.lowerBound, d))
            if v != value { commit(v) }
            text = format(v)
        }
        if focused { TypeEditor.shared.focus() }
    }
}

/// One value when every style agrees, else nil (mixed).
func uniform<T: Equatable>(_ styles: [TextRun], _ key: (TextRun) -> T) -> T? {
    guard let f = styles.first else { return nil }
    let v = key(f)
    return styles.allSatisfy { key($0) == v } ? v : nil
}

/// A small toggle button with an icon (faux bold, all caps, alignment…).
struct TypeToggleButton: View {
    let symbol: String?
    var text: String? = nil
    let on: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
                if let text { Text(text).font(.system(size: 11, weight: .semibold)) }
            }
            .frame(width: 22, height: 20)
            .background(on ? PSLook.accent.opacity(0.55) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

extension PhotonCore.TextAlignment {
    var symbol: String {
        switch self {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        case .justify: "text.justify.left"
        case .justifyCenter: "text.justify"
        case .justifyRight: "text.justify.right"
        case .justifyAll: "text.justify"
        }
    }
    var label: String {
        switch self {
        case .left: "Left align text"
        case .center: "Center text"
        case .right: "Right align text"
        case .justify: "Justify last left"
        case .justifyCenter: "Justify last centered"
        case .justifyRight: "Justify last right"
        case .justifyAll: "Justify all"
        }
    }    /// Photoshop's key while editing type (docs/shortcuts.md, Type while editing).
    var shortcut: String? {
        switch self {
        case .left: "⇧⌘L"
        case .center: "⇧⌘C"
        case .right: "⇧⌘R"
        case .justify: "⇧⌘J"
        case .justifyAll: "⇧⌘F"
        default: nil
        }
    }
}
